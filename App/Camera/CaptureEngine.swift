// Single-source adaptation of HorizonCamera's session and frame queues.
// The sample queue owns the take, both writers and all state transitions.
import AVFoundation
import CoreImage
import UIKit

final class CaptureEngine: NSObject, CameraHardware.Delegate, @unchecked Sendable {
    private let hardware = CameraHardware()
    private let samples = DispatchQueue(label: "appcam.camera.samples", qos: .userInitiated,
                                        autoreleaseFrequency: .workItem)
    private let renderer: ImageRenderer
    private let feed: PreviewFeed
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
    private var lastFrameAt = -1.0
    private var lastPreviewAt = -1.0
    private var monitor = ThroughputMonitor()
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

    init(renderer: ImageRenderer, feed: PreviewFeed, update: @escaping @MainActor (CameraState) -> Void) {
        self.renderer = renderer
        self.feed = feed
        self.update = update
        super.init()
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
            guard !configuring, take == nil, !summarizing else { return }
            if running && state.phase != .failed { return }
            configure(state.profile)
        }
    }

    func suspend() {
        samples.async { [self] in
            wantsPreview = false
            if take != nil { close(reason: "Câmara em pausa") }
            else if summarizing { pauseAfterWrite() }
            else if !configuring { powerDown() }
        }
    }

    func select(profile: CaptureProfile? = nil, stabilize: Bool? = nil) {
        samples.async { [self] in
            guard state.phase == .ready, !configuring else { return }
            if let stabilize { state.controls.stabilize = stabilize }
            state.message = nil
            configure(profile ?? state.profile)
        }
    }

    func adjust(zoom: Double? = nil, exposure: Float? = nil, focus: Float? = nil,
                autofocus: Bool = false, point: Point2? = nil) {
        samples.async { [self] in
            guard state.phase.takesInput else { return }
            let caps = state.capabilities
            if let zoom, zoom.isFinite {
                state.controls.zoom = min(max(zoom, caps.zoom.lowerBound), caps.zoom.upperBound)
            }
            if let exposure, exposure.isFinite {
                state.controls.exposure = min(max(exposure, caps.ev.lowerBound), caps.ev.upperBound)
            }
            if autofocus || point != nil { state.controls.focus = nil }
            if let focus, focus.isFinite, caps.manualFocus { state.controls.focus = min(max(focus, 0), 1) }
            hardware.adjust(state.controls, focusPoint: point) { [weak self] message in
                self?.samples.async { [weak self] in
                    self?.state.message = message
                    self?.publish()
                }
            }
            publish()
        }
    }

    func record() {
        samples.async { [self] in
            guard state.canStart, take == nil, !configuring else { return }
            terminalError = nil
            pausedForLifecycle = false
            receipts.removeAll()
            take = TakeSequence(orientation: state.conditions.rotation)
            state.message = nil
            state.elapsed = 0
            state.losses = 0
            state.actualFPS = 0
            state.part = 1
            refreshOrientationAndArm()
        }
    }

    func stopRecording() {
        samples.async { [self] in
            guard take != nil, state.phase.canStop else { return }
            close()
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
        generation += 1
        state.phase = take == nil ? .configuring : .adapting
        state.sourceSize = nil
        state.scaledSide = nil
        state.videoReady = false
        state.audioReady = false
        lastFrameAt = -1
        lastMicAt = -1
        feed.publish(nil)
        publish()
        let controlsForStart = state.controls
        hardware.queue.async { [self] in
            do {
                let setup = try hardware.start(requested: requested, controls: controlsForStart,
                                               delegate: self, samples: samples)
                samples.async { [self] in
                    configuring = false
                    running = true
                    state.profile = setup.0
                    state.capabilities = setup.1
                    state.conditions = setup.2
                    state.controls.zoom = min(max(state.controls.zoom, setup.1.zoom.lowerBound), setup.1.zoom.upperBound)
                    if !setup.1.standard { state.controls.stabilize = false }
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
                    } else if wantsPreview { fail(error.localizedDescription) }
                    else { powerDown() }
                }
            }
        }
    }

    private func powerDown() {
        generation += 1
        running = false
        timer?.cancel()
        timer = nil
        state.videoReady = false
        state.audioReady = false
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
        publish()
        hardware.queue.async { [self] in
            let snapshot = hardware.conditions(refreshDisk: true)
            samples.async { [self] in
                guard current == generation, take?.key == key, take?.stopRequested == false,
                      state.phase == .arming else { return }
                state.conditions = snapshot
                take?.orientation = snapshot.rotation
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
    }

    // MARK: Delivery

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard running, !configuring, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        do {
            if output === hardware.audio {
                lastMicAt = now
                if let db = connection.audioChannels.first?.averagePowerLevel, db.isFinite {
                    state.audioLevel = max(0, min(1, (db + 54) / 54))
                }
                if state.phase == .arming, !waitingForRotation, recorder == nil, let take {
                    let directory = try SegmentFiles.prepare(profile: state.profile)
                    recorder = try PairRecorder(key: take.key, directory: directory, profile: state.profile,
                                                firstAudio: sampleBuffer, renderer: renderer, queue: samples)
                } else {
                    try recorder?.receiveAudio(sampleBuffer)
                }
                confirmStartIfReady()
                return
            }
            guard output === hardware.video, let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let time = now
            let rate = state.conditions.load >= .serious ? 12.0 : 30.0
            let show = time - lastPreviewAt >= 0.90 / rate
            let writing = recorder != nil && (state.phase == .arming || state.phase == .recording)
            guard show || writing else { return }
            let width = CVPixelBufferGetWidth(pixel)
            let height = CVPixelBufferGetHeight(pixel)
            if width < state.profile.width || height < state.profile.height {
                if writing { throw RecordingError.capacity("O sensor entregou uma resolução inferior à solicitada.") }
                if state.phase == .ready && time - startedAt > 1 {
                    if let lower = state.profile.nextLower(in: state.capabilities.profiles) {
                        state.message = "O sensor entregou uma imagem menor. A tentar \(lower.label)."
                        configure(lower)
                    } else { fail("A resolução da câmara é inferior ao perfil mínimo.") }
                }
                return
            }
            let frame = try renderer.compose(CIImage(cvPixelBuffer: pixel),
                                             rotation: take?.orientation ?? state.conditions.rotation,
                                             profile: state.profile)
            lastFrameAt = time
            if show {
                state.sourceSize = "\(width) × \(height)"
                state.scaledSide = frame.framing.enlargedSide
                feed.publish(frame)
                lastPreviewAt = time
            }
            guard writing, let recorder else { return }
            let before = recorder.segment.pairs
            try recorder.receiveVideo(frame, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                                      duration: CMSampleBufferGetDuration(sampleBuffer))
            if recorder.segment.pairs > before { lastPairAt = time }
            confirmStartIfReady()
        } catch { handle(error) }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard output === hardware.video else { return }
        let reason = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason,
                                     attachmentModeOut: nil) as? String
        recorder?.cameraDrop(discontinuity: reason == (kCMSampleBufferDroppedFrameReason_Discontinuity as String))
    }
}

