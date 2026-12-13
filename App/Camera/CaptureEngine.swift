// Adaptation of HorizonCamera's session and frame queues.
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
    private var lastFrameAt = -1.0
    private var lastPreviewAt = -1.0
    private var monitor = ThroughputMonitor()
    private var matcher = FrameMatcher<SensorFrame>()
    private var previousConfiguration: CameraState?
    private var videoProfile = CaptureProfile.mixed30
    private var pendingStill = false
    private var lastMeterAt = -1.0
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

    func suspend() {
        samples.async { [self] in
            wantsPreview = false
            if pendingStill { pendingStill = false }
            if take != nil { close(reason: "Câmara em pausa") }
            else if summarizing { pauseAfterWrite() }
            else if !configuring { powerDown() }
        }
    }

    func select(profile: CaptureProfile? = nil, stabilize: Bool? = nil,
                route: CameraRoute? = nil, kind: CaptureKind? = nil) {
        samples.async { [self] in
            guard state.phase == .ready, !configuring else { return }
            if let route, !state.capabilities.routes.contains(route) { return }
            if kind == .video && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
                state.message = "Ativa o microfone nas Definições para gravar com áudio."
                publish()
                return
            }
            previousConfiguration = state
            if state.kind == .video { videoProfile = state.profile }
            if let stabilize { state.controls.stabilize = stabilize }
            if let route, route != state.route {
                state.route = route
                state.controls = Controls(stabilize: state.controls.stabilize)
            }
            var next = profile ?? state.profile
            if let kind {
                state.kind = kind
                next = kind == .photo ? .uhd30 : videoProfile
            }
            if state.kind == .photo || state.route.isMulti || (route != nil && state.route.primary == .front) {
                next.log = false
            }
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

    func adjust(zoom: Double? = nil, exposure: Float? = nil, focus: Float? = nil,
                autofocus: Bool = false, point: Point2? = nil, secondary: Bool = false,
                iso: Float? = nil, shutter: Double? = nil, kelvin: Float? = nil,
                autoExposure: Bool = false, autoWhite: Bool = false) {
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
            if autoWhite { state.controls.kelvin = nil }
            if let kelvin, kelvin.isFinite, caps.manualWhiteBalance { state.controls.kelvin = min(9_000, max(2_500, kelvin)) }
            hardware.adjust(state.controls, focusPoint: point, secondary: secondary) { [weak self] message in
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
            guard state.kind == .video, state.canStart, take == nil, !configuring else { return }
            terminalError = nil
            pausedForLifecycle = false
            receipts.removeAll()
            take = TakeSequence(orientation: state.conditions.rotation)
            state.message = nil
            state.elapsed = 0
            state.losses = 0
            state.horizontalFPS = 0
            state.verticalFPS = 0
            state.lossDetail = nil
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
        matcher = FrameMatcher()
        lastPreviewAt = -1
        state.audioLevel = 0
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
        let route = state.route
        let kind = state.kind
        let adapting = take != nil
        hardware.queue.async { [self] in
            do {
                guard renderer.planes != nil || kind == .photo else {
                    throw RecordingError.camera("O iPhone não conseguiu preparar o processamento Metal.")
                }
                let setup = try hardware.start(requested: requested, route: route, kind: kind,
                                               controls: controlsForStart, delegate: self, samples: samples)
                if adapting && !setup.0.fits(under: requested) {
                    throw RecordingError.capacity("A câmara não admite uma redução segura.")
                }
                samples.async { [self] in
                    configuring = false
                    running = true
                    previousConfiguration = nil
                    state.profile = setup.0
                    if let seconds = state.controls.shutter, let range = setup.1.shutter {
                        state.controls.shutter = min(range.upperBound, max(range.lowerBound, seconds))
                    } else { state.controls.shutter = nil; state.controls.iso = nil }
                    if !setup.1.manualWhiteBalance { state.controls.kelvin = nil }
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
                    } else if wantsPreview, let previous = previousConfiguration {
                        previousConfiguration = nil
                        state = previous
                        state.message = error.localizedDescription + " Reposto o modo anterior."
                        configure(previous.profile)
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
        if trial != nil, let key = take?.key {
            samples.asyncAfter(deadline: .now() + .milliseconds(9900)) { [weak self] in
                guard let self, self.take?.key == key, self.state.phase.canStop else { return }
                self.close()
            }
        }
    }

    // MARK: Delivery

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard running, !configuring, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        do {
            if output === hardware.audio {
                lastMicAt = now
                if lastMicAt - lastMeterAt >= 0.05 {
                    lastMeterAt = lastMicAt
                    let db = AudioMeter.decibels(sampleBuffer) ?? connection.audioChannels.first?.averagePowerLevel ?? -80
                    state.audioLevel = db.isFinite ? max(0, min(1, (db + 60) / 60)) : 0
                }
                if state.phase == .arming, !waitingForRotation, recorder == nil, let take {
                    let directory = try trial?.prepare() ?? SegmentFiles.prepare(profile: state.profile)
                    let current = try PairRecorder(key: take.key, directory: directory, profile: state.profile,
                        firstAudio: sampleBuffer, renderer: renderer, queue: samples, live: true,
                        cameraMode: state.route.label, onFailure: { [weak self] error in self?.handle(error) })
                    current.onCommit = { [weak self] in
                        guard let self else { return }
                        self.lastPairAt = self.now
                        self.confirmStartIfReady()
                    }
                    recorder = current
                } else {
                    try recorder?.receiveAudio(sampleBuffer)
                }
                confirmStartIfReady()
                return
            }
            let secondary = output === hardware.otherVideo
            guard output === hardware.video || secondary, let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let time = now
            let show = time - lastPreviewAt >= 0.90 / Double(state.previewRate)
            let writing = recorder != nil && (state.phase == .arming || state.phase == .recording)
            guard show || writing || pendingStill || state.route.isMulti else { return }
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
            if state.profile.log && !PlaneRenderer.hasLog(pixel) {
                if writing { throw RecordingError.camera("O iPhone interrompeu o sinal Apple Log.") }
                var sdr = state.profile
                sdr.log = false
                state.message = "O sinal Apple Log não foi confirmado. Reposto SDR."
                configure(sdr)
                return
            }
            let firstRotation = take?.orientation ?? state.conditions.rotation
            let otherRotation = take?.secondaryOrientation ?? state.conditions.secondaryRotation ?? firstRotation
            let sensor = SensorFrame(pixel: pixel, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                                     rotation: secondary ? otherRotation : firstRotation)
            let pair: SensorPair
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
            lastFrameAt = time
            if writing { try recorder?.receiveSensors(pair) }
            if show || pendingStill {
                let frame = try renderer.preview(pair, profile: state.profile)
                state.sourceSize = [pair.first, pair.second].compactMap { $0 }.map {
                    "\(Int($0.size.width)) × \(Int($0.size.height))"
                }.joined(separator: " + ")
                state.scaledSide = frame.enlarged
                feed.publish(frame)
                lastPreviewAt = time
                if pendingStill { saveStill(frame) }
            }
        } catch { handle(error) }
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
        guard running, !configuring, output === hardware.video || output === hardware.otherVideo else { return }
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
        take = nil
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
            samples.async { [self] in
                summarizing = false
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
        if pendingStill && time - startedAt > 3 {
            pendingStill = false
            state.phase = .ready
            state.message = "A captura não recebeu duas imagens sincronizadas."
        }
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
            if state.phase == .ready && time - startedAt > 6 && (!state.videoReady || (state.kind == .video && !state.audioReady)) {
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
            state.horizontalFPS = segment.effectiveHorizontalFPS
            state.verticalFPS = segment.effectiveVerticalFPS
            state.lossDetail = "Sensor \(segment.cameraLosses) · GPU \(segment.droppedByGPU ?? 0) · Encoder \(segment.droppedByEncoder ?? 0)"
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
        if trial != nil && state.phase == .recording && state.elapsed >= 9.75 {
            close()
            return
        }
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
