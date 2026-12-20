// HorizonCamera CaptureEngine (ce39bdee44), layer-editor (9f5eca5b4e),
// Aicoco-coder (75917b8459) and Akylas (b315068a22). MIT, see bundled notices.
import AVFoundation
import UIKit

enum MicrophoneChoice: String, CaseIterable, Identifiable {
    case automatic = "Automático"
    case builtIn = "iPhone"
    case bluetooth = "Bluetooth"
    case external = "USB / cabo"
    var id: String { rawValue }

    /// Keep a stereo playback route eligible. HFP is deliberately opt-in:
    /// requesting HFP on a headset that supports both can downgrade A2DP.
    var mode: AVAudioSession.Mode {
        if #available(iOS 26, *), self == .bluetooth { return .default }
        return .videoRecording
    }

    var options: AVAudioSession.CategoryOptions {
        var result: AVAudioSession.CategoryOptions = [.mixWithOthers, .allowBluetoothA2DP, .defaultToSpeaker]
        if self == .bluetooth {
            result.insert(.allowBluetoothHFP)
            if #available(iOS 26, *) { result.insert(.bluetoothHighQualityRecording) }
        }
        return result
    }

    static func classify(_ type: AVAudioSession.Port) -> Self {
        switch type {
        case .builtInMic: return .builtIn
        case .bluetoothHFP, .bluetoothLE: return .bluetooth
        case .usbAudio, .headsetMic, .lineIn: return .external
        default: return .automatic
        }
    }
}

struct CameraCapabilities {
    var sensorSummary = ""
    var thermalReduction = false
    var profiles: [CaptureProfile] = []
    var routes: [CameraRoute] = []
    var lensNames: [Lens: String] = [:]
    var zoom = 1.0...1.0
    var native2x = false
    var ev: ClosedRange<Float> = 0...0
    var iso: ClosedRange<Float>?
    var shutter: ClosedRange<Double>?
    var manualWhiteBalance = false
    var torch = false
    var manualFocus = false
    var tapFocus = false
    var standard = false
    var nativeZoomLimit: Double = 1
    var stabilizationModes = [String]()
    var adaptiveStabilization = false
    var log = false
    var hdr = false
    var logSensorFormats: [UInt32] = []
    var unstableProfiles: [String] = []
    var alternateColorProfiles: [CaptureProfile] = []
    var microphone = false
    var windAvailable = false
    var tapSecondary = false
}

struct Controls {
    var zoom: Double = 1
    var exposure: Float = 0
    var focus: Float?
    var stabilize = true
    var audioPreference = MicrophoneChoice.automatic
    var voiceEnhancement = false
    var windReduction = true
    var iso: Float?
    var shutter: Double?
    var kelvin: Float?
    /// Green-magenta shift, in AVFoundation tint units.
    var tint: Float?
    var torch = false
    var mirrorFront = false
}

private struct FormatKey: Hashable {
    let width: Int
    let height: Int
    let fps: Int
    let eco: Bool
    let log: Bool
    let hdr: Bool

    init(_ p: CaptureProfile, multi: Bool) {
        width = multi ? p.horizontal.resolution.width : p.width
        height = multi ? p.vertical.resolution.width : p.height
        fps = p.fps
        eco = !multi && !p.isUHD && p.quality == .eco
        log = p.log
        hdr = p.hdr
    }
}

/// All graph edits, capability checks and device mutations run on this one queue.
final class CameraHardware {
    typealias Delegate = AVCaptureVideoDataOutputSampleBufferDelegate & AVCaptureAudioDataOutputSampleBufferDelegate
    private(set) var session = AVCaptureSession()
    private(set) var video = AVCaptureVideoDataOutput()
    private(set) var otherVideo: AVCaptureVideoDataOutput?
    private(set) var audio = AVCaptureAudioDataOutput()
    let queue = DispatchQueue(label: "appcam.camera.session", qos: .userInitiated)
    private var devices: [AVCaptureDevice] = []
    private var inputs: [AVCaptureDeviceInput] = []
    private var rotations: [AVCaptureDevice.RotationCoordinator] = []
    private var audioActive = false
    private var captureMic: AVCaptureDeviceInput?
    private var audioChoice: MicrophoneChoice?
    private var space: Int64?
    private var selected: CaptureProfile?
    private var supportedModes = [AVCaptureVideoStabilizationMode]()
    private var outputs: [AVCaptureVideoDataOutput] { [video, otherVideo].compactMap { $0 } }

