// Based on HorizonCamera.MovieRecorder and DualCam-Studio.RecordingCoordinator.
// CoachNow/NextLevel's timestamp gate is extended to a common exclusive end.
// MIT notices and upstream revisions are included in ThirdPartyNotices.txt.
import AVFoundation
import CoreImage

/// One serial queue for camera delivery, audio admission, pair ordering and
/// finish callbacks. The live path bounds work to three outstanding Metal commands.
final class PairRecorder {
    private let channels: ChannelPair<MovieChannel>
    private var horizontal: MovieChannel { channels.horizontal }
    private var vertical: MovieChannel { channels.vertical }
    private let renderer: ImageRenderer
    private let queue: DispatchQueue
    private let profile: CaptureProfile
    private let firstAudioPTS: CMTime
    private var audio: AudioPipeline
    private let voice: VoiceProcessor?
    private var timeOffset = CMTime.zero
    private var audioFloor: CMTime?
    private var resumeAudio: [CMSampleBuffer] = []
    private enum PauseState { case playing, pausing, paused, resuming }
    private var pauseState: PauseState = .playing
    var isResuming: Bool { pauseState == .resuming }
    private var window = PairWindow<CMTime>()
    private var origin: CMTime? { startPTS ?? window.origin }
    private var end: CMTime? { window.end }
    private var audioFailed = false
    private var closing = false
    private var finished = false
    private var waiting: [(Segment) -> Void] = []
    private(set) var segment: Segment

    func observePressure(system: LoadLevel, camera: LoadLevel) {
        guard !draining else { return }
        var history = segment.pressureHistory ?? PressureHistory()
        history.observe(system: system, camera: camera, elapsed: segment.duration)
        segment.pressureHistory = history
    }
    private(set) var draining = false

    init(key: SegmentKey, directory: URL, profile: CaptureProfile,
         firstAudio: CMSampleBuffer, renderer: ImageRenderer, queue: DispatchQueue,
         live: Bool = false, cameraMode: String? = nil, cameraLabels: [VideoSide: String]? = nil,
         timelapse: Int? = nil, useCompression: Bool? = nil,
         enhanceVoice: Bool = false, onFailure: ((Error) -> Void)? = nil) throws {
        self.onFailure = onFailure
        self.renderer = renderer
        self.queue = queue
        self.profile = profile
        firstAudioPTS = CMSampleBufferGetPresentationTimeStamp(firstAudio)
        segment = Segment(id: key, created: Date(), profile: profile)
        segment.cameraMode = cameraMode
        segment.cameraLabels = cameraLabels
        segment.timelapse = timelapse
        let format = try MicrophoneFormat(firstAudio)
        // Original mode passes the same unprocessed PCM packet to both MOVs.
        voice = enhanceVoice ? try VoiceProcessor(format) : nil
        var audio = AudioPipeline(format: format)
        try audio.enqueue(firstAudio)
        self.audio = audio
        let compressed = live && (useCompression ?? RealtimeEncoder.preferred(profile))
        let first = try MovieChannel(url: directory.appendingPathComponent(key.videoName(.horizontal)),
                                     side: .horizontal, profile: profile, microphone: format, planar: live,
                                     compressed: compressed)
        do {
            let second = try MovieChannel(url: directory.appendingPathComponent(key.videoName(.vertical)),
                                          side: .vertical, profile: profile, microphone: format, planar: live,
                                          compressed: compressed)
            // Prepare both files on the opening microphone packet. Their shared
            // session time still comes from the first eligible video frame.
            if live && profile.dualProRes {
                do {
                    try first.prepareWriting()
                    try second.prepareWriting()
                } catch {
                    second.cancelIfEmpty()
                    throw error
                }
            }
            channels = ChannelPair(horizontal: first, vertical: second)
            if let a = first.encoder, let b = second.encoder {
                metrics.direct = true
                metrics.hardwareConfirmed = a.hardwareConfirmed && b.hardwareConfirmed
                metrics.speedHint = a.speedHint && b.speedHint
                metrics.peakHint = a.peakHint && b.peakHint
                metrics.strategy = a.plan.rawValue
            }
        } catch {
            first.cancelIfEmpty()
            throw error
        }
    }