private extension CaptureEngine {
    func confirmStartIfReady() {
        if state.phase == .arming, let recorder, recorder.hasVideo, recorder.hasAudio {
            state.phase = .recording
            publish()
        }
    }

    func handle(_ error: Error) {
        let message = error.localizedDescription
        guard let take else {
            if state.phase == .ready { fail(message) }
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
        if let reduceTo {
            take?.requestLower(reduceTo, current: state.profile)
        } else {
            take?.stop()
            if let problem { terminalError = problem }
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
            afterClose(segment)
        }
    }

    func afterClose(_ closed: Segment?) {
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
        take = nil
        state.phase = .checking
        publish()
        let closed = receipts
        receipts.removeAll()
        if !wantsPreview { pauseAfterWrite() }

        Task { [self] in
            var complete = 0
            var losses = 0
            var discontinuities = false
            var problem: String?
            for segment in closed {
                let checked = await SegmentStore.shared.inspect(segment)
                do { try SegmentFiles.persist(checked) }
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
                let title = complete == 1 ? "Dois vídeos guardados na app." : "\(complete) pares guardados em partes."
                let warning = losses > 0 || discontinuities ? " Há perdas ou interrupções. Confere a biblioteca." : ""
                message = title + warning + (problem.map { " " + $0 } ?? "")
            }
            samples.async { [self] in
                summarizing = false
                state.message = terminalError.map { "\($0) \(message)" } ?? message
                terminalError = nil
                state.elapsed = 0
                state.part = 1
                state.losses = 0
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
        timer.schedule(deadline: .now(), repeating: .milliseconds(350), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.poll() }
        self.timer = timer
        timer.resume()
    }

    func poll(refreshDisk: Bool = false) {
        guard running, !pendingPoll, !configuring else { return }
        let disk = refreshDisk || pollCount % 5 == 0
        pollCount += 1
        pendingPoll = true
        let current = generation
        hardware.queue.async { [self] in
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
        guard state.phase == .arming || state.phase == .recording else {
            if state.phase == .ready {
                switch QualityPolicy.preview(current: state.profile, supported: state.capabilities.profiles,
                                             load: state.conditions.load) {
                case .keep: break
                case .reduce(let safe):
                    state.message = "Pressão elevada. Pré-visualização ajustada para \(safe.label)."
                    configure(safe)
                    return
                case .stop:
                    fail("Pressão excessiva. Deixa o iPhone arrefecer.")
                    return
                }
            }
            if state.phase == .ready && time - startedAt > 6 && (!state.videoReady || !state.audioReady) {
                fail(state.videoReady ? "Sem som do microfone. Confere a entrada e tenta novamente." :
                     "A câmara deixou de entregar imagem. Tenta novamente.")
                return
            }
            publish()
            return
        }
        let conditions = state.conditions
        var overloaded = false
        if let segment = recorder?.segment {
            state.elapsed = (take?.previousSeconds ?? 0) + segment.duration
            state.losses = (take?.previousLosses ?? 0) + segment.lossCount
            state.actualFPS = segment.effectiveFPS
            if state.phase == .recording {
                overloaded = monitor.observe(seconds: time, accepted: segment.pairs,
                                             dropped: segment.lossCount, fps: state.profile.fps)
            }
        }
        if state.phase == .arming && time - startedAt > 3 {
            if recorder?.hasVideo == true || !state.audioReady {
                close(problem: "O som do microfone não arrancou.")
            } else { handle(RecordingError.capacity("Os dois codificadores não arrancaram a tempo.")) }
            return
        }
        if state.phase == .recording && time - lastMicAt > 1 {
            close(problem: "O microfone deixou de entregar som.")
            return
        }
        if state.phase == .recording && time - lastPairAt > 1.5 { overloaded = true }
        let lowSpace = StorageBudget(profile: state.profile).mustStop(available: conditions.availableBytes)
        let decision = QualityPolicy.evaluate(current: state.profile, supported: state.capabilities.profiles,
                                              load: conditions.load, overloaded: overloaded, lowSpace: lowSpace)
        switch decision {
        case .keep: publish()
        case .reduce(let next):
            let why = conditions.load >= .serious ? "Pressão térmica ou da câmara" : "Cadência insuficiente"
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
            if engine.state.phase == .recording {
                let next = engine.state.profile.nextLower(in: engine.state.capabilities.profiles)
                engine.close(reason: "Pressão de memória", reduceTo: next)
            }
        }
        watch(AVCaptureSession.wasInterruptedNotification, object: hardware.session) { engine, _ in
            engine.interrupted("A câmara foi interrompida.")
        }
        watch(AVCaptureSession.runtimeErrorNotification, object: hardware.session) { engine, _ in
            engine.interrupted("A sessão de câmara falhou.")
        }
        watch(AVAudioSession.interruptionNotification) { engine, notice in
            guard let raw = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            engine.interrupted("A sessão de áudio foi interrompida.")
        }
        watch(AVAudioSession.routeChangeNotification) { engine, notice in
            guard engine.recorder != nil, !engine.configuring,
                  let raw = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
            engine.close(problem: "A rota do microfone mudou. Inicia uma nova tomada.")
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