    private func discover() -> ([Lens: AVCaptureDevice], [CameraRoute], [Lens: String]) {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera, .builtInTrueDepthCamera],
            mediaType: .video, position: .unspecified)
        var cameras = [Lens: AVCaptureDevice]()
        for device in discovery.devices {
            if device.position == .front && device.deviceType == .builtInWideAngleCamera { cameras[.front] = device }
            if device.position != .back { continue }
            if device.deviceType == .builtInWideAngleCamera { cameras[.main] = device }
            if device.deviceType == .builtInUltraWideCamera { cameras[.ultra] = device }
            if device.deviceType == .builtInTelephotoCamera { cameras[.tele] = device }
        }
        // Prefer the wide front lens, unless only TrueDepth belongs to a
        // supported pair with the primary rear lens. Only video is connected.
        if let depth = discovery.devices.first(where: { $0.position == .front && $0.deviceType == .builtInTrueDepthCamera }) {
            if cameras[.front] == nil { cameras[.front] = depth }
            if AVCaptureMultiCamSession.isMultiCamSupported, let rear = cameras[.main] {
                let sets = discovery.supportedMultiCamDeviceSets
                func supportsPair(_ front: AVCaptureDevice) -> Bool {
                    sets.contains { $0.contains(rear) && $0.contains(front) }
                        && front.formats.contains { $0.isMultiCamSupported }
                }
                if let wide = cameras[.front], !supportsPair(wide), supportsPair(depth) {
                    cameras[.front] = depth
                }
            }
        }
        let available = Lens.allCases.filter { cameras[$0] != nil }
        var routes = available.map { CameraRoute(primary: $0) }
        var names: [Lens: String] = [.main: "1×", .ultra: "0,5×", .front: "Frontal", .tele: "Tele"]
        // Read real optical switching boundaries from the virtual rear camera.
        if let triple = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back) {
            let factors = [1.0] + triple.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
            let physical = triple.constituentDevices
            if factors.count == physical.count,
               let wide = physical.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }),
               let tele = physical.firstIndex(where: { $0.deviceType == .builtInTelephotoCamera }) {
                names[.tele] = String(format: "%.1g×", factors[tele] / factors[wide])
            }
        }
        if AVCaptureMultiCamSession.isMultiCamSupported {
            let sets = discovery.supportedMultiCamDeviceSets
            for primary in available {
                for secondary in available where primary != secondary {
                    guard let a = cameras[primary], let b = cameras[secondary],
                          sets.contains(where: { $0.contains(a) && $0.contains(b) }),
                          [a, b].allSatisfy({ $0.formats.contains(where: { $0.isMultiCamSupported }) }) else { continue }
                    routes.append(CameraRoute(primary: primary, secondary: secondary))
                }
            }
        }
        return (cameras, routes, names)
    }

    private func findFormat(_ p: CaptureProfile, side: VideoSide, camera: AVCaptureDevice,
                            multi: Bool, stabilize: Bool) -> AVCaptureDevice.Format? {
        var best: AVCaptureDevice.Format?
        var bestRank = Int.min
        for format in camera.formats {
            let description = format.formatDescription
            let type = CMFormatDescriptionGetMediaSubType(description)
            let full = type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            guard !multi || format.isMultiCamSupported,
                  !format.unsupportedCaptureOutputClasses.contains(where: { $0 == AVCaptureVideoDataOutput.self }),
                  format.videoSupportedFrameRateRanges.contains(where: {
                      $0.minFrameRate <= Double(p.fps) && $0.maxFrameRate >= Double(p.fps)
                  }) else { continue }
            if p.log {
                // The sensor's native FourCC and the video output format may differ.
                // Require a genuine Apple Log mode here, then 10-bit YCbCr at the output.
                guard #available(iOS 17.4, *), !multi, format.supportedColorSpaces.contains(.appleLog) else { continue }
            } else if p.hdr {
                // One camera only: HLG with BT.2020 on a 10-bit sensor format.
                guard !multi, type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                      format.supportedColorSpaces.contains(.HLG_BT2020) else { continue }
            } else {
                guard full || type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                      format.supportedColorSpaces.contains(.sRGB) else { continue }
            }
            let dimensions = CMVideoFormatDescriptionGetDimensions(description)
            let candidate = SensorCandidate(width: Int(dimensions.width), height: Int(dimensions.height),
                fullRange: full, binned: format.isVideoBinned,
                supportsStandardStabilization: format.isVideoStabilizationModeSupported(.standard))
            var rank: Int
            if multi {
                let mode = p[side].resolution
                guard candidate.width == mode.width, candidate.height == mode.height else { continue }
                rank = candidate.binned ? 20 : 10
                if stabilize && candidate.supportsStandardStabilization { rank += 100 }
            } else {
                guard let score = candidate.rank(for: p, stabilize: stabilize) else { continue }
                rank = score
            }
            if !full { rank += 15 }
            if p.tenBit && type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange { rank += 200 }
            if rank > bestRank { bestRank = rank; best = format }
        }
        return best
    }

    func start(requested: CaptureProfile, route: CameraRoute, kind: CaptureKind, controls: Controls,
               delegate: Delegate, samples: DispatchQueue) throws -> (CaptureProfile, CameraCapabilities, Conditions) {
        var requested = requested
        dispatchPrecondition(condition: .onQueue(queue))
        let enableMic = kind == .video && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        stop(keepAudio: enableMic)
        let (cameras, routes, names) = discover()
        guard routes.contains(route), let primary = cameras[route.primary] else {
            throw RecordingError.camera("O iPhone não oferece esta combinação de câmaras.")
        }
        devices = [primary]
        if let lens = route.secondary, let secondary = cameras[lens] { devices.append(secondary) }
        let multi = route.isMulti
        var caps = CameraCapabilities()
        // Enumerate before the pipeline's safety limits and pixel-format filters.
        if kind == .video && !multi {
            var inventory = [String: [String]]()
            for (lens, camera) in cameras {
                for rate in [30, 60] {
                    let available = camera.formats.filter { format in
                        !format.unsupportedCaptureOutputClasses.contains(where: { $0 == AVCaptureVideoDataOutput.self }) &&
                        format.videoSupportedFrameRateRanges.contains {
                            $0.minFrameRate <= Double(rate) && $0.maxFrameRate >= Double(rate)
                        }
                    }
                    let sizes = available.map { CMVideoFormatDescriptionGetDimensions($0.formatDescription) }
                    inventory["\(lens.rawValue)-\(rate)"] = Set(sizes.map { "\($0.width)x\($0.height)" }).sorted()
                    if lens == route.primary, rate == 30,
                       let largest = sizes.max(by: { min($0.width, $0.height) < min($1.width, $1.height) }) {
                        let edge = min(largest.width, largest.height)
                        caps.sensorSummary = "Menor lado máximo a 30 FPS: \(edge) px. Dois recortes 4K sem ampliação exigem 3840 px em cada eixo."
                    }
                }
            }
            if let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
               let data = try? JSONEncoder().encode(inventory) {
                try? data.write(to: cache.appendingPathComponent("VideoFormats13.json"), options: .atomic)
            }
        }
        caps.routes = routes
        caps.lensNames = names
        caps.microphone = enableMic
        if #available(iOS 17.4, *), !multi, kind == .video {
            let logFormats = primary.formats.filter { $0.supportedColorSpaces.contains(.appleLog) }
            caps.logSensorFormats = Set(logFormats.map { CMFormatDescriptionGetMediaSubType($0.formatDescription) }).sorted()
            caps.log = !logFormats.isEmpty
        }
        guard !requested.log || caps.log else { throw RecordingError.camera("Apple Log indisponível nesta configuração.") }
        if !multi, kind == .video {
            caps.hdr = primary.formats.contains { format in
                format.supportedColorSpaces.contains(.HLG_BT2020) &&
                    CMFormatDescriptionGetMediaSubType(format.formatDescription) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            }
        }
        // A lens or camera without HLG formats falls back to SDR instead of failing.
        if requested.hdr && !caps.hdr { requested.hdr = false }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var formatTable: [FormatKey: [AVCaptureDevice.Format]] = [:]
        var encoderTable: [String: Bool] = [:]
        var tried = Set<FormatKey>()
        let restricted = route == .rear && kind == .video ? TrialReport.restrictedModes() : []
        caps.unstableProfiles = restricted.sorted()
        func excluded(_ p: CaptureProfile) -> Bool {
            if p.quality.proRes { return restricted.contains(p.label) }
            guard !p.tenBit, !restricted.isEmpty else { return false }
            var normal = p
            normal.quality = .standard
            return restricted.contains(normal.label)
        }
        let layout: OutputLayout = multi && kind == .video ? requested.layout : .hv
        requested.layout = layout
        var candidates = CaptureProfile.choices(log: requested.log, hdr: requested.hdr).map { $0.withLayout(layout) }
        if !requested.tenBit && kind == .video && route == .rear && EncoderSurvey.load(pro: true)?.proPlan != nil {
            candidates.append(.mixedPro)
        }
        if !requested.tenBit && kind == .video && !multi && Self.proResStorage && RealtimeEncoder.hardwareProRes {
            candidates.append(.landscapeLT)
            candidates.append(.portraitLT)
            candidates.append(.proRes4K)
            candidates.append(.portraitHQ)
        }
        let modes = candidates.filter { p in
            if excluded(p) { return false }
            if kind == .photo && (p.fps != 30 || p.minimumFPS != 30 || p.quality != .standard) { return false }
            let key = FormatKey(p, multi: multi)
            if tried.insert(key).inserted {
                let formats = devices.enumerated().compactMap { index, camera in
                    findFormat(p, side: index == 0 ? .horizontal : .vertical, camera: camera,
                               multi: multi, stabilize: controls.stabilize)
                }
                if formats.count == devices.count { formatTable[key] = formats }
            }
            guard formatTable[key] != nil else { return false }
            if p == .mixedPro { return true } // The measured VT path writes compressed MOV samples.
            return kind == .photo || VideoSide.allCases.allSatisfy { side in
                let identifier = side.id + p[side].id + String(p.quality.rawValue) + Self.colorKey(p)
                if let cached = encoderTable[identifier] { return cached }
                let ok = writer.canApply(outputSettings: MovieChannel.settings(p, side: side), forMediaType: .video)
                encoderTable[identifier] = ok
                return ok
            }
        }
        if caps.log || caps.hdr {
            var valid = [FormatKey: Bool]()
            var sideValidation = [String: Bool]()
            // The other colour families this camera offers: SDR, Apple Log, HDR.
            let families = [(false, false), (true, false), (false, true)].filter { family in
                (family.0 != requested.log || family.1 != requested.hdr) && (!family.0 || caps.log) && (!family.1 || caps.hdr)
            }
            caps.alternateColorProfiles = families.flatMap { CaptureProfile.choices(log: $0.0, hdr: $0.1) }.filter { p in
                if excluded(p) { return false }
                let key = FormatKey(p, multi: false)
                if valid[key] == nil {
                    valid[key] = findFormat(p, side: .horizontal, camera: primary, multi: false,
                                            stabilize: controls.stabilize) != nil
                }
                guard valid[key] == true else { return false }
                return VideoSide.allCases.allSatisfy { side in
                    let identifier = side.id + p[side].id + String(p.quality.rawValue) + Self.colorKey(p)
                    if let cached = sideValidation[identifier] { return cached }
                    let ok = writer.canApply(outputSettings: MovieChannel.settings(p, side: side), forMediaType: .video)
                    sideValidation[identifier] = ok
                    return ok
                }
            }
            if !requested.log { caps.log = caps.alternateColorProfiles.contains { $0.log } }
            if !requested.hdr { caps.hdr = caps.alternateColorProfiles.contains { $0.hdr } }
        }
        // Leaving a fixed ProRes profile lands on the standard HEVC pair, not on "Alta".
        if requested.quality.proRes && !modes.contains(requested),
           let plain = [CaptureProfile.mixed30, .hd30].first(where: modes.contains) {
            requested = plain
        }
        let baseline = CaptureProfile.hd30.withLayout(layout)
        guard let initial = requested.bestAvailable(in: modes) ?? modes.first(where: { $0 == baseline }) ?? modes.first,
              let initialFormats = formatTable[FormatKey(initial, multi: multi)] else {
            throw RecordingError.camera("Não há formatos compatíveis para as duas saídas.")
        }
        try setupGraph(multi: multi, microphone: enableMic, formats: initialFormats, profile: initial,
                       controls: controls)
        var eligible = modes
        if multi {
            // Validate each unique sensor combination against the *actual* graph.
            // No copying of single-camera capability claims into a MultiCam menu.
            var accepted = Set<FormatKey>()
            var measured = Set<FormatKey>()
            for p in modes {
                let key = FormatKey(p, multi: true)
                guard measured.insert(key).inserted, let formats = formatTable[key] else { continue }
                do {
                    try fixFormat(formats, profile: p, controls: controls)
                    if affordable { accepted.insert(key) }
                } catch { continue }
            }
            eligible = modes.filter { accepted.contains(FormatKey($0, multi: true)) }
        }
        guard var profile = requested.bestAvailable(in: eligible) ?? eligible.first(where: { $0 == baseline }) ?? eligible.first else {
            throw RecordingError.camera("Este par de câmaras excede o orçamento do iPhone.")
        }
        let pressure = max(Conditions.systemLoad(), devices.map(Conditions.cameraLoad).max() ?? .normal)
        switch QualityPolicy.preview(current: profile, supported: eligible, load: pressure) {
        case .keep: break
        case .reduce(let safe):
            caps.thermalReduction = true
            profile = safe
        case .stop: throw RecordingError.camera("Pressão excessiva. Deixa o iPhone arrefecer.")
        }
        if kind == .video {
            // Only prepare a real pair for the selected settings, never dozens of
            // sessions on every slider change. Remove rejected configurations.
            while !MovieChannel.canPrepareEncoders(profile) {
                let rejected = profile
                // A refused ProRes session says nothing about HEVC at the same size.
                if rejected.quality.proRes { eligible.removeAll { $0 == rejected } } else {
                    eligible.removeAll { $0.horizontal.resolution == rejected.horizontal.resolution &&
                        $0.vertical.resolution == rejected.vertical.resolution && $0.fps >= rejected.fps }
                }
                guard let safe = rejected.nextLower(in: eligible) else {
                    throw RecordingError.capacity("O iPhone não conseguiu reservar os dois codificadores.")
                }
                profile = safe
            }
        }
        guard let formats = formatTable[FormatKey(profile, multi: multi)] else {
            throw RecordingError.camera("O formato deixou de estar disponível.")
        }
        try fixFormat(formats, profile: profile, controls: controls)
        guard affordable else { throw RecordingError.capacity("O custo das câmaras excedeu o limite.") }
        rotations = devices.map { AVCaptureDevice.RotationCoordinator(device: $0, previewLayer: nil) }
        selected = profile
        for pipe in outputs { pipe.setSampleBufferDelegate(delegate, queue: samples) }
        if enableMic { audio.setSampleBufferDelegate(delegate, queue: samples) }
        session.startRunning()
        guard session.isRunning else { throw RecordingError.camera("A sessão de câmara não arrancou.") }

        let format = primary.activeFormat
        caps.profiles = eligible
        if let second = devices.dropFirst().first {
            caps.tapSecondary = second.isFocusPointOfInterestSupported || second.isExposurePointOfInterestSupported
        }
        if #available(iOS 18.0, *) {
            caps.windAvailable = captureMic?.isWindNoiseRemovalSupported == true
        }
        let minZoom = Double(max(1, primary.minAvailableVideoZoomFactor))
        let maxZoom = Double(min(primary.maxAvailableVideoZoomFactor, format.videoMaxZoomFactor, 10))
        caps.zoom = minZoom...max(minZoom, maxZoom)
        caps.native2x = format.secondaryNativeResolutionZoomFactors.contains(2.0)
        caps.nativeZoomLimit = Double(format.videoZoomFactorUpscaleThreshold)
        caps.ev = max(-3, primary.minExposureTargetBias)...min(3, primary.maxExposureTargetBias)
        caps.manualFocus = primary.isLockingFocusWithCustomLensPositionSupported
        caps.tapFocus = primary.isFocusPointOfInterestSupported || primary.isExposurePointOfInterestSupported
        caps.stabilizationModes = supportedModes.map(Self.stabilizerName)
        caps.adaptiveStabilization = Self.preferredStabilizer(supportedModes, profile: profile, multi: devices.count > 1, motion: .calm)
            != Self.preferredStabilizer(supportedModes, profile: profile, multi: devices.count > 1, motion: .strong)
        caps.standard = !caps.stabilizationModes.isEmpty
        if primary.isExposureModeSupported(.custom), format.minISO < format.maxISO {
            let low = format.minExposureDuration.seconds
            let high = min(format.maxExposureDuration.seconds, 1.0 / Double(profile.fps))
            if low.isFinite && high.isFinite && low > 0 && low < high {
                caps.iso = format.minISO...format.maxISO
                caps.shutter = low...high
            }
        }
        caps.manualWhiteBalance = primary.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        caps.torch = primary.hasTorch && primary.isTorchModeSupported(.on)
        return (profile, caps, conditions(refreshDisk: true))
    }

    private var affordable: Bool {
        guard let graph = session as? AVCaptureMultiCamSession else { return true }
        return graph.hardwareCost <= 1 && graph.systemPressureCost <= 1
    }

    private func setupGraph(multi: Bool, microphone: Bool, formats: [AVCaptureDevice.Format],
                            profile: CaptureProfile, controls: Controls) throws {
        if microphone {
            let av = AVAudioSession.sharedInstance()
            let choice = controls.audioPreference
            if !audioActive || audioChoice != choice || av.category != .playAndRecord ||
                !av.categoryOptions.contains(.mixWithOthers) || av.mode != choice.mode {
                do {
                    try av.setCategory(.playAndRecord, mode: choice.mode, options: choice.options)
                    try av.setActive(true)
                } catch {
                    guard #available(iOS 26, *), choice == .bluetooth else { throw error }
                    // Older or restricted routes may accept only the hands-free profile.
                    try av.setCategory(.playAndRecord, mode: choice.mode,
                                       options: choice.options.subtracting(.bluetoothHighQualityRecording))
                    try av.setActive(true)
                }
                audioActive = true
                audioChoice = choice
            }
            if choice == .automatic {
                if av.preferredInput != nil { try av.setPreferredInput(nil) }
            } else if let port = av.availableInputs?.first(where: { MicrophoneChoice.classify($0.portType) == choice }) {
                if av.preferredInput?.uid != port.uid { try av.setPreferredInput(port) }
            } else {
                throw RecordingError.audio("Esse microfone não está disponível. Confere a ligação.")
            }
        }
        session = multi ? AVCaptureMultiCamSession() : AVCaptureSession()
        video = AVCaptureVideoDataOutput()
        otherVideo = multi ? AVCaptureVideoDataOutput() : nil
        audio = AVCaptureAudioDataOutput()
        inputs = try devices.map { try AVCaptureDeviceInput(device: $0) }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.usesApplicationAudioSession = true
        session.automaticallyConfiguresApplicationAudioSession = false
        if #available(iOS 18.0, *) { session.configuresApplicationAudioSessionToMixWithOthers = true }
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        let pipes = outputs
        for (index, input) in inputs.enumerated() {
            if multi { try tune(input.device, format: formats[index], profile: profile, controls: nil) }
            pipes[index].alwaysDiscardsLateVideoFrames = true
            try connect(input, to: pipes[index], media: .video)
        }
        if microphone {
            guard let mic = AVCaptureDevice.default(for: .audio) else {
                throw RecordingError.audio("Liga um microfone antes de gravar.")
            }
            let input = try AVCaptureDeviceInput(device: mic)
            try connect(input, to: audio, media: .audio)
            captureMic = input
            if #available(iOS 18.0, *), input.isWindNoiseRemovalSupported {
                input.isWindNoiseRemovalEnabled = controls.windReduction
            }
        }
        if !multi && session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }
    }

    private func connect(_ input: AVCaptureDeviceInput, to output: AVCaptureOutput, media: AVMediaType) throws {
        guard session.canAddInput(input) else { throw RecordingError.camera("Entrada de captura recusada.") }
        session.addInputWithNoConnections(input)
        guard session.canAddOutput(output) else { throw RecordingError.camera("Saída de captura recusada.") }
        session.addOutputWithNoConnections(output)
        guard let port = input.ports.first(where: { $0.mediaType == media }) else {
            throw RecordingError.camera("A entrada não oferece o tipo de sinal necessário.")
        }
        let connection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(connection) else { throw RecordingError.camera("Ligação de captura recusada.") }
        session.addConnection(connection)
    }

    private static func colorKey(_ p: CaptureProfile) -> String { p.log ? "L" : (p.hdr ? "H" : "") }

    /// Apple limits 4K ProRes to iPhones with 256 GB or more.
    private static var proResStorage: Bool {
        let values = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeTotalCapacityKey])
        return (values?.volumeTotalCapacity ?? 0) >= 200_000_000_000
    }

    private func tune(_ camera: AVCaptureDevice, format: AVCaptureDevice.Format, profile: CaptureProfile,
                      controls: Controls?) throws {
        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        camera.activeFormat = format
        camera.automaticallyAdjustsVideoHDREnabled = false
        if camera.isVideoHDREnabled && format.isVideoHDRSupported { camera.isVideoHDREnabled = false }
        camera.activeColorSpace = profile.log ? .appleLog : (profile.hdr ? .HLG_BT2020 : .sRGB)
        let duration = CMTime(value: 1, timescale: CMTimeScale(profile.fps))
        camera.activeVideoMinFrameDuration = duration
        camera.activeVideoMaxFrameDuration = duration
        if camera.isSmoothAutoFocusSupported { camera.isSmoothAutoFocusEnabled = true }
        // Changing low-light boost can cost sensor frames. Do not enable it
        // during high-rate, MultiCam, Log or manually timed capture.
        if camera.isLowLightBoostSupported {
            camera.automaticallyEnablesLowLightBoostWhenAvailable = profile.fps <= 30 &&
                !profile.tenBit && devices.count == 1 && controls?.iso == nil
        }
        if let controls { applyControls(controls, camera: camera, ramp: false) }
    }

    private static func stabilizerName(_ mode: AVCaptureVideoStabilizationMode) -> String {
        if #available(iOS 26, *), mode == .lowLatency { return "Baixa latência" }
        switch mode {
        case .off: return "Desligada"
        case .standard: return "Padrão"
        case .cinematic: return "Cinema"
        case .cinematicExtended: return "Cinema ampliado"
        default: return "Automática"
        }
    }

    private func stabilizationModes(_ formats: [AVCaptureDevice.Format],
                                    profile: CaptureProfile) -> [AVCaptureVideoStabilizationMode] {
        let pipes = outputs
        guard pipes.count == formats.count, !formats.isEmpty,
              pipes.allSatisfy({ $0.connection(with: .video)?.isVideoStabilizationSupported == true }) else { return [] }
        var modes: [AVCaptureVideoStabilizationMode] = [.standard]
        if #available(iOS 26, *) { modes.insert(.lowLatency, at: 0) }
        if pipes.count == 1, profile.fps <= 30, !profile.log, profile.quality != .eco, !profile.dualProRes {
            modes.append(contentsOf: [.cinematic, .cinematicExtended])
        }
        return modes.filter { mode in formats.allSatisfy { $0.isVideoStabilizationModeSupported(mode) } }
    }

    static func preferredStabilizer(_ supported: [AVCaptureVideoStabilizationMode],
                                    profile: CaptureProfile, multi: Bool,
                                    motion: MotionIntensity) -> AVCaptureVideoStabilizationMode {
        // Keep ordinary SDR preview on a fixed, short stabilization path.
        // Changes to the camera's temporal filter can stall incoming frames.
        if profile.fps >= 50 || multi || (!profile.tenBit && !profile.quality.proRes) {
            if #available(iOS 26, *), supported.contains(.lowLatency) { return .lowLatency }
            if !profile.isUHD && supported.contains(.standard) { return .standard }
        }
        if profile.fps <= 30 && !multi && !profile.log && profile.quality != .eco {
            if motion == .strong && supported.contains(.cinematicExtended) { return .cinematicExtended }
            if motion >= .moving && supported.contains(.cinematic) { return .cinematic }
        }
        if supported.contains(.standard) { return .standard }
        if #available(iOS 26, *), supported.contains(.lowLatency) { return .lowLatency }
        return .off
    }

    /// This is called by the preview poll only. Recording and arming leave the
    /// active connection alone, including transitions between pause and resume.
    func updatePreviewStabilization(_ movement: MotionIntensity) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let selected, devices.count == 1, session.isRunning,
              let connection = video.connection(with: .video), connection.isVideoStabilizationSupported else { return }
        let mode = Self.preferredStabilizer(supportedModes, profile: selected, multi: false, motion: movement)
        if connection.preferredVideoStabilizationMode != mode {
            connection.preferredVideoStabilizationMode = mode
        }
    }

    private func fixFormat(_ formats: [AVCaptureDevice.Format], profile: CaptureProfile,
                           controls: Controls) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        let pipes = outputs
        for (index, input) in inputs.enumerated() {
            let camera = input.device
            if session is AVCaptureMultiCamSession { input.videoMinFrameDurationOverride = .invalid }
            // The secondary keeps neutral controls, but never switches off a shared torch.
            var neutral = Controls()
            neutral.torch = controls.torch
            try tune(camera, format: formats[index], profile: profile,
                     controls: index == 0 ? controls : neutral)
            if session is AVCaptureMultiCamSession {
                input.videoMinFrameDurationOverride = CMTime(value: 1, timescale: CMTimeScale(profile.fps))
            }
            let pipe = pipes[index]
            pipe.automaticallyConfiguresOutputBufferDimensions = false
            pipe.deliversPreviewSizedOutputBuffers = false
            let expected = MovieChannel.pixelType(for: profile)
            let supported = pipe.availableVideoPixelFormatTypes
            let actual: OSType
            if supported.contains(expected) { actual = expected }
            else if profile.tenBit && supported.contains(kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange) {
                actual = kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
            } else if !profile.tenBit && supported.contains(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
                actual = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            } else { throw RecordingError.camera("Não há uma saída YCbCr compatível com este perfil.") }
            pipe.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: actual]
            guard let connection = pipe.connection(with: .video), connection.isVideoRotationAngleSupported(0) else {
                throw RecordingError.camera("Não foi possível obter uma imagem sem rotação.")
            }
            connection.videoRotationAngle = 0
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        }
        // Query after both active formats are installed. Mixed latency modes
        // would defeat the bounded frame matcher on a multi-camera session.
        supportedModes = stabilizationModes(formats, profile: profile)
        let mode: AVCaptureVideoStabilizationMode = controls.stabilize ?
            Self.preferredStabilizer(supportedModes, profile: profile, multi: devices.count > 1, motion: .calm) : .off
        for pipe in pipes {
            if let connection = pipe.connection(with: .video), connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = mode
            }
        }
    }

    func conditions(refreshDisk: Bool) -> Conditions {
        dispatchPrecondition(condition: .onQueue(queue))
        if refreshDisk { space = Conditions.freeSpace() }
        let angles = rotations.map { SensorRotation(degrees: Double($0.videoRotationAngleForHorizonLevelCapture)) }
        let multi = session as? AVCaptureMultiCamSession
        var reading = Conditions(system: Conditions.systemLoad(), camera: devices.map(Conditions.cameraLoad).max() ?? .normal,
            availableBytes: space, stabilized: outputs.allSatisfy {
                ($0.connection(with: .video)?.activeVideoStabilizationMode ?? .off) != .off
            },
            rotation: angles.first ?? .right, secondaryRotation: angles.dropFirst().first,
            hardwareCost: multi?.hardwareCost, pressureCost: multi?.systemPressureCost)
        reading.stabilization = outputs.map { Self.stabilizerName($0.connection(with: .video)?.activeVideoStabilizationMode ?? .off) }
        if let camera = devices.first {
            reading.sensorZoom = Double(camera.videoZoomFactor)
            reading.boost = camera.isLowLightBoostSupported && camera.isLowLightBoostEnabled
            reading.iso = camera.iso
            reading.shutter = camera.exposureDuration.seconds
            let gains = camera.deviceWhiteBalanceGains
            let maxGain = camera.maxWhiteBalanceGain
            if [gains.redGain, gains.greenGain, gains.blueGain].allSatisfy({ $0 >= 1 && $0 <= maxGain }) {
                let values = camera.temperatureAndTintValues(for: gains)
                reading.kelvin = values.temperature
                reading.tint = values.tint
            }
            reading.torch = camera.hasTorch && camera.isTorchActive
        }
        if audioActive {
            let sound = AVAudioSession.sharedInstance()
            let route = sound.currentRoute
            reading.audioInput = route.inputs.first.map { MicrophoneChoice.classify($0.portType) }
            reading.bluetoothStereo = route.outputs.contains { $0.portType == .bluetoothA2DP }
            reading.headsetOutput = route.outputs.contains { $0.portType == .bluetoothHFP }
            if #available(iOS 26, *) {
                reading.bluetoothHQ = route.inputs.contains {
                    $0.bluetoothMicrophoneExtension?.highQualityRecording.isEnabled == true
                }
            }
            reading.otherAudio = sound.isOtherAudioPlaying
            let types = sound.availableInputs?.map { MicrophoneChoice.classify($0.portType) } ?? []
            reading.externalMic = types.contains(.external)
            reading.bluetoothMic = types.contains(.bluetooth)
            if #available(iOS 18.0, *) { reading.windActive = captureMic?.isWindNoiseRemovalEnabled == true }
        }
        if !affordable { reading.camera = max(.serious, reading.camera) }
        return reading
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
        if let iso = settings.iso, let seconds = settings.shutter, camera.isExposureModeSupported(.custom) {
            let format = camera.activeFormat
            let duration = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
            let longest = min(format.maxExposureDuration, camera.activeVideoMinFrameDuration)
            let value = min(max(duration, format.minExposureDuration), longest)
            camera.setExposureModeCustom(duration: value, iso: min(max(iso, format.minISO), format.maxISO),
                                         completionHandler: nil)
        } else {
            if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
            camera.setExposureTargetBias(min(max(settings.exposure, camera.minExposureTargetBias),
                                             camera.maxExposureTargetBias), completionHandler: nil)
        }
        if settings.kelvin != nil || settings.tint != nil, camera.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
            // Keep the automatic value for whichever axis the user did not set.
            let current = camera.temperatureAndTintValues(for: camera.deviceWhiteBalanceGains)
            let k = settings.kelvin ?? (current.temperature.isFinite ? current.temperature : 5_500)
            let t = settings.tint ?? (current.tint.isFinite ? current.tint : 0)
            let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: min(9_000, max(2_500, k)),
                                                                             tint: min(150, max(-150, t)))
            var gains = camera.deviceWhiteBalanceGains(for: values)
            let high = camera.maxWhiteBalanceGain
            func clamp(_ value: Float) -> Float { value.isFinite ? min(high, max(1, value)) : 1 }
            gains.redGain = clamp(gains.redGain)
            gains.greenGain = clamp(gains.greenGain)
            gains.blueGain = clamp(gains.blueGain)
            camera.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        } else if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            camera.whiteBalanceMode = .continuousAutoWhiteBalance
        }
        if camera.hasTorch {
            // The torch can become unavailable under heat. Never force it on then.
            if settings.torch && camera.isTorchAvailable && camera.isTorchModeSupported(.on) {
                if camera.torchMode != .on { camera.torchMode = .on }
            } else if camera.isTorchModeSupported(.off), camera.torchMode != .off {
                camera.torchMode = .off
            }
        }
    }

    func track(_ point: Point2, secondary: Bool) {
        queue.async { [self] in
            let i = secondary ? 1 : 0
            guard devices.indices.contains(i), selected != nil else { return }
            let camera = devices[i]
            guard camera.isFocusPointOfInterestSupported,
                  camera.isFocusModeSupported(.continuousAutoFocus),
                  (try? camera.lockForConfiguration()) != nil else { return }
            defer { camera.unlockForConfiguration() }
            camera.focusPointOfInterest = CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
            camera.focusMode = .continuousAutoFocus
        }
    }

    func adjust(_ controls: Controls, focusPoint: Point2?, secondary: Bool, failure: @escaping (String) -> Void) {
        queue.async { [self] in
            let index = secondary ? 1 : 0
            guard devices.indices.contains(index), selected != nil else { return }
            let camera = devices[index]
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                if !secondary { applyControls(controls, camera: camera, ramp: true) }
                if let point = focusPoint {
                    let target = CGPoint(x: point.x, y: point.y)
                    if camera.isFocusPointOfInterestSupported && (secondary || controls.focus == nil) {
                        camera.focusPointOfInterest = target
                        if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
                        else if camera.isFocusModeSupported(.autoFocus) { camera.focusMode = .autoFocus }
                    }
                    if camera.isExposurePointOfInterestSupported && (secondary || controls.iso == nil) {
                        camera.exposurePointOfInterest = target
                        if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
                    }
                }
            } catch { failure("A câmara recusou o ajuste.") }
        }
    }

    func stop(keepAudio: Bool = false) {
        dispatchPrecondition(condition: .onQueue(queue))
        if session.isRunning || session.isInterrupted { session.stopRunning() }
        for output in outputs { output.setSampleBufferDelegate(nil, queue: nil) }
        audio.setSampleBufferDelegate(nil, queue: nil)
        session.beginConfiguration()
        for output in session.outputs { session.removeOutput(output) }
        for input in session.inputs { session.removeInput(input) }
        session.commitConfiguration()
        captureMic = nil
        if audioActive && !keepAudio {
            audioChoice = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioActive = false
        }
        selected = nil
        supportedModes = []
        devices = []
        rotations = []
        inputs = []
    }
}
