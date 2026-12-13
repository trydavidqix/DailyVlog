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
    private var window = PairWindow<CMTime>()
    private var origin: CMTime? { startPTS ?? window.origin }
    private var end: CMTime? { window.end }
    private var audioFailed = false
    private var closing = false
    private var finished = false
    private var waiting: [(Segment) -> Void] = []
    private(set) var segment: Segment
    private(set) var draining = false

    init(key: SegmentKey, directory: URL, profile: CaptureProfile,
         firstAudio: CMSampleBuffer, renderer: ImageRenderer, queue: DispatchQueue,
         live: Bool = false, cameraMode: String? = nil, onFailure: ((Error) -> Void)? = nil) throws {
        self.onFailure = onFailure
        self.renderer = renderer
        self.queue = queue
        self.profile = profile
        firstAudioPTS = CMSampleBufferGetPresentationTimeStamp(firstAudio)
        segment = Segment(id: key, created: Date(), profile: profile)
        segment.cameraMode = cameraMode
        let format = try MicrophoneFormat(firstAudio)
        var audio = AudioPipeline(format: format)
        try audio.enqueue(firstAudio)
        self.audio = audio
        let first = try MovieChannel(url: directory.appendingPathComponent(key.videoName(.horizontal)),
                                     side: .horizontal, profile: profile, microphone: format, planar: live)
        do {
            let second = try MovieChannel(url: directory.appendingPathComponent(key.videoName(.vertical)),
                                          side: .vertical, profile: profile, microphone: format, planar: live)
            channels = ChannelPair(horizontal: first, vertical: second)
        } catch {
            first.cancelIfEmpty()
            throw error
        }
    }

    var hasVideo: Bool { segment.pairs > 0 }
    var hasAudio: Bool { audio.writtenUntil != nil }

    func cameraDrop(discontinuity: Bool) {
        guard !draining, hasVideo else { return }
        segment.cameraLosses += 1
        segment.discontinuity = segment.discontinuity || discontinuity
    }

    func receiveAudio(_ packet: CMSampleBuffer) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !closing, !audioFailed, !liveFailed else { return }
        if draining && inFlight == 0 {
            guard let end, !audio.hasReached(end) else { return }
        }
        do {
            try audio.enqueue(packet)
            if !draining { _ = try writeAudio(final: false) }
        } catch {
            audioFailed = true
            segment.note(error.localizedDescription)
            throw error
        }
    }

    private struct ScheduledFrame {
        let sequence: Int
        let primaryPTS: CMTime
        let finish: CMTime
        let images: [(MovieChannel, CVPixelBuffer, CMTime)]
    }

    private var submitted = 0
    private var completed = 0
    private var inFlight: Int { submitted - completed }
    private var completedFrames: [Int: (ScheduledFrame, Bool)] = [:]
    private var startPTS: CMTime?
    private var cadenceStart: CMTime?
    private var previousTick: Int64?
    private var previousSecondaryPTS: CMTime?
    private var liveFailed = false
    private let onFailure: ((Error) -> Void)?

    /// Admission runs on the sample queue. GPU work completes asynchronously, so
    /// a slow encoder cannot leave hundreds of microphone or image buffers queued.
    func receiveSensors(_ pair: SensorPair) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !draining, !closing, !liveFailed else { return }
        guard let planes = renderer.planes else { throw RecordingError.capacity("Metal indisponível.") }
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
        let tick = CMTimeConvertScale(CMTimeSubtract(pts, cadenceStart ?? pts),
                                      timescale: CMTimeScale(profile.fps), method: .roundHalfAwayFromZero).value
        if let previousTick {
            guard tick > previousTick else { segment.rejectedPairs += 1; return }
            if tick > previousTick + 1 {
                segment.discontinuity = true
                segment.sourceGaps = (segment.sourceGaps ?? 0) + Int(tick - previousTick - 1)
            }
        }
        if startPTS == nil {
            try horizontal.start(at: earliest)
            try vertical.start(at: earliest)
            startPTS = earliest
            cadenceStart = pts
            segment.actualSource = [pair.first, pair.second].compactMap { $0 }.map {
                "\(Int($0.size.width)) × \(Int($0.size.height))"
            }.joined(separator: " + ")
            for side in VideoSide.allCases {
                let frame = pair[side]
                let geometry = try Framing(sensor: frame.size, rotation: frame.rotation, profile: profile)
                if geometry[side].upscales { segment.scaledSide = side }
            }
        }
        previousTick = tick
        previousSecondaryPTS = otherPTS
        guard inFlight < 3 else {
            segment.droppedByGPU = (segment.droppedByGPU ?? 0) + 1
            segment.rejectedPairs += 1
            return
        }

        var images: [(MovieChannel, CVPixelBuffer, CMTime)] = []
        var work: [(SensorFrame, CVPixelBuffer)] = []
        for channel in [horizontal, vertical] {
            let side = channel.side
            let gate = FrameCadence(sourceRate: profile.fps, targetRate: profile[side].fps)
            guard gate.accepts(tick) else { continue }
            let source = pair[side]
            let target = side.size(for: profile)
            // Direct hand-off for an unmodified native landscape plane. Otherwise
            // use the writer's pool and a single pass per Y / CbCr plane.
            let native = source.rotation == .up && source.size == target
                && CVPixelBufferGetPixelFormatType(source.pixel) == MovieChannel.pixelType(for: profile)
            if native {
                if profile.log && !PlaneRenderer.hasLog(source.pixel) {
                    throw RecordingError.camera("O sinal Apple Log não foi confirmado pela câmara.")
                }
                guard try channel.readyForVideo() else { return try rejectBeforeAppend() }
                images.append((channel, source.pixel, source.pts))
            } else {
                guard let surface = try channel.reserve() else { return try rejectBeforeAppend() }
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
            try planes.submit(work, log: profile.log) { [weak self] success in
                self?.queue.async { [weak self] in self?.complete(frame, success: success) }
            }
            submitted += 1
        }
    }

    private func complete(_ frame: ScheduledFrame, success: Bool) {
        guard !closing, !finished else { return }
        completedFrames[frame.sequence] = (frame, success)
        while let (pending, ok) = completedFrames.removeValue(forKey: completed) {
            completed += 1
            guard !liveFailed else { continue }
            do {
                guard ok else { throw RecordingError.capacity("Metal falhou ao concluir um fotograma.") }
                guard try pending.images.allSatisfy({ try $0.0.readyForVideo() }) else {
                    try rejectBeforeAppend()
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
                if let previous = window.last, CMTimeSubtract(pending.primaryPTS, previous).seconds > 1.5 / Double(profile.fps) {
                    segment.discontinuity = true
                }
                window.confirm(pts: pending.primaryPTS, finish: pending.finish, epoch: pending.primaryPTS.epoch)
                segment.pairs += 1
                segment.horizontalFrames = horizontal.videoCount
                segment.verticalFrames = vertical.videoCount
                if let origin { segment.duration = CMTimeSubtract(pending.finish, origin).seconds }
                _ = try writeAudio(final: false)
                onCommit?()
            } catch {
                liveFailed = true
                segment.note(error.localizedDescription)
                if !draining { onFailure?(error) }
            }
        }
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
        guard hasVideo else { throw RecordingError.capacity("Os dois codificadores não ficaram prontos.") }
        segment.droppedByEncoder = (segment.droppedByEncoder ?? 0) + 1
        segment.rejectedPairs += 1
    }

    private func writeAudio(final: Bool) throws -> Bool {
        guard let origin, let end else { return false }
        let drained = try audio.drain(from: origin, through: end, final: final,
                                      ready: channels.readyForAudio, write: channels.distribute)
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
        if inFlight > 0 && DispatchTime.now() < deadline {
            queue.asyncAfter(deadline: .now() + .milliseconds(5)) { [self] in awaitMetal(until: deadline) }
            return
        }
        if inFlight > 0 {
            liveFailed = true
            segment.note("Não foi possível concluir os últimos fotogramas a tempo.")
        }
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
        if audio.discontinuities > 0 { segment.note("Foram detetadas interrupções no som.") }
        if !hasVideo { segment.note("Não foi possível gravar o primeiro par de imagens.") }
        if horizontal.audioCount != vertical.audioCount { segment.note("Os dois destinos receberam áudio diferente.") }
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
