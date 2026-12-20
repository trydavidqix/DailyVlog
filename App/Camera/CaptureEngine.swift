// Adaptation of HorizonCamera's session and frame queues.
// The sample queue owns the take, both writers and all state transitions.
import AVFoundation
import CoreImage
import UIKit

final class CaptureEngine: NSObject, CameraHardware.Delegate, @unchecked Sendable {
    private let hardware = CameraHardware()
    private let samples = DispatchQueue(label: "appcam.camera.samples", qos: .userInitiated,
                                        autoreleaseFrequency: .workItem)
    // AVFoundation keeps delivering while the sample queue opens the two writers.
    // Backpressure bounds retained buffers. Keep audio and video in arrival order.
    private let delivery = DispatchQueue(label: "appcam.camera.delivery", qos: .userInitiated,
                                         autoreleaseFrequency: .workItem)
    private let videoSlots = DispatchSemaphore(value: 5)
    private let audioSlots = DispatchSemaphore(value: 24)
    private let renderer: ImageRenderer
    private let feed: PreviewFeed
    private let scene = SceneAnalysis()
    private var followers = [VideoSide: SubjectFollower]()
    private var trackedFocus = [VideoSide: Point2]()
    private var focusTime = [VideoSide: Double]()
    private var sceneRotations = [VideoSide: SensorRotation]()
    private var visionFailures = 0
    private var denoise: Float = 0
    private let trial: TrialSession?
    private let update: @MainActor (CameraState) -> Void
    private var state = CameraState()
    private var take: TakeSequence?
    private var recorder: PairRecorder?
    private var receipts: [Segment] = []
    private var summarizing = false
    private var pausedForLifecycle = false
    private var waitingForRotation = false
    private var wantsPreview = false
    private var configuring = false
    private var running = false
    private var terminalError: String?
    private var startedAt = 0.0
    private var lastPairAt = 0.0
    private var lastMicAt = -1.0
    private var blackMonitor = BlackPreviewMonitor()
    private var lastFrameAt = -1.0
    private var previewCadence = PreviewCadence()
    private var lastProResAnalysis = -1.0
    private var monitor = ThroughputMonitor()
    private var matcher = FrameMatcher<SensorFrame>()
    private var previousConfiguration: CameraState?
    private var recovery = ThermalRecovery()
    private var pendingStill = false
    private var lastMeterAt = -1.0
    private var clipUntil = -1.0
    /// Active only while a timelapse recorder exists. Reset for every part.
    private var retimer: TimelapseClock?
    private var lapseOrigin: CMTime?
    /// The recorder ignores images before its first audio packet. Skip them before
    /// the clock so the first kept frame is one the recorder accepts.
    private var lapseFloor: CMTime?
    private var silentCursor: CMTime?
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var pendingPoll = false
    private var pollCount = 0
    private var generation = 0
    private let epoch = ContinuousClock.now

    private var now: Double {
        let delta = epoch.duration(to: .now).components
        return Double(delta.seconds) + Double(delta.attoseconds) / 1e18
    }

    init(renderer: ImageRenderer, feed: PreviewFeed, trial: TrialSession? = nil, update: @escaping @MainActor (CameraState) -> Void) {
        self.trial = trial
        self.renderer = renderer
        self.feed = feed
        self.update = update
        super.init()
        if trial == nil {
            state.requestedVideo = VideoPreference.launchProfile
            state.profile = state.requestedVideo
        }
        installNotifications()
    }

    deinit {
        timer?.cancel()
        for token in observers { NotificationCenter.default.removeObserver(token) }
    }

    private func publish() {
        let snapshot = state
        DispatchQueue.main.async { [update] in update(snapshot) }
    }

    // MARK: Commands from the interface

