// HorizonCamera CaptureEngine (ce39bdee44), layer-editor (9f5eca5b4e),
// Aicoco-coder (75917b8459) and Akylas (b315068a22). MIT, see bundled notices.
import AVFoundation
import UIKit

struct CameraCapabilities {
    var profiles: [CaptureProfile] = []
    var zoom = 1.0...1.0
    var ev: ClosedRange<Float> = 0...0
    var manualFocus = false
    var tapFocus = false
    var standard = false
}

struct Controls {
    var zoom: Double = 1
    var exposure: Float = 0
    var focus: Float?
    var stabilize = false
}

/// Only the session queue mutates the device, the audio session or the graph.
/// No session method waits synchronously for the sample or main queue.
final class CameraHardware {
    typealias Delegate = AVCaptureVideoDataOutputSampleBufferDelegate & AVCaptureAudioDataOutputSampleBufferDelegate
    let session = AVCaptureSession()
    let video = AVCaptureVideoDataOutput()
    let audio = AVCaptureAudioDataOutput()
    let queue = DispatchQueue(label: "appcam.camera.session", qos: .userInitiated)
    private var device: AVCaptureDevice?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var audioActive = false
    private var space: Int64?
    private var selected: CaptureProfile?

    // Explicit priority, based on layer-editor's injectable discovery list.
    // Prefer a physical 1× lens to avoid an automatic lens change mid-take.
    private func primaryDevice() throws -> AVCaptureDevice {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera, .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera
        ]
        let candidates = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back).devices
        for type in types {
            if let match = candidates.first(where: { $0.deviceType == type }) { return match }
        }
        throw RecordingError.camera("Sem câmara traseira disponível. Usa um iPhone físico.")
    }

    /// Search actual short and long edges and a range that includes the exact FPS.
    private func format(_ profile: CaptureProfile, device: AVCaptureDevice,
                        stabilize: Bool) -> AVCaptureDevice.Format? {
        var best: AVCaptureDevice.Format?
        var bestRank = Int.min
        for format in device.formats {
            let description = format.formatDescription
            let type = CMFormatDescriptionGetMediaSubType(description)
            let full = type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            guard !format.unsupportedCaptureOutputClasses.contains(where: { $0 == AVCaptureVideoDataOutput.self }),
                  full || type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                  format.supportedColorSpaces.contains(.sRGB),
                  format.videoSupportedFrameRateRanges.contains(where: {
                      $0.minFrameRate <= Double(profile.fps) && $0.maxFrameRate >= Double(profile.fps)
                  }) else { continue }
            let dimensions = CMVideoFormatDescriptionGetDimensions(description)
            let candidate = SensorCandidate(width: Int(dimensions.width), height: Int(dimensions.height),
                fullRange: full, binned: format.isVideoBinned,
                supportsStandardStabilization: format.isVideoStabilizationModeSupported(.standard))
            guard let score = candidate.rank(for: profile, stabilize: stabilize), score > bestRank else { continue }
            best = format
            bestRank = score
        }
        return best
    }

    /// A container check only. Sustained dual encoding is measured during recording.
    private func supportedProfiles(for device: AVCaptureDevice) throws -> [CaptureProfile] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let probe = try AVAssetWriter(outputURL: url, fileType: .mov)
        return CaptureProfile.allCases.filter { profile in
            format(profile, device: device, stabilize: false) != nil && VideoSide.allCases.allSatisfy {
                probe.canApply(outputSettings: MovieChannel.settings(profile, side: $0), forMediaType: .video)
            }
        }
    }

    func start(requested: CaptureProfile, controls: Controls, delegate: Delegate, samples: DispatchQueue)
        throws -> (CaptureProfile, CameraCapabilities, Conditions) {
        dispatchPrecondition(condition: .onQueue(queue))
        let camera = try primaryDevice()
        let modes = try supportedProfiles(for: camera)
        guard var profile = requested.bestAvailable(in: modes) else {
            throw RecordingError.camera("A câmara não oferece um formato compatível com os dois vídeos.")
        }
        let load = max(Conditions.systemLoad(), Conditions.cameraLoad(camera))
        switch QualityPolicy.preview(current: profile, supported: modes, load: load) {
        case .keep: break
        case .reduce(let safe): profile = safe
        case .stop: throw RecordingError.camera("Pressão excessiva. Deixa o iPhone arrefecer.")
        }
        guard let selectedFormat = format(profile, device: camera, stabilize: controls.stabilize) else {
            throw RecordingError.camera("O formato selecionado deixou de estar disponível.")
        }
        if session.isRunning || session.isInterrupted { session.stopRunning() }
        let av = AVAudioSession.sharedInstance()
        try av.setCategory(.record, mode: .videoRecording)
        try av.setActive(true)
        audioActive = true
        selected = nil
        try configure(camera: camera, format: selectedFormat, profile: profile,
                      controls: controls, delegate: delegate, samples: samples)
        device = camera
        rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
        selected = profile
        session.startRunning()
        guard session.isRunning else { throw RecordingError.camera("A sessão de câmara não arrancou.") }

        var capabilities = CameraCapabilities()
        capabilities.profiles = modes
        let minZoom = Double(max(1, camera.minAvailableVideoZoomFactor))
        let maxZoom = Double(min(camera.maxAvailableVideoZoomFactor, selectedFormat.videoMaxZoomFactor, 10))
        capabilities.zoom = minZoom...max(minZoom, maxZoom)
        capabilities.ev = max(-3, camera.minExposureTargetBias)...min(3, camera.maxExposureTargetBias)
        capabilities.manualFocus = camera.isLockingFocusWithCustomLensPositionSupported
        capabilities.tapFocus = camera.isFocusPointOfInterestSupported || camera.isExposurePointOfInterestSupported
        capabilities.standard = selectedFormat.isVideoStabilizationModeSupported(.standard)
            && video.connection(with: .video)?.isVideoStabilizationSupported == true
        return (profile, capabilities, conditions(refreshDisk: true))
    }

    private func configure(camera: AVCaptureDevice, format: AVCaptureDevice.Format,
                           profile: CaptureProfile, controls: Controls,
                           delegate: Delegate, samples: DispatchQueue) throws {
        guard let microphone = AVCaptureDevice.default(for: .audio) else {
            throw RecordingError.audio("Liga um microfone antes de gravar.")
        }
        let inputs = try [AVCaptureDeviceInput(device: camera), AVCaptureDeviceInput(device: microphone)]
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for current in session.outputs { session.removeOutput(current) }
        for current in session.inputs { session.removeInput(current) }
        session.automaticallyConfiguresApplicationAudioSession = false
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        for input in inputs {
            guard session.canAddInput(input) else { throw RecordingError.camera("Entrada de captura recusada.") }
            session.addInput(input)
        }
        // Assigning activeFormat inside this configuration also switches iOS
        // to input priority. Do not reject a camera based on a preset alone.
        if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }

        video.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(video) else { throw RecordingError.camera("Saída de vídeo indisponível.") }
        session.addOutput(video)
        guard session.canAddOutput(audio) else { throw RecordingError.audio("Saída de som indisponível.") }
        session.addOutput(audio)
        do {
            try camera.lockForConfiguration()
            defer { camera.unlockForConfiguration() }
            camera.activeFormat = format
            camera.automaticallyAdjustsVideoHDREnabled = false
            if camera.isVideoHDREnabled { camera.isVideoHDREnabled = false }
            camera.activeColorSpace = .sRGB
            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(profile.fps))
            camera.activeVideoMinFrameDuration = frameDuration
            camera.activeVideoMaxFrameDuration = frameDuration
            if camera.isSmoothAutoFocusSupported { camera.isSmoothAutoFocusEnabled = true }
            applyControls(controls, camera: camera, ramp: false)
        }
        video.automaticallyConfiguresOutputBufferDimensions = false
        video.deliversPreviewSizedOutputBuffers = false
        let nativeType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
        let supported = video.availableVideoPixelFormatTypes
        let formats = [nativeType, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                       kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        guard let chosen = formats.first(where: { supported.contains($0) }) else {
            throw RecordingError.camera("Nenhuma saída YCbCr de 8 bits disponível.")
        }
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: chosen]
        guard let connection = video.connection(with: .video), connection.isVideoRotationAngleSupported(0) else {
            throw RecordingError.camera("Não foi possível obter uma imagem sem rotação.")
        }
        connection.videoRotationAngle = 0
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        if connection.isVideoStabilizationSupported {
            let enabled = controls.stabilize && format.isVideoStabilizationModeSupported(.standard)
            connection.preferredVideoStabilizationMode = enabled ? .standard : .off
        }
        video.setSampleBufferDelegate(delegate, queue: samples)
        audio.setSampleBufferDelegate(delegate, queue: samples)
    }

    func conditions(refreshDisk: Bool) -> Conditions {
        dispatchPrecondition(condition: .onQueue(queue))
        if refreshDisk { space = Conditions.freeSpace() }
        let degrees = Double(rotation?.videoRotationAngleForHorizonLevelCapture ?? 90)
        return Conditions(system: Conditions.systemLoad(), camera: device.map(Conditions.cameraLoad) ?? .normal,
                          availableBytes: space, stabilized: video.connection(with: .video)?.activeVideoStabilizationMode == .standard,
                          rotation: SensorRotation(degrees: degrees))
    }

    private func applyControls(_ settings: Controls, camera: AVCaptureDevice, ramp: Bool) {
        let factor = min(max(CGFloat(settings.zoom), camera.minAvailableVideoZoomFactor),
                         camera.maxAvailableVideoZoomFactor, camera.activeFormat.videoMaxZoomFactor)
        if camera.isRampingVideoZoom { camera.cancelVideoZoomRamp() }
        if ramp { camera.ramp(toVideoZoomFactor: factor, withRate: 8) }
        else { camera.videoZoomFactor = factor }
        if let position = settings.focus, camera.isLockingFocusWithCustomLensPositionSupported {
            camera.setFocusModeLocked(lensPosition: min(max(position, 0), 1), completionHandler: nil)
        } else if camera.isFocusModeSupported(.continuousAutoFocus) {
            camera.focusMode = .continuousAutoFocus
        }
        if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
        camera.setExposureTargetBias(min(max(settings.exposure, camera.minExposureTargetBias),
                                        camera.maxExposureTargetBias), completionHandler: nil)
    }

    func adjust(_ controls: Controls, focusPoint: Point2?, failure: @escaping (String) -> Void) {
        queue.async { [self] in
            guard let device, selected != nil else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                applyControls(controls, camera: device, ramp: true)
                if let point = focusPoint {
                    let target = CGPoint(x: point.x, y: point.y)
                    if device.isFocusPointOfInterestSupported && controls.focus == nil {
                        device.focusPointOfInterest = target
                        if device.isFocusModeSupported(.autoFocus) { device.focusMode = .autoFocus }
                    }
                    if device.isExposurePointOfInterestSupported {
                        device.exposurePointOfInterest = target
                        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                    }
                }
            } catch { failure("A câmara recusou o ajuste.") }
        }
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(queue))
        // Also cancel a pending start after a system interruption.
        session.stopRunning()
        video.setSampleBufferDelegate(nil, queue: nil)
        audio.setSampleBufferDelegate(nil, queue: nil)
        if audioActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioActive = false
        }
        selected = nil
        device = nil
        rotation = nil
    }
}