    var hasVideo: Bool { segment.pairs > 0 }
    /// No frame is rendering on the GPU. Tests pace on this.
    var gpuIdle: Bool { inFlight == 0 && startup.isEmpty }
    var hasAudio: Bool { audio.writtenUntil != nil }

    func cameraDrop(discontinuity: Bool) {
        guard !draining, hasVideo, pauseState == .playing else { return }
        segment.cameraLosses += 1
        segment.discontinuity = segment.discontinuity || discontinuity
    }

    func receiveAudio(_ packet: CMSampleBuffer) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !closing, !audioFailed, !liveFailed else { return }
        if pauseState == .paused { return }
        if pauseState == .resuming {
            guard !draining else { return }
            if let first = resumeAudio.first {
                let elapsed = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(packet),
                                             CMSampleBufferGetPresentationTimeStamp(first))
                guard resumeAudio.count < 96, elapsed.isNumeric, elapsed.seconds < 0.75 else {
                    throw RecordingError.interruption("A câmara demorou a retomar. A gravação anterior foi preservada.")
                }
            }
            resumeAudio.append(packet)
            return
        }
        if (draining || pauseState == .pausing) && gpuIdle && encoded.isEmpty {
            guard let end, !audio.hasReached(end) else { return }
        }
        do {
            try audio.enqueue(AudioPipeline.shifted(packet, by: timeOffset))
            if !draining { _ = try writeAudio(final: false) }
        } catch {
            audioFailed = true
            segment.note(error.localizedDescription)
            throw error
        }
    }

    /// No new video may enter the pause barrier. Audio may still be in transit
    /// for the final submitted image. The writers remain open throughout.
    func pause(ready: @escaping () -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard pauseState == .playing, hasVideo, !draining, !closing, !liveFailed else { return }
        pauseState = .pausing
        settlePause(until: .now() + .seconds(2), didFlush: false, ready: ready)
    }

    private func settlePause(until deadline: DispatchTime, didFlush: Bool, ready: @escaping () -> Void) {
        guard pauseState == .pausing, !draining, !closing, !liveFailed else { return }
        var flushed = didFlush
        if gpuIdle, !flushed {
            horizontal.encoder?.flush()
            vertical.encoder?.flush()
            flushed = true
        }
        do {
            if gpuIdle, encoded.isEmpty, let end, audio.hasReached(end), try writeAudio(final: true) {
                guard let last = audio.writtenUntil,
                      abs(CMTimeSubtract(end, last).seconds) <= 1 / Double(profile.minimumFPS) else {
                    throw RecordingError.interruption("O áudio não alcançou o ponto de pausa.")
                }
                pauseState = .paused
                ready()
                return
            }
            guard DispatchTime.now() < deadline else {
                throw RecordingError.interruption("Não foi possível sincronizar a pausa. A fechar o par.")
            }
            let submittedFlush = flushed
            queue.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self] in
                self?.settlePause(until: deadline, didFlush: submittedFlush, ready: ready)
            }
        } catch { abortLive(error) }
    }

    func resume() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard pauseState == .paused, !draining, !closing, !liveFailed else { return }
        resumeAudio.removeAll(keepingCapacity: true)
        pauseState = .resuming
    }

    private func resumedPair(_ input: SensorPair) throws -> SensorPair? {
        guard pauseState == .playing || pauseState == .resuming else { return nil }
        if pauseState == .resuming {
            guard let end, let packet = resumeAudio.first else { return nil }
            let first = CMSampleBufferGetPresentationTimeStamp(packet)
            let raw = input.first.pts
            let other = input[.vertical].pts
            guard first.isNumeric, raw.isNumeric, other.isNumeric, raw.epoch == first.epoch,
                  raw.epoch == firstAudioPTS.epoch, other.epoch == raw.epoch else {
                throw RecordingError.interruption("Os relógios mudaram durante a pausa.")
            }
            guard let offset = window.resumeOffset(primary: raw, secondary: other, firstAudio: first,
                                                   subtract: CMTimeSubtract) else { return nil }
            guard offset.isNumeric, offset >= timeOffset else {
                throw RecordingError.interruption("O tempo da câmara recuou durante a pausa.")
            }
            timeOffset = offset
            audioFloor = end
            audio.beginNewInterval()
            for item in resumeAudio { try audio.enqueue(AudioPipeline.shifted(item, by: offset)) }
            resumeAudio.removeAll(keepingCapacity: true)
            segment.pauses = (segment.pauses ?? 0) + 1
            pauseState = .playing
        }
        guard timeOffset != .zero else { return input }
        func map(_ sensor: SensorFrame) -> SensorFrame {
            SensorFrame(pixel: sensor.pixel, pts: CMTimeSubtract(sensor.pts, timeOffset),
                        rotation: sensor.rotation, plan: sensor.plan)
        }
        return SensorPair(first: map(input.first), second: input.second.map(map), adjustments: input.adjustments,
                          noiseStrength: input.noiseStrength)
    }

    private struct ScheduledFrame {
        let sequence: Int
        let primaryPTS: CMTime
        let finish: CMTime
        let images: [(MovieChannel, CVPixelBuffer, CMTime)]
    }

    private var startup = StartupBuffer<SensorPair>()
    private var pumping = false
    private var retryingPool = false
    var startConsent: UpscaleConsent?
    private var submitted = 0
    private var completed = 0
    private var inFlight: Int { submitted - completed }
    private var completedFrames: [Int: (ScheduledFrame, Bool)] = [:]
    private var startPTS: CMTime?
    private var sensorCadence = SensorCadence()
    private var previousPrimaryPTS: CMTime?
    private var previousSecondaryPTS: CMTime?
    private var liveFailed = false
    private let onFailure: ((Error) -> Void)?

    /// Admission runs on the sample queue. GPU work completes asynchronously, so
    /// a slow encoder cannot leave hundreds of microphone or image buffers queued.
    func receiveSensors(_ input: SensorPair) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !draining, !closing, !liveFailed else { return }
        guard renderer.planes != nil else { throw RecordingError.capacity("Metal indisponível.") }
        guard let pair = try resumedPair(input) else { return }
        let pts = pair.first.pts
        let otherPTS = pair[.vertical].pts
        guard pts.isNumeric, otherPTS.isNumeric, pts.epoch == firstAudioPTS.epoch,
              otherPTS.epoch == pts.epoch else {
            throw RecordingError.interruption("Os relógios de áudio e vídeo não coincidem.")
        }
        let earliest = min(pts, otherPTS)
        guard earliest >= firstAudioPTS else { return }
        if let previousSecondaryPTS, otherPTS <= previousSecondaryPTS {
            segment.rejectedPairs += 1
            return
        }
        if let previousPrimaryPTS {
            let elapsed = CMTimeSubtract(pts, previousPrimaryPTS).seconds
            guard let missing = sensorCadence.advance(elapsed: elapsed, fps: profile.fps) else {
                segment.rejectedPairs += 1
                return
            }
            if missing > 0 {
                segment.discontinuity = true
                segment.sourceGaps = (segment.sourceGaps ?? 0) + missing
            }
        }
        let tick = sensorCadence.tick
        if startPTS == nil {
            try horizontal.start(at: earliest)
            try vertical.start(at: earliest)
            startPTS = earliest
            metrics.rotation = pair.first.rotation.rawValue
            segment.actualSource = [pair.first, pair.second].compactMap { $0 }.map {
                "\(Int($0.size.width)) × \(Int($0.size.height))"
            }.joined(separator: " + ")
        }
        previousPrimaryPTS = pts
        previousSecondaryPTS = otherPTS
        if direct && encoded.count + inFlight >= RealtimeEncoder.maxPending {
            metrics.pendingLimit += 1
            return try rejectBeforeAppend()
        }
        if startup.protects(profile, tick: tick) {
            pumpStartup()
            guard !liveFailed else { return }
            if startup.enqueue(pair, tick: tick) {
                pumpStartup()
                return
            }
            // Only sustained overload reaches this path. Count the rejected
            // pair without displacing an older image or hiding the gap.
            if inFlight < 3 { return try rejectBeforeAppend() }
        }
        guard inFlight < 3 else {
            if waitingForRawWriter != nil {
                if hasVideo { return try rejectBeforeAppend() }
                segment.droppedByEncoder = (segment.droppedByEncoder ?? 0) + 1
            } else {
                segment.droppedByGPU = (segment.droppedByGPU ?? 0) + 1
            }
            segment.rejectedPairs += 1
            return
        }

        _ = try submitPair(pair, tick: tick, retryPool: false)
    }

    private func pumpStartup() {
        guard !pumping, !liveFailed, !closing, !finished else { return }
        pumping = true
        defer { pumping = false }
        do {
            while !liveFailed, let next = startup.next(inFlight: inFlight) {
                if try submitPair(next.frame, tick: next.tick, retryPool: true) {
                    if !liveFailed { startup.submitted() }
                } else {
                    if !retryingPool {
                        retryingPool = true
                        queue.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self] in
                            self?.retryingPool = false
                            self?.pumpStartup()
                        }
                    }
                    break
                }
            }
        } catch { abortLive(error) }
    }

    private func submitPair(_ pair: SensorPair, tick: Int64, retryPool: Bool) throws -> Bool {
        guard let planes = renderer.planes else { throw RecordingError.capacity("Metal indisponível.") }
        let pts = pair.first.pts
        var images: [(MovieChannel, CVPixelBuffer, CMTime)] = []
        var work: [(SensorFrame, CVPixelBuffer)] = []
        for channel in [horizontal, vertical] {
            let side = channel.side
            let gate = FrameCadence(sourceRate: profile.fps, targetRate: profile[side].fps)
            guard gate.accepts(tick) else { continue }
            var source = pair[side]
            let target = side.size(for: profile)
            let plan = try pair.adjustments[side].plan(source: source.rotation.orientedSize(source.size), output: target)
            // Check the actual first pair before submitting either output to Metal or a writer.
            if submitted == 0, let startConsent, !startConsent.permits(plan, side: side, active: profile) {
                throw RecordingError.camera("O enquadramento mudou. Confirma a ampliação 4K antes de gravar.")
            }
            source.plan = plan
            source.denoise = pair.noiseStrength
            if plan.upscales {
                if segment.scaledSide == nil { segment.scaledSide = side }
                if segment.enlargedOutputs?.contains(side) != true {
                    segment.enlargedOutputs = (segment.enlargedOutputs ?? []) + [side]
                }
            }
            // Direct hand-off for an unmodified native landscape plane. Otherwise
            // use the writer's pool and a single pass per Y / CbCr plane.
            let native = source.rotation == .up && plan.isIdentity && source.denoise == 0
                && channel.accepts(source.pixel, profile: profile)
            if native {
                if profile.log && !PlaneRenderer.hasLog(source.pixel) {
                    throw RecordingError.camera("O sinal Apple Log não foi confirmado pela câmara.")
                }
                if profile.hdr && !PlaneRenderer.hasHLG(source.pixel) {
                    throw RecordingError.camera("O sinal HDR não foi confirmado pela câmara.")
                }
                images.append((channel, source.pixel, source.pts))
            } else {
                guard let surface = try channel.reserveForLive() else {
                    if retryPool { return false }
                    if side == .horizontal { metrics.bufferLimitH += 1 }
                    else { metrics.bufferLimitV += 1 }
                    try rejectBeforeAppend()
                    return false
                }
                work.append((source, surface))
                images.append((channel, surface, source.pts))
            }
        }
        let step = CMTime(value: 1, timescale: CMTimeScale(profile.fps))
        let frame = ScheduledFrame(sequence: submitted, primaryPTS: pts,
                                   finish: CMTimeAdd(pts, step), images: images)
        if work.isEmpty {
            submitted += 1
            complete(frame, success: true)
        } else {
            try planes.submit(work, log: profile.log, hdr: profile.hdr) { [weak self] success in
                self?.queue.async { [weak self] in self?.complete(frame, success: success) }
            }
            submitted += 1
        }
        return true
    }

    private func complete(_ frame: ScheduledFrame, success: Bool) {
        guard !closing, !finished else { return }
        completedFrames[frame.sequence] = (frame, success)
        deliverRendered()
    }

    private var waitingForRawWriter: DispatchTime?
    private var rawRetryScheduled = false

    /// A short writer stall must not discard an already rendered frame. Reuse
    /// the three-slot Metal window, keep original PTS and never block samples.
    private func deliverRendered() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !closing, !finished else { return }
        defer { if !startup.isEmpty { pumpStartup() } }
        while let (pending, ok) = completedFrames[completed] {
            if liveFailed {
                completedFrames[completed] = nil
                completed += 1
                continue
            }
            do {
                guard ok else { throw RecordingError.capacity("Metal falhou ao concluir um fotograma.") }
                if !direct, try !pending.images.allSatisfy({ try $0.0.readyForVideo() }) {
                    if let started = waitingForRawWriter {
                        guard DispatchTime.now() < started + .seconds(1) else {
                            throw RecordingError.capacity("A gravação ficou sem resposta durante um segundo.")
                        }
                    } else {
                        waitingForRawWriter = .now()
                        metrics.writerWaits += 1
                    }
                    if !rawRetryScheduled {
                        rawRetryScheduled = true
                        queue.asyncAfter(deadline: .now() + .milliseconds(4)) { [weak self] in
                            self?.rawRetryScheduled = false
                            self?.deliverRendered()
                        }
                    }
                    return
                }
                waitingForRawWriter = nil
                completedFrames[completed] = nil
                completed += 1
                if direct {
                    try compress(pending)
                    continue
                }
                var count = 0
                do {
                    for (channel, surface, time) in pending.images {
                        try channel.append(surface, at: time)
                        count += 1
                    }
                } catch {
                    if count > 0 { segment.note("O último fotograma só chegou a uma das saídas.") }
                    throw error
                }
                try confirmVideo(start: pending.primaryPTS, finish: pending.finish)
            } catch {
                waitingForRawWriter = nil
                abortLive(error)
            }
        }
    }

    /// An encoded group keeps compressed samples only. Never retain all the
    /// originating 4K surfaces while waiting for the other file to catch up.
    private final class EncodedGroup {
        let start: CMTime
        let end: CMTime
        let sides: [VideoSide]
        let lastPTS: CMTime
        var requested = false
        var samples = [VideoSide: CMSampleBuffer]()
        var failed = false
        var waitingForWriter = false

        init(_ frame: ScheduledFrame) {
            start = frame.primaryPTS
            end = frame.finish
            sides = frame.images.map { $0.0.side }
            lastPTS = frame.images.map { $0.2 }.max() ?? frame.primaryPTS
        }
    }

    private var encoded: [EncodedGroup] = []
    private var scheduledRetry = false
    private var flushing = false
    private var metrics = EncoderMetrics()
    private var direct: Bool { horizontal.encoder != nil }

    private func compress(_ frame: ScheduledFrame) throws {
        let group = EncodedGroup(frame)
        encoded.append(group)
        metrics.peakPending = max(metrics.peakPending, encoded.count)
        for (channel, surface, pts) in frame.images {
            let side = channel.side
            guard let encoder = channel.encoder else {
                throw RecordingError.capacity("O codificador de vídeo não arrancou.")
            }
            encoder.encode(surface, pts: pts) { [weak self, weak group] sample in
                self?.queue.async { [weak self, weak group] in
                    guard let self, let group, !self.closing, !self.liveFailed else { return }
                    if let sample { group.samples[side] = sample }
                    else { group.failed = true }
                    self.deliverCompressed()
                }
            }
        }

        // Some encoders buffer a slow side beyond MaxFrameDelayCount.
        // Leave three groups free for Metal. Ask only the lagging encoder
        // to emit its oldest two groups, including the secondary sensor's PTS.
        if encoded.count >= RealtimeEncoder.maxPending - 3,
           let oldest = encoded.first, !oldest.requested, !oldest.waitingForWriter {
            oldest.requested = true
            let cutoff = encoded[1].lastPTS
            for side in oldest.sides where oldest.samples[side] == nil {
                let channel = side == .horizontal ? horizontal : vertical
                channel.encoder?.flush(through: cutoff)
            }
        }
    }

    private func deliverCompressed() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !closing, !liveFailed else { return }
        do {
            while let group = encoded.first {
                if group.failed {
                    // Continuing after discarding a reference picture could make
                    // all following P-frames undecodable until the next keyframe.
                    metrics.compressionErrors += 1
                    segment.droppedByEncoder = (segment.droppedByEncoder ?? 0) + 1
                    segment.rejectedPairs += 1
                    throw RecordingError.capacity("O codificador perdeu uma imagem de referência.")
                }
                guard group.samples.count == group.sides.count else { return }
                let targets = group.sides.map { $0 == .horizontal ? horizontal : vertical }
                guard try targets.allSatisfy({ try $0.readyForVideo() }) else {
                    if !group.waitingForWriter {
                        metrics.writerWaits += 1
                        group.waitingForWriter = true
                    }
                    if !scheduledRetry {
                        scheduledRetry = true
                        queue.asyncAfter(deadline: .now() + .milliseconds(4)) { [weak self] in
                            self?.scheduledRetry = false
                            self?.deliverCompressed()
                        }
                    }
                    return
                }
                var count = 0
                do {
                    for channel in targets {
                        guard let packet = group.samples[channel.side] else {
                            throw RecordingError.capacity("A imagem comprimida está incompleta.")
                        }
                        try channel.appendCompressed(packet)
                        count += 1
                    }
                } catch {
                    if count > 0 { segment.note("O último fotograma só chegou a uma das saídas.") }
                    throw error
                }
                encoded.removeFirst()
                try confirmVideo(start: group.start, finish: group.end)
            }
        } catch { abortLive(error) }
    }

    private func abortLive(_ error: Error) {
        liveFailed = true
        startup.cancel()
        encoded.removeAll()
        segment.note(error.localizedDescription)
        if !draining { onFailure?(error) }
    }

    private func confirmVideo(start: CMTime, finish: CMTime) throws {
        if let previous = window.last, CMTimeSubtract(start, previous).seconds > 1.5 / Double(profile.fps) {
            segment.discontinuity = true
        }
        window.confirm(pts: start, finish: finish, epoch: start.epoch)
        segment.pairs += 1
        segment.horizontalFrames = horizontal.videoCount
        segment.verticalFrames = vertical.videoCount
        if let origin { segment.duration = CMTimeSubtract(finish, origin).seconds }
        _ = try writeAudio(final: false)
        onCommit?()
    }

    var onCommit: (() -> Void)?

    // Offline Core Image path retained for synthetic regression fixtures.
    func receiveVideo(_ frame: PreviewFrame, at pts: CMTime, duration: CMTime) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !draining, !closing, !channels.videoFailed else { return }
        guard pts.isNumeric else { segment.rejectedPairs += 1; return }
        // Stabilization can delay delivery of video relative to the microphone.
        // Never start a file with pictures preceding the first available sound.
        guard pts.epoch == firstAudioPTS.epoch else {
            throw RecordingError.interruption("A câmara e o microfone usam relógios diferentes.")
        }
        if window.origin == nil && pts < firstAudioPTS { return }
        let nominal = CMTime(value: 1, timescale: CMTimeScale(profile.fps))
        let step = duration.isNumeric && duration > .zero && duration.seconds < 0.25 ? duration : nominal
        let finish = CMTimeAdd(pts, step)
        guard finish.isNumeric else { throw RecordingError.interruption("Tempo de imagem inválido.") }
        switch window.admission(pts: pts, finish: finish, epoch: pts.epoch) {
        case .stale: segment.rejectedPairs += 1; return
        case .discontinuity: throw RecordingError.interruption("O relógio da câmara mudou.")
        case .accept: break
        }
        if origin == nil {
            try horizontal.start(at: pts)
            try vertical.start(at: pts)
        }
        do {
            let committed = try channels.submit(at: pts) { side, buffer in
                renderer.renderVideo(frame[side], into: buffer)
            }
            guard committed else {
                try rejectBeforeAppend()
                return
            }
        } catch {
            if channels.asymmetricVideo { segment.note("Só o vídeo horizontal aceitou a última imagem.") }
            throw error
        }
        if let lastVideoPTS = window.last, CMTimeSubtract(pts, lastVideoPTS).seconds > 1.5 / Double(profile.fps) {
            segment.discontinuity = true
        }
        window.confirm(pts: pts, finish: finish, epoch: pts.epoch)
        segment.pairs += 1
        if let origin { segment.duration = CMTimeSubtract(finish, origin).seconds }
        if segment.pairs == 1 {
            segment.scaledSide = frame.framing.enlargedSide
            let source = frame.framing.horizontal.source
            segment.actualSource = "\(Int(source.width)) × \(Int(source.height))"
        }
        do { _ = try writeAudio(final: false) }
        catch {
            audioFailed = true
            segment.note(error.localizedDescription)
            throw error
        }
    }

    private func rejectBeforeAppend() throws {
        guard hasVideo else {
            if metrics.pendingLimit > 0 { throw RecordingError.capacity("A fila de compressão encheu antes do primeiro par.") }
            if metrics.bufferLimitH + metrics.bufferLimitV > 0 {
                throw RecordingError.capacity("Os buffers de imagem esgotaram antes do primeiro par.")
            }
            throw RecordingError.capacity("Os dois gravadores não ficaram prontos.")
        }
        segment.droppedByEncoder = (segment.droppedByEncoder ?? 0) + 1
        segment.rejectedPairs += 1
    }

    private func writeAudio(final: Bool) throws -> Bool {
        guard let origin, let end else { return false }
        let targets = channels
        let filter = voice
        let drained = try audio.drain(from: audioFloor ?? origin, through: end, final: final,
                                      ready: targets.readyForAudio) { sample in
            let packet = try filter?.apply(sample) ?? sample
            try targets.distribute(packet)
        }
        segment.soundPackets = min(horizontal.audioCount, vertical.audioCount)
        return drained
    }

    /// The stop command is queued behind previously admitted video. No new
    /// frames enter after this point. Let late audio reach the last frame.
    func finish(reason: String?, problem: String?, completion: @escaping (Segment) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        if finished { completion(segment); return }
        waiting.append(completion)
        guard !draining else { return }
        draining = true
        segment.reason = reason
        if let problem { segment.note(problem) }
        awaitMetal(until: .now() + .seconds(2))
    }

    private func awaitMetal(until deadline: DispatchTime) {
        if !gpuIdle && DispatchTime.now() < deadline {
            queue.asyncAfter(deadline: .now() + .milliseconds(5)) { [self] in awaitMetal(until: deadline) }
            return
        }
        if !flushing {
            flushing = true
            horizontal.encoder?.flush()
            vertical.encoder?.flush()
        }
        if !encoded.isEmpty && DispatchTime.now() < deadline {
            queue.asyncAfter(deadline: .now() + .milliseconds(5)) { [self] in awaitMetal(until: deadline) }
            return
        }
        if !gpuIdle || !encoded.isEmpty {
            startup.cancel()
            liveFailed = true
            encoded.removeAll()
            segment.note("Não foi possível concluir os últimos fotogramas a tempo.")
        }
        segment.encoding = metrics
        drainAudio(until: .now() + .milliseconds(350))
    }

    private func drainAudio(until deadline: DispatchTime) {
        if let end, let origin, !audioFailed {
            do {
                let ready = try writeAudio(final: true)
                if (!ready || !audio.hasReached(end)) && DispatchTime.now() < deadline {
                    queue.asyncAfter(deadline: .now() + .milliseconds(10)) { [self] in
                        drainAudio(until: deadline)
                    }
                    return
                }
                let tolerance = 1.0 / Double(profile.minimumFPS)
                if let first = audio.firstWritten, let last = audio.writtenUntil {
                    if CMTimeSubtract(first, origin).seconds > tolerance ||
                        CMTimeSubtract(end, last).seconds > tolerance || !ready {
                        segment.note("O som não cobre todo o intervalo gravado.")
                    }
                } else { segment.note("Sem som confirmado.") }
            } catch { segment.note(error.localizedDescription) }
        }
        segment.audioGaps = audio.discontinuities
        if audio.discontinuities > 0 { segment.note("Foram detetadas interrupções no som.") }
        if !hasVideo { segment.note("Não foi possível gravar o primeiro par de imagens.") }
        if horizontal.audioCount != vertical.audioCount { segment.note("Os dois destinos receberam áudio diferente.") }
        // Compressed and drained frames are appended after the last pair confirmation.
        // The receipt must match what each file actually holds.
        segment.horizontalFrames = horizontal.videoCount
        segment.verticalFrames = vertical.videoCount
        closing = true
        let group = DispatchGroup()
        for channel in [horizontal, vertical] {
            group.enter()
            channel.finish(at: end) { [self] failure in
                queue.async { [self] in
                    if let failure { segment.note(failure.localizedDescription) }
                    else { segment.written.append(channel.side) }
                    group.leave()
                }
            }
        }
        group.notify(queue: queue) { [self] in
            finished = true
            let callbacks = waiting
            waiting.removeAll()
            for callback in callbacks { callback(segment) }
        }
    }
}