    func activate() {
        samples.async { [self] in
            wantsPreview = true
            guard !configuring, take == nil, !summarizing, !pendingStill else { return }
            if running && state.phase != .failed { return }
            if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
                state.kind = .photo
                state.profile = .uhd30
            }
            configure(state.profile)
        }
    }

    func suspend(onStopped: (@MainActor () -> Void)? = nil) {
        samples.async { [self] in
            wantsPreview = false
            if pendingStill { pendingStill = false }
            if take != nil { close(reason: "Câmara em pausa") }
            else if summarizing { pauseAfterWrite() }
            else if !configuring { powerDown() }
            if let onStopped {
                hardware.queue.async { DispatchQueue.main.async { onStopped() } }
            }
        }
    }

    func select(profile: CaptureProfile? = nil, stabilize: Bool? = nil,
                route: CameraRoute? = nil, kind: CaptureKind? = nil,
                audio: MicrophoneChoice? = nil, wind: Bool? = nil, voice: Bool? = nil) {
        samples.async { [self] in
            guard state.phase == .ready, !configuring else {
                // A thermal reconfiguration can win the race with Apply.
                if let profile, profile.quality.proRes, state.kind == .video, trial == nil, take == nil {
                    state.requestedVideo = profile
                    VideoPreference.save(profile)
                    state.message = "Câmara em ajuste. Confere o perfil antes de gravar."
                    publish()
                }
                return
            }
            if let route, !state.capabilities.routes.contains(route) { return }
            if kind == .video && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
                state.message = "Ativa o microfone nas Definições para gravar com áudio."
                publish()
                return
            }
            previousConfiguration = state
            let wasMulti = state.route.isMulti
            let willBeMulti = (route ?? state.route).isMulti
            if let profile, !willBeMulti, state.kind == .video, trial == nil {
                recovery = ThermalRecovery()
                state.recoveringVideo = false
                state.requestedVideo = profile
                VideoPreference.save(profile)
            }
            if let stabilize { state.controls.stabilize = stabilize }
            if let audio { state.controls.audioPreference = audio }
            if let wind { state.controls.windReduction = wind }
            if let voice { state.controls.voiceEnhancement = voice }
            if let route, route != state.route {
                let previous = state.route
                if route.primary != previous.primary {
                    state.framing.horizontal = ViewCrop()
                    let old = state.controls
                    state.controls = Controls(stabilize: old.stabilize, audioPreference: old.audioPreference,
                                              voiceEnhancement: old.voiceEnhancement, windReduction: old.windReduction,
                                              mirrorFront: old.mirrorFront)
                }
                if (route.secondary ?? route.primary) != (previous.secondary ?? previous.primary) {
                    state.framing.vertical = ViewCrop()
                }
                if route.frontAndBack || previous.frontAndBack {
                    state.controls.zoom = 1
                    state.framing = FrameAdjustments()
                }
                state.route = route
            }
            var next = profile ?? state.profile
            if let kind {
                state.kind = kind
                next = kind == .photo ? .uhd30 : state.requestedVideo
            }
            // MultiCam has a different hardware budget. Keep the saved single-camera
            // profile intact and never request its ProRes encoder graph here.
            if willBeMulti && state.kind == .video {
                if (!wasMulti || kind == .video) && (trial == nil || profile == nil) { next = .hd30 }
            } else if wasMulti && !willBeMulti && state.kind == .video && (trial == nil || profile == nil) {
                next = state.requestedVideo
            }
            if !willBeMulti || state.kind != .video { next.layout = .hv }
            if state.route.frontAndBack && next.layout != state.profile.layout {
                state.controls.zoom = 1
                state.framing = FrameAdjustments()
            }
            if state.kind == .photo || state.route.isMulti || (route != nil && state.route.primary == .front) {
                next.log = false
            }
            // HDR is offered with one camera only. The front camera may support it.
            if state.kind == .photo || state.route.isMulti { next.hdr = false }
            state.message = nil
            configure(next)
        }
    }

    func photograph() {
        samples.async { [self] in
            guard state.kind == .photo, state.canStart, !configuring, !pendingStill else { return }
            pendingStill = true
            state.phase = .snapshot
            state.message = nil
            startedAt = now
            publish()
        }
    }

    func assist(follow: Bool? = nil, horizon: Bool? = nil, level: Bool? = nil,
                histogram: Bool? = nil, mirror: Bool? = nil) {
        samples.async { [self] in
            guard state.phase.takesInput else { return }
            // A mirror change mid-take would flip one file halfway through.
            if let mirror, state.phase == .ready { state.controls.mirrorFront = mirror }
            if let follow {
                state.followEnabled = follow
                clearTargets(smooth: true)
                visionFailures = 0
            }
            if let horizon { state.correctHorizon = horizon && scene.supportsMotion }
            if let level { state.guideEnabled = level && scene.supportsMotion }
            if let histogram { state.showHistogram = histogram }
            updateMotion()
            publish()
        }
    }

    private var adaptsToMotion: Bool {
        state.capabilities.adaptiveStabilization && state.controls.stabilize &&
        state.kind == .video && !state.route.isMulti && state.motionAvailable
    }

    private func updateMotion() {
        let adaptive = adaptsToMotion && state.phase == .ready && state.conditions.load < .serious
        scene.setMotion(state.guideEnabled || state.correctHorizon || adaptive)
    }

    private func clearTargets(smooth: Bool = false) {
        if smooth {
            for side in VideoSide.allCases { followers[side]?.release() }
        } else {
            followers.removeAll()
            sceneRotations.removeAll()
        }
        state.subjects.removeAll()
        state.activeTargets.removeAll()
        state.tracking.removeAll()
        trackedFocus.removeAll()
        focusTime.removeAll()
    }

    func follow(at tap: Point2, side: VideoSide) {
        samples.async { [self] in
            guard state.phase.takesInput, state.followEnabled,
                  let plan = feed.snapshot()?.geometry(side)[side],
                  let source = plan.normalizedSource(tap) else { return }
            let key: VideoSide = state.route.isMulti ? side : .horizontal
            guard let box = SubjectBox.select(at: source, from: state.subjects[key] ?? []) else {
                // A tap outside a box releases the target without changing sensor zoom.
                followers[key]?.release()
                state.activeTargets[key] = nil
                state.tracking[key] = nil
                trackedFocus[key] = nil
                publish()
                return
            }
            followers[key, default: SubjectFollower()].select(box, time: now)
            state.activeTargets[key] = box
            state.tracking[key] = .selected
            publish()
        }
    }

    func reframe(_ side: VideoSide, zoom: Double) {
        samples.async { [self] in
            guard state.phase.takesInput, zoom.isFinite, let minimum = state.minimumCrop[side] else { return }
            let target = CropGeometry.clamp(zoom, trial == nil ? 1 : minimum, 4)
            state.framing[side].zoom = abs(target - 1) < 0.012 ? 1 : target
            publish()
        }
    }

    func adjust(zoom: Double? = nil, exposure: Float? = nil, focus: Float? = nil,
                autofocus: Bool = false, point: Point2? = nil, secondary: Bool = false,
                iso: Float? = nil, shutter: Double? = nil, kelvin: Float? = nil, tint: Float? = nil,
                torch: Bool? = nil, autoExposure: Bool = false, autoWhite: Bool = false) {
        samples.async { [self] in
            guard state.phase.takesInput else { return }
            let caps = state.capabilities
            if let zoom, zoom.isFinite {
                state.controls.zoom = min(max(zoom, caps.zoom.lowerBound), caps.zoom.upperBound)
            }
            if let exposure, exposure.isFinite {
                state.controls.exposure = min(max(exposure, caps.ev.lowerBound), caps.ev.upperBound)
            }
            if !secondary && (autofocus || point != nil) { state.controls.focus = nil }
            if let focus, focus.isFinite, caps.manualFocus { state.controls.focus = min(max(focus, 0), 1) }
            if autoExposure {
                state.controls.iso = nil
                state.controls.shutter = nil
            } else if (iso != nil || shutter != nil), let i = caps.iso, let t = caps.shutter {
                let value = iso ?? state.controls.iso ?? state.conditions.iso
                let seconds = shutter ?? state.controls.shutter ?? state.conditions.shutter
                guard value.isFinite && seconds.isFinite else { return }
                state.controls.iso = min(max(i.lowerBound, value), i.upperBound)
                state.controls.shutter = min(max(t.lowerBound, seconds), t.upperBound)
            }
            if autoWhite {
                state.controls.kelvin = nil
                state.controls.tint = nil
            }
            if let kelvin, kelvin.isFinite, caps.manualWhiteBalance { state.controls.kelvin = min(9_000, max(2_500, kelvin)) }
            if let tint, tint.isFinite, caps.manualWhiteBalance { state.controls.tint = min(150, max(-150, tint)) }
            if let torch { state.controls.torch = torch && caps.torch }
            hardware.adjust(state.controls, focusPoint: point, secondary: secondary) { [weak self] message in
                self?.samples.async { [weak self] in
                    self?.state.message = message
                    self?.publish()
                }
            }
            publish()
        }
    }

    /// Only between takes: a speed change mid-take would mix two time scales.
    func timelapse(_ speed: Int?) {
        samples.async { [self] in
            guard state.phase == .ready, take == nil else { return }
            state.timelapse = speed.flatMap { TimelapseClock.speeds.contains($0) ? $0 : nil }
            publish()
        }
    }

    /// Exact packet duration in samples, on the packet's own epoch.
    private static func length(_ packet: CMSampleBuffer) -> CMTime {
        let rate = CMSampleBufferGetFormatDescription(packet)
            .flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate } ?? 48_000
        let scale = CMTimeScale(rate.isFinite && rate >= 8_000 ? rate : 48_000)
        return CMTime(value: Int64(CMSampleBufferGetNumSamples(packet)), timescale: scale, flags: .valid,
                      epoch: CMSampleBufferGetPresentationTimeStamp(packet).epoch)
    }

    /// Same pixels and crops on the timelapse clock. The second camera keeps its
    /// small real offset from the first, bounded inside one output frame.
    private static func retimed(_ pair: SensorPair, at output: CMTime, step: Double) -> SensorPair {
        func moved(_ frame: SensorFrame, to time: CMTime) -> SensorFrame {
            SensorFrame(pixel: frame.pixel, pts: time, rotation: frame.rotation, plan: frame.plan, denoise: frame.denoise)
        }
        let second = pair.second.map { other -> SensorFrame in
            let delta = CMTimeSubtract(other.pts, pair.first.pts).seconds
            let bounded = delta.isFinite ? min(max(delta, 0), 0.4 * step) : 0
            let shift = CMTime(value: Int64((bounded * Double(output.timescale)).rounded()), timescale: output.timescale,
                               flags: .valid, epoch: output.epoch)
            return moved(other, to: CMTimeAdd(output, shift))
        }
        return SensorPair(first: moved(pair.first, to: output), second: second,
                          adjustments: pair.adjustments, noiseStrength: pair.noiseStrength)
    }

    func record(consent: UpscaleConsent? = nil, expected: TrialStep? = nil) {
        samples.async { [self] in
            if let expected, let trial,
               state.profile != expected.profile || state.route != expected.route || !state.canStart || configuring {
                let refused = TrialResult(profile: expected.profile.label, status: "unavailable")
                DispatchQueue.main.async { trial.completed(refused) }
                return
            }
            guard state.kind == .video, state.canStart, take == nil, !configuring else { return }
            terminalError = nil
            pausedForLifecycle = false
            receipts.removeAll()
            take = TakeSequence(orientation: state.conditions.rotation)
            if trial == nil {
                take?.upscaleConsent = consent ?? UpscaleConsent(profile: state.profile, enlarged: [])
            }
            state.take = take?.key.take
            state.finishedTake = nil
            state.message = nil
            state.elapsed = 0
            state.losses = 0
            state.horizontalFPS = 0
            state.verticalFPS = 0
            state.lossDetail = nil
            state.actualFPS = 0
            state.part = 1
            refreshOrientationAndArm()
            // Developer smoke test: a visible recording still requires the record button.
            if trial == nil, ProcessInfo.processInfo.arguments.contains("-AppCamTenSecondLimit"),
               let id = state.take {
                samples.asyncAfter(deadline: .now() + .seconds(10)) { [weak self] in
                    guard let self, self.state.take == id, self.state.phase.canStop else { return }
                    self.close()
                }
            }
        }
    }

    func togglePause() {
        samples.async { [self] in
            guard let recorder, let key = take?.key, !recorder.draining, retimer == nil else { return }
            if state.phase == .recording {
                state.phase = .pausing
                matcher = FrameMatcher()
                publish()
                recorder.pause { [weak self] in
                    guard let self, self.take?.key == key, self.state.phase == .pausing else { return }
                    self.state.elapsed = (self.take?.previousSeconds ?? 0) + (self.recorder?.segment.duration ?? 0)
                    self.state.phase = .paused
                    self.publish()
                }
            } else if state.phase == .paused {
                guard state.audioReady && state.videoReady, state.conditions.load < .serious else {
                    state.message = "Aguarda pela câmara e pelo microfone antes de retomar."
                    publish()
                    return
                }
                matcher = FrameMatcher()
                monitor = ThroughputMonitor()
                startedAt = now
                lastPairAt = startedAt
                recorder.resume()
                state.phase = .resuming
                publish()
            }
        }
    }

    func stopRecording() {
        samples.async { [self] in
            guard take != nil, state.phase.canStop else { return }
            close()
        }
    }

    func restartBlackPreview() {
        samples.async { [self] in
            guard wantsPreview, running, !configuring, state.phase == .ready,
                  state.blackPreview, take == nil, !summarizing, !pendingStill, trial == nil else { return }
            configure(state.profile)
        }
    }

    func dismissMessage() {
        samples.async { [self] in
            if state.phase != .failed { state.message = nil; publish() }
        }
    }

    // MARK: Session lifecycle

    private func configure(_ requested: CaptureProfile) {
        guard wantsPreview, !configuring else { return }
        configuring = true
        matcher = FrameMatcher()
        previewCadence = PreviewCadence()
        state.audioLevel = 0
        state.audioClipped = false
        clipUntil = -1
        generation += 1
        state.phase = take == nil ? .configuring : .adapting
        state.sourceSize = nil
        state.scaledSide = nil
        state.enlargedOutputs = []
        state.cropDetail = [:]
        state.minimumCrop = [:]
        state.motionAvailable = scene.supportsMotion
        state.movement = nil
        scene.setMotion(false)
        clearTargets()
        state.histogram = []
        state.scene = .balanced
        denoise = 0
        blackMonitor = BlackPreviewMonitor()
        state.blackPreview = false
        state.videoReady = false
        state.audioReady = false
        lastFrameAt = -1
        lastMicAt = -1
        feed.publish(nil)
        publish()
        let controlsForStart = state.controls
        let route = state.route
        let kind = state.kind
        let adapting = take != nil
        hardware.queue.async { [self] in
            do {
                guard renderer.planes != nil || kind == .photo else {
                    throw RecordingError.camera("O iPhone não conseguiu preparar o processamento Metal.")
                }
                let setup = try hardware.start(requested: requested, route: route, kind: kind,
                                               controls: controlsForStart, delegate: self, samples: delivery)
                if adapting && !setup.0.fits(under: requested) {
                    throw RecordingError.capacity("A câmara não admite uma redução segura.")
                }
                samples.async { [self] in
                    configuring = false
                    running = true
                    previousConfiguration = nil
                    state.profile = setup.0
                    if state.kind == .video {
                        if !state.profileBlocked {
                            recovery.restored()
                        } else if setup.1.thermalReduction {
                            recovery.reduced()
                        }
                        state.recoveringVideo = recovery.pending && setup.1.profiles.contains(state.requestedVideo)
                    }
                    if let seconds = state.controls.shutter, let range = setup.1.shutter {
                        state.controls.shutter = min(range.upperBound, max(range.lowerBound, seconds))
                    } else { state.controls.shutter = nil; state.controls.iso = nil }
                    if !setup.1.manualWhiteBalance {
                        state.controls.kelvin = nil
                        state.controls.tint = nil
                    }
                    if !setup.1.torch { state.controls.torch = false }
                    state.capabilities = setup.1
                    state.conditions = setup.2
                    state.controls.zoom = min(max(state.controls.zoom, setup.1.zoom.lowerBound), setup.1.zoom.upperBound)
                    if !setup.1.manualFocus { state.controls.focus = nil }
                    if setup.0 != requested { state.message = "Perfil ajustado para \(setup.0.label)." }
                    guard wantsPreview else {
                        if take != nil { summarize() } else { powerDown() }
                        return
                    }
                    enablePolling()
                    if let take {
                        if take.stopRequested { summarize() }
                        else {
                            state.part = take.key.number
                            arm()
                        }
                    } else {
                        state.phase = .ready
                        updateMotion()
                        startedAt = now
                        publish()
                    }
                }
            } catch {
                hardware.stop()
                samples.async { [self] in
                    running = false
                    configuring = false
                    if take != nil {
                        terminalError = error.localizedDescription
                        summarize()
                    } else if wantsPreview, let previous = previousConfiguration {
                        previousConfiguration = nil
                        let intent = state.requestedVideo
                        state = previous
                        state.requestedVideo = intent
                        state.message = error.localizedDescription + " Reposto o modo anterior."
                        configure(previous.profile)
                    } else if wantsPreview { fail(error.localizedDescription) }
                    else { powerDown() }
                }
            }
        }
    }

    private func powerDown() {
        scene.setMotion(false)
        clearTargets()
        generation += 1
        running = false
        timer?.cancel()
        timer = nil
        blackMonitor = BlackPreviewMonitor()
        state.blackPreview = false
        state.videoReady = false
        state.audioReady = false
        matcher = FrameMatcher()
        pendingStill = false
        state.phase = .offline
        feed.publish(nil)
        hardware.queue.async { [hardware] in hardware.stop() }
        publish()
    }

    private func fail(_ message: String) {
        powerDown()
        state.phase = .failed
        state.message = message
        publish()
    }

    private func refreshOrientationAndArm() {
        guard let key = take?.key else { return }
        let current = generation
        startedAt = now
        waitingForRotation = true
        state.phase = .arming
        updateMotion()
        publish()
        hardware.queue.async { [self] in
            let snapshot = hardware.conditions(refreshDisk: true)
            samples.async { [self] in
                guard current == generation, take?.key == key, take?.stopRequested == false,
                      state.phase == .arming else { return }
                state.conditions = snapshot
                take?.orientation = snapshot.rotation
                take?.secondaryOrientation = snapshot.secondaryRotation
                matcher = FrameMatcher()
                arm()
                assess()
            }
        }
    }

    private func arm() {
        waitingForRotation = false
        startedAt = now
        lastPairAt = startedAt
        monitor = ThroughputMonitor()
        state.phase = .arming
        publish()
        if let trial, let key = take?.key {
            let maximum = trial.seconds == 10 ? 14 : trial.seconds + 8
            samples.asyncAfter(deadline: .now() + .seconds(maximum)) { [weak self] in
                guard let self, self.take?.key == key, self.state.phase.canStop else { return }
                self.close()
            }
        }
    }

    // MARK: Delivery

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let slots = output is AVCaptureAudioDataOutput ? audioSlots : videoSlots
        slots.wait()
        samples.async { [self] in
            defer { slots.signal() }
            consume(output, sampleBuffer, connection)
        }
    }

    private func consume(_ output: AVCaptureOutput, _ sampleBuffer: CMSampleBuffer,
                         _ connection: AVCaptureConnection) {
        guard running, !configuring, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        do {
            if output === hardware.audio {
                lastMicAt = now
                if lastMicAt - lastMeterAt >= 0.05 {
                    lastMeterAt = lastMicAt
                    let db = AudioMeter.decibels(sampleBuffer) ?? connection.audioChannels.first?.averagePowerLevel ?? -80
                    state.audioLevel = db.isFinite ? max(0, min(1, (db + 60) / 60)) : 0
                    // Hold a clip warning long enough to be seen on a fast meter.
                    if db.isFinite && db >= -1 { clipUntil = lastMicAt + 1.5 }
                    state.audioClipped = lastMicAt < clipUntil
                }
                if state.phase == .arming, !waitingForRotation, recorder == nil, let take {
                    let directory = try trial?.prepare() ?? SegmentFiles.prepare(profile: state.profile)
                    let labels: [VideoSide: String]? = state.route.isMulti
                        ? [.horizontal: state.route.cameraName(.horizontal), .vertical: state.route.cameraName(.vertical)] : nil
                    if trial == nil {
                        var receipt = Segment(id: take.key, created: Date(), profile: state.profile)
                        receipt.cameraMode = state.route.label
                        receipt.cameraLabels = labels
                        receipt.reason = "Tomada interrompida. A verificar os fragmentos disponíveis."
                        try SegmentFiles.persist(receipt)
                    }
                    let lapse = trial == nil ? state.timelapse.map { TimelapseClock(speed: $0, fps: state.profile.fps) } : nil
                    // A timelapse opens on silence too: the take carries no live sound.
                    let opening = try lapse == nil ? sampleBuffer :
                        AudioPipeline.silent(like: sampleBuffer, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                    let current = try PairRecorder(key: take.key, directory: directory, profile: state.profile,
                        firstAudio: opening, renderer: renderer, queue: samples, live: true,
                        cameraMode: state.route.label, cameraLabels: labels, timelapse: lapse?.speed,
                        enhanceVoice: state.controls.voiceEnhancement, onFailure: { [weak self] error in self?.handle(error) })
                    if take.key.number == 1 { current.startConsent = take.upscaleConsent }
                    current.onCommit = { [weak self] in
                        guard let self else { return }
                        self.lastPairAt = self.now
                        self.confirmStartIfReady()
                    }
                    retimer = lapse
                    lapseOrigin = nil
                    lapseFloor = lapse == nil ? nil : CMSampleBufferGetPresentationTimeStamp(opening)
                    silentCursor = lapse == nil ? nil : CMTimeAdd(CMSampleBufferGetPresentationTimeStamp(opening),
                        Self.length(opening))
                    recorder = current
                } else if let lapse = retimer, let recorder {
                    // Contiguous silence: each start is the previous end, so no gap is counted.
                    let start = silentCursor ?? CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    if lapse.acceptsAudio(at: start.seconds) {
                        try recorder.receiveAudio(AudioPipeline.silent(like: sampleBuffer, at: start))
                        silentCursor = CMTimeAdd(start, Self.length(sampleBuffer))
                    }
                } else {
                    try recorder?.receiveAudio(sampleBuffer)
                }
                confirmStartIfReady()
                return
            }
            let secondary = output === hardware.otherVideo
            guard output === hardware.video || secondary, let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let time = now
            // Gate a matched pair once, using the primary sample's clock.
            let showSingle = !state.route.isMulti && previewCadence.accepts(
                pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds,
                sourceRate: state.profile.fps, limit: state.previewRate)
            let writing = recorder != nil && [.arming, .recording, .resuming].contains(state.phase)
            guard showSingle || writing || pendingStill || state.route.isMulti else { return }
            let width = CVPixelBufferGetWidth(pixel)
            let height = CVPixelBufferGetHeight(pixel)
            let side: VideoSide = secondary ? .vertical : .horizontal
            let minimumWidth = state.route.isMulti ? state.profile[side].resolution.width : state.profile.width
            let minimumHeight = state.route.isMulti ? state.profile[side].resolution.height : state.profile.height
            if width < minimumWidth || height < minimumHeight {
                if writing { throw RecordingError.capacity("O sensor entregou uma resolução inferior à solicitada.") }
                if state.phase == .ready && time - startedAt > 1 {
                    if let lower = state.profile.nextLower(in: state.capabilities.profiles) {
                        state.message = "O sensor entregou uma imagem menor. A tentar \(lower.label)."
                        configure(lower)
                    } else { fail("A resolução da câmara é inferior ao perfil mínimo.") }
                }
                return
            }
            if (state.profile.log && !PlaneRenderer.hasLog(pixel)) ||
                (state.profile.hdr && !PlaneRenderer.hasHLG(pixel)) {
                let signal = state.profile.log ? "Apple Log" : "HDR"
                switch state.phase.signalLoss(hasTake: take != nil, hasRecorder: recorder != nil,
                                              draining: recorder?.draining == true) {
                case .ignore: return
                case .stopTake: throw RecordingError.camera("O iPhone interrompeu o sinal \(signal).")
                case .restoreSDR: break
                }
                var sdr = state.profile
                sdr.log = false
                sdr.hdr = false
                state.message = "O sinal \(signal) não foi confirmado. Reposto SDR."
                configure(sdr)
                return
            }
            let firstRotation = take?.orientation ?? state.conditions.rotation
            let otherRotation = take?.secondaryOrientation ?? state.conditions.secondaryRotation ?? firstRotation
            let sensor = SensorFrame(pixel: pixel, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                                     rotation: secondary ? otherRotation : firstRotation)
            var pair: SensorPair
            if state.route.isMulti {
                let losses = matcher.discarded
                let aligned = matcher.push(sensor, time: sensor.pts.seconds, secondary: secondary, fps: state.profile.fps)
                if writing && matcher.discarded > losses {
                    for _ in losses..<matcher.discarded { recorder?.cameraDrop(discontinuity: true) }
                }
                guard let aligned else { return }
                pair = SensorPair(first: aligned.0, second: aligned.1)
            } else {
                pair = SensorPair(first: sensor, second: nil)
            }
            let show = showSingle || (state.route.isMulti && previewCadence.accepts(
                pts: pair.first.pts.seconds, sourceRate: state.profile.fps, limit: state.previewRate))
            compose(&pair, time: time, analyze: show)
            lastFrameAt = time
            if writing {
                if var lapse = retimer {
                    let real = pair.first.pts
                    let earliest = pair.second.map { min(real, $0.pts) } ?? real
                    if let floor = lapseFloor, CMTimeCompare(earliest, floor) < 0 {
                        // Not yet covered by audio. The recorder would drop it silently.
                    } else if let index = lapse.admit(real: real.seconds) {
                        let origin = lapseOrigin ?? real
                        lapseOrigin = origin
                        // Same epoch as the capture clock. Core Media may round below 1 ns.
                        let output = CMTimeAdd(origin, CMTime(value: Int64(index), timescale: CMTimeScale(lapse.fps),
                                                              flags: .valid, epoch: origin.epoch))
                        try recorder?.receiveSensors(Self.retimed(pair, at: output, step: lapse.frameStep))
                    }
                    retimer = lapse
                } else {
                    try recorder?.receiveSensors(pair)
                }
            }
            if show || pendingStill {
                let frame = try renderer.preview(pair, profile: state.profile)
                state.sourceSize = [pair.first, pair.second].compactMap { $0 }.map {
                    "\(Int($0.size.width)) × \(Int($0.size.height))"
                }.joined(separator: " + ")
                state.scaledSide = frame.enlarged
                for view in VideoSide.allCases {
                    let plan = frame.geometry(view)[view]
                    state.minimumCrop[view] = trial == nil ? 1 : ViewCrop.minimum(source: plan.source, output: plan.output)
                    state.framing[view].zoom = plan.zoom
                    if plan.upscales {
                        let detail = plan.sourceDetail
                        state.cropDetail[view] = "\(Int(detail.width.rounded()))×\(Int(detail.height.rounded()))"
                        state.enlargedOutputs.insert(view)
                    }
                    else { state.enlargedOutputs.remove(view) }
                }
                feed.publish(frame)
                if pendingStill { saveStill(frame.forPhoto(reduceNoise: pair.noiseStrength > 0)) }
            }
        } catch { handle(error) }
    }

    /// Called only on the samples queue after a complete time-matched pair.
    private func compose(_ pair: inout SensorPair, time: Double, analyze: Bool) {
        let pressure = state.conditions.load >= .serious
        let single = pair.second == nil
        let keys: [VideoSide] = single ? [.horizontal] : [.horizontal, .vertical]
        for key in keys {
            let rotation = pair[key].rotation
            if sceneRotations[key] != rotation {
                sceneRotations[key] = rotation
                followers[key] = nil
                state.subjects[key] = nil
                state.activeTargets[key] = nil
                state.tracking[key] = nil
            }
        }
        let clean = state.proResBudget == nil && single && state.profile.fps <= 30 && !state.profile.tenBit &&
            state.profile.quality != .eco && state.conditions.load == .normal
        let strength: Float = clean && state.scene == .low ? 0.34 : 0
        denoise = clean ? denoise + 0.12 * (strength - denoise) : 0
        pair.noiseStrength = denoise < 0.01 ? 0 : denoise
        let roll = scene.roll(time: time, enabled: state.correctHorizon && !pressure)
        state.levelAngle = roll.guide
        if state.phase == .ready { state.movement = scene.intensity }
        if trial == nil { state.framing.fillOutputs() }
        pair.adjustments = state.framing
        for key in keys {
            let position = followers[key]?.advance(time: time) ?? Point2(0.5, 0.5)
            state.tracking[key] = followers[key]?.status
            state.activeTargets[key] = followers[key]?.target
            let lens = key == .horizontal ? state.route.primary : state.route.secondary
            let angle = lens == .front ? -roll.correction : roll.correction
            // The flip follows the crop and roll, so leveling stays correct.
            let mirror = lens == .front && state.controls.mirrorFront
            pair.adjustments[key].center = position
            pair.adjustments[key].roll = angle
            pair.adjustments[key].mirror = mirror
            if single {
                pair.adjustments.vertical.center = position
                pair.adjustments.vertical.roll = angle
                pair.adjustments.vertical.mirror = mirror
            }
        }

        guard analyze, !pressure, trial?.allowsAnalysis != false else { return }
        let token = generation
        let detect = state.followEnabled
        if let budget = state.proResBudget, !detect {
            guard time - lastProResAnalysis >= budget.lightInterval else { return }
            lastProResAnalysis = time
        }
        let reduce = state.proResBudget != nil || state.profile.fps >= 50 || state.route.isMulti || state.profile.quality == .eco ||
                     state.conditions.load >= .elevated
        scene.analyze(pair, time: time, detect: detect, lowCost: reduce,
                      renderer: renderer, returnOn: samples) { [weak self] key, rotation, result in
            guard let self, self.running, self.generation == token, self.sceneRotations[key] == rotation else { return }
            self.receiveAnalysis(result, for: key, rotation: rotation, timestamp: time)
        }
    }

    private func receiveAnalysis(_ result: SceneAnalysis.Result, for key: VideoSide,
                                 rotation: SensorRotation, timestamp: Double) {
        if let light = result.light {
            if state.phase == .ready && trial == nil {
                state.blackPreview = blackMonitor.update(light, at: timestamp)
            } else {
                blackMonitor = BlackPreviewMonitor()
                state.blackPreview = false
            }
            state.histogram = state.showHistogram ? light.display : []
            state.scene = state.scene.update(luma: light.average, iso: Double(state.conditions.iso),
                                             exposure: state.conditions.shutter)
        }
        guard state.followEnabled, let boxes = result.subjects, now - timestamp < 0.9 else { return }
        visionFailures = result.visionFailed ? visionFailures + 1 : 0
        if visionFailures >= 3 {
            state.followEnabled = false
            state.message = "Seguimento indisponível neste momento."
            clearTargets(smooth: true)
            return
        }
        state.subjects[key] = boxes
        followers[key]?.update(boxes, time: now)
        guard let follower = followers[key], follower.status == .selected, let focus = follower.target?.focus,
              now - (focusTime[key] ?? -1) > 0.65,
              trackedFocus[key].map({ ($0 - focus).length > 0.075 }) ?? true else { return }
        let secondary = key == .vertical && state.route.isMulti
        if !secondary && state.controls.focus != nil { return }
        trackedFocus[key] = focus
        focusTime[key] = now
        let point = rotation.devicePoint(Point2(focus.x, 1 - focus.y))
        hardware.track(point, secondary: secondary)
    }

    private func saveStill(_ frame: PreviewFrame) {
        pendingStill = false
        let date = Date()
        let current = generation
        Task { [self] in
            let message = await StillStore.shared.capture(frame, using: renderer, date: date)
            samples.async { [self] in
                guard current == generation, state.phase == .snapshot else { return }
                state.message = message
                state.phase = .ready
                publish()
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let reason = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason,
                                     attachmentModeOut: nil) as? String
        samples.async { [self] in
            guard running, !configuring, output === hardware.video || output === hardware.otherVideo else { return }
            recorder?.cameraDrop(discontinuity: reason == (kCMSampleBufferDroppedFrameReason_Discontinuity as String))
        }
    }
}

private extension CaptureEngine {
    func confirmStartIfReady() {
        if state.phase == .resuming, let recorder, !recorder.isResuming {
            lastPairAt = now
            state.phase = .recording
            publish()
        } else if state.phase == .arming, let recorder, recorder.hasVideo, recorder.hasAudio {
            state.phase = .recording
            publish()
        }
    }

    func handle(_ error: Error) {
        let message = error.localizedDescription
        guard let take else {
            if state.phase == .ready || state.phase == .snapshot { fail(message) }
            return
        }
        let reducible = (error as? RecordingError)?.allowsLowerProfile == true
        let lower = state.profile.nextLower(in: state.capabilities.profiles)
        if reducible, !take.stopRequested, let lower {
            close(reason: "Limite do codificador", problem: message, reduceTo: lower)
        } else { close(problem: message) }
    }

    /// One stop barrier for manual stops, pressure, background and writer errors.
    /// No new writer is created until both previous writers have reported back.
    func close(reason: String? = nil, problem: String? = nil, reduceTo: CaptureProfile? = nil) {
        guard take != nil, !summarizing else { return }
        if let reduceTo, trial == nil {
            take?.requestLower(reduceTo, current: state.profile, hasVideo: recorder?.hasVideo == true)
            if take?.stopRequested == true, terminalError == nil, state.profile.quality.proRes {
                terminalError = "O ProRes não arrancou. Tenta novamente ou escolhe outro perfil em Saídas."
            }
        } else {
            take?.stop()
            if let problem { terminalError = problem }
            if reduceTo != nil && trial != nil { terminalError = reason ?? "Redução de perfil" }
        }
        if configuring || recorder?.draining == true {
            if take?.stopRequested == true { state.phase = .closing; publish() }
            return
        }
        state.phase = take?.pending == nil ? .closing : .adapting
        if let lower = take?.pending {
            state.message = "\(reason ?? "Carga elevada"). A continuar em \(lower.label) num novo par."
        } else if let problem { state.message = problem }
        else if let reason { state.message = reason }
        publish()
        guard let recorder else { afterClose(nil); return }
        recorder.finish(reason: reason, problem: problem) { [self] segment in
            self.recorder = nil
            self.retimer = nil
            self.lapseOrigin = nil
            self.lapseFloor = nil
            self.silentCursor = nil
            afterClose(segment)
        }
    }

    func afterClose(_ closed: Segment?) {
        if trial != nil {
            if let closed { receipts.append(closed) }
            summarize()
            return
        }
        if let closed, SegmentFiles.hasMedia(closed.id) {
            do {
                try SegmentFiles.persist(closed)
                receipts.append(closed)
            } catch {
                terminalError = "Falhou o índice. Os ficheiros ficaram na biblioteca para recuperação."
                take?.stop()
            }
        }
        if wantsPreview, let lower = take?.advance(after: closed) {
            configure(lower)
        } else { summarize() }
    }

    func pauseAfterWrite() {
        pausedForLifecycle = true
        running = false
        feed.publish(nil)
        hardware.queue.async { [hardware] in hardware.stop() }
    }

    func summarize() {
        guard !summarizing else { return }
        summarizing = true
        let finished = take?.key.take
        take = nil
        state.take = nil
        state.phase = .checking
        publish()
        let closed = receipts
        receipts.removeAll()
        if !wantsPreview { pauseAfterWrite() }

        if let trial {
            let profile = state.profile
            let conditions = state.conditions
            let issue = terminalError != nil
            Task { [self] in
                let result = await trial.inspect(closed.first, profile: profile, conditions: conditions, issue: issue)
                samples.async { [self] in
                    summarizing = false
                    terminalError = nil
                    state.elapsed = 0
                    if !wantsPreview { powerDown() }
                    else if !running { fail("Sessão de diagnóstico interrompida.") }
                    else { state.phase = .ready; startedAt = now; publish() }
                    DispatchQueue.main.async { trial.completed(result) }
                }
            }
            return
        }

        Task { [self] in
            var complete = 0
            var exported = 0
            var losses = 0
            var discontinuities = false
            var problem: String?
            for segment in closed {
                let checked = await SegmentStore.shared.inspect(segment)
                do {
                    try SegmentFiles.persist(checked)
                    if await SegmentStore.shared.autoExport(checked) { exported += 1 }
                }
                catch { problem = "Falha ao atualizar o índice dos vídeos." }
                if checked.isComplete { complete += 1 }
                else if problem == nil { problem = checked.issues.first ?? "Resultado parcial." }
                losses += checked.lossCount
                discontinuities = discontinuities || checked.discontinuity
            }
            let message: String
            if closed.isEmpty { message = "A tomada terminou sem um par de vídeos." }
            else if complete < closed.count {
                message = "Resultado parcial. \(complete) de \(closed.count) pares completos. \(problem ?? "Confere a biblioteca.")"
            } else {
                let title: String
                if exported == complete {
                    title = complete == 1 ? "Dois vídeos guardados em Fotos e na app." : "\(complete) pares em Fotos e na app."
                } else {
                    title = "Originais na app. \(exported) de \(complete) pares em Fotos. Confere a permissão e o espaço livre."
                }
                let warning = losses > 0 || discontinuities ? " Há perdas ou interrupções. Confere a biblioteca." : ""
                message = title + warning + (problem.map { " " + $0 } ?? "")
            }
            let reviewable = closed.isEmpty ? nil : finished
            samples.async { [self] in
                summarizing = false
                state.finishedTake = reviewable
                state.message = terminalError.map { "\($0) \(message)" } ?? message
                terminalError = nil
                state.elapsed = 0
                state.part = 1
                state.actualFPS = 0
                if !wantsPreview { powerDown() }
                else if pausedForLifecycle {
                    pausedForLifecycle = false
                    configure(state.profile)
                } else if !running {
                    fail(state.message ?? "A sessão foi interrompida.")
                } else {
                    state.phase = .ready
                    startedAt = now
                    publish()
                }
            }
        }
    }

    func enablePolling() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: samples)
        timer.schedule(deadline: .now(), repeating: .milliseconds(180), leeway: .milliseconds(30))
        timer.setEventHandler { [weak self] in self?.poll() }
        self.timer = timer
        timer.resume()
    }

    func poll(refreshDisk: Bool = false) {
        guard running, !pendingPoll, !configuring else { return }
        let disk = refreshDisk || pollCount % 10 == 0
        pollCount += 1
        pendingPoll = true
        let current = generation
        var activity: MotionIntensity?
        if state.phase == .ready && adaptsToMotion {
            updateMotion()
            activity = state.conditions.load == .normal && state.scene != .low ? state.movement : .calm
        }
        hardware.queue.async { [self, activity] in
            if let activity { hardware.updatePreviewStabilization(activity) }
            let snapshot = hardware.conditions(refreshDisk: disk)
            samples.async { [self] in
                pendingPoll = false
                guard current == generation, running, !configuring else { return }
                state.conditions = snapshot
                assess()
            }
        }
    }

    func assess() {
        let time = now
        state.videoReady = lastFrameAt > 0 && time - lastFrameAt < 1
        state.audioReady = lastMicAt > 0 && time - lastMicAt < 1
        if pendingStill && time - startedAt > 3 {
            pendingStill = false
            state.phase = .ready
            state.message = "A captura não recebeu duas imagens sincronizadas."
        }
        if [.paused, .pausing, .resuming].contains(state.phase) {
            if state.conditions.load >= .serious ||
               StorageBudget(profile: state.profile).mustStop(available: state.conditions.availableBytes) {
                close(reason: "Tomada guardada em pausa por pressão ou espaço reduzido.")
            } else if state.phase == .resuming && time - startedAt > 3 {
                close(reason: "Sem sinal para retomar. Guardada a primeira parte.")
            } else { publish() }
            return
        }
        guard state.phase == .arming || state.phase == .recording else {
            if state.phase == .ready {
                switch QualityPolicy.preview(current: state.profile, supported: state.capabilities.profiles,
                                             load: state.conditions.load) {
                case .keep: break
                case .reduce(let safe):
                    if state.kind == .video && state.requestedVideo.quality.proRes { recovery.reduced() }
                    state.message = "Pressão elevada. Pré-visualização ajustada para \(safe.label)."
                    configure(safe)
                    return
                case .stop:
                    fail("Pressão excessiva. Deixa o iPhone arrefecer.")
                    return
                }
            }
            let eligible = state.phase == .ready && state.profileBlocked && wantsPreview &&
                take == nil && !summarizing && !pendingStill && !configuring && trial == nil &&
                state.videoReady && state.audioReady && state.capabilities.profiles.contains(state.requestedVideo)
            if recovery.shouldRestore(at: time, load: state.conditions.load, eligible: eligible) {
                previousConfiguration = state
                state.message = nil
                configure(state.requestedVideo)
                return
            }
            if state.phase == .ready && time - startedAt > 6 && (!state.videoReady || (state.kind == .video && !state.audioReady)) {
                fail(state.videoReady ? "Sem som do microfone. Confere a entrada e tenta novamente." :
                     "A câmara deixou de entregar imagem. Tenta novamente.")
                return
            }
            publish()
            return
        }
        let conditions = state.conditions
        recorder?.observePressure(system: conditions.system, camera: conditions.camera)
        var overloaded = false
        if let segment = recorder?.segment {
            state.elapsed = (take?.previousSeconds ?? 0) + segment.duration
            state.losses = (take?.previousLosses ?? 0) + segment.lossCount
            state.actualFPS = segment.effectiveFPS
            state.horizontalFPS = segment.effectiveHorizontalFPS
            state.verticalFPS = segment.effectiveVerticalFPS
            state.lossDetail = "Sensor \(segment.sensorLosses) · GPU \(segment.droppedByGPU ?? 0) · Encoder \(segment.droppedByEncoder ?? 0)"
            // A timelapse admits 1 of N pairs by design; real-time throughput does not apply.
            if state.phase == .recording && retimer == nil {
                overloaded = monitor.observe(seconds: time, accepted: segment.pairs,
                                             dropped: segment.lossCount, fps: state.profile.fps)
            }
        }
        if state.phase == .arming && time - startedAt > 3 + (retimer?.startAllowance ?? 0) {
            if recorder?.hasVideo == true || !state.audioReady {
                close(problem: "O som do microfone não arrancou.")
            } else { handle(RecordingError.capacity("Os dois codificadores não arrancaram a tempo.")) }
            return
        }
        if state.phase == .recording && time - lastMicAt > 1 {
            close(problem: "O microfone deixou de entregar som.")
            return
        }
        if state.phase == .recording && time - lastPairAt > (retimer?.stallLimit ?? 1.5) { overloaded = true }
        if let trial, state.phase == .recording && state.elapsed >= Double(trial.seconds) {
            close()
            return
        }
        let lowSpace = StorageBudget(profile: state.profile).mustStop(available: conditions.availableBytes)
        let decision = QualityPolicy.recording(current: state.profile, supported: state.capabilities.profiles,
            system: conditions.system, camera: conditions.camera,
            live: state.phase == .recording && retimer == nil && trial == nil,
            overloaded: overloaded, lowSpace: lowSpace)
        switch decision {
        case .keep: publish()
        case .reduce(let next):
            if conditions.load >= .serious && state.requestedVideo.quality.proRes { recovery.reduced() }
            let why = conditions.load >= .serious
                ? PressureHistory.cause(system: conditions.system, camera: conditions.camera)
                : "Cadência insuficiente"
            close(reason: why, reduceTo: next)
        case .stop:
            let reason = lowSpace ? "Pouco espaço livre." :
                (conditions.load >= .serious ? "Temperatura ou pressão excessiva." : "Cadência insuficiente no perfil mínimo.")
            if conditions.load == .critical { running = false }
            close(reason: reason, problem: reason)
        }
    }

    func installNotifications() {
        let center = NotificationCenter.default
        func watch(_ name: Notification.Name, object: AnyObject? = nil, action: @escaping (CaptureEngine, Notification) -> Void) {
            let observer = center.addObserver(forName: name, object: object, queue: nil) { [weak self] notice in
                self?.samples.async { [weak self] in
                    guard let self else { return }
                    action(self, notice)
                }
            }
            observers.append(observer)
        }
        watch(ProcessInfo.thermalStateDidChangeNotification) { engine, _ in engine.poll() }
        watch(UIApplication.didReceiveMemoryWarningNotification) { engine, _ in
            guard engine.running, !engine.configuring else { return }
            engine.renderer.context.clearCaches()
            engine.renderer.planes?.flush()
            if engine.state.phase == .recording {
                let next = engine.state.profile.nextLower(in: engine.state.capabilities.profiles)
                engine.close(reason: "Pressão de memória", reduceTo: next)
            }
        }
        watch(AVCaptureSession.wasInterruptedNotification, object: nil) { engine, notice in
            guard engine.running, !engine.configuring, (notice.object as? AVCaptureSession) === engine.hardware.session else { return }
            engine.interrupted("A câmara foi interrompida.")
        }
        watch(AVCaptureSession.runtimeErrorNotification, object: nil) { engine, notice in
            guard engine.running, !engine.configuring, (notice.object as? AVCaptureSession) === engine.hardware.session else { return }
            engine.interrupted("A sessão de câmara falhou.")
        }
        watch(AVAudioSession.interruptionNotification) { engine, notice in
            guard let raw = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            engine.interrupted("A sessão de áudio foi interrompida.")
        }
        watch(AVAudioSession.routeChangeNotification) { engine, notice in
            guard engine.running, !engine.configuring, engine.state.kind == .video,
                  let raw = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .newDeviceAvailable || reason == .oldDeviceUnavailable ||
                    reason == .routeConfigurationChange else { return }
            engine.poll()
            let audio = AVAudioSession.sharedInstance()
            let previous = notice.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            // Do not stop a take for an output-only route change. A PCM format
            // change is checked on admission even when no route notice arrives.
            let before = previous?.inputs.map(\.uid)
            let after = audio.currentRoute.inputs.map(\.uid)
            if let before, before != after, engine.recorder != nil && after.isEmpty {
                engine.close(problem: "Microfone desligado. O par foi fechado.")
            } else if engine.state.phase == .ready, reason == .oldDeviceUnavailable,
                      engine.state.controls.audioPreference != .automatic,
                      !after.isEmpty, let before, before != after {
                engine.state.controls.audioPreference = .automatic
                engine.state.message = "Microfone alterado. Entrada automática."
                engine.configure(engine.state.profile)
            }
        }
    }

    func interrupted(_ message: String) {
        guard running, !configuring else { return }
        if take != nil {
            running = false
            close(problem: message)
        } else if summarizing {
            running = false
            terminalError = message
        } else { fail(message) }
    }
}
