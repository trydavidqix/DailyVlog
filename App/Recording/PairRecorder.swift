// Based on HorizonCamera.MovieRecorder and DualCam-Studio.RecordingCoordinator.
// CoachNow/NextLevel's timestamp gate is extended to a common exclusive end.
// MIT notices and upstream revisions are included in ThirdPartyNotices.txt.
import AVFoundation
import CoreImage

/// One serial queue for camera delivery, audio admission, pair ordering and
/// finish callbacks. A synchronous render bounds the number of source frames.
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
    private var origin: CMTime? { window.origin }
    private var end: CMTime? { window.end }
    private var audioFailed = false
    private var closing = false
    private var finished = false
    private var waiting: [(Segment) -> Void] = []
    private(set) var segment: Segment
    private(set) var draining = false

    init(key: SegmentKey, directory: URL, profile: CaptureProfile,
         firstAudio: CMSampleBuffer, renderer: ImageRenderer, queue: DispatchQueue) throws {
        self.renderer = renderer
        self.queue = queue
        self.profile = profile
        firstAudioPTS = CMSampleBufferGetPresentationTimeStamp(firstAudio)
        segment = Segment(id: key, created: Date(), profile: profile)
        let format = try MicrophoneFormat(firstAudio)
        var audio = AudioPipeline(format: format)
        try audio.enqueue(firstAudio)
        self.audio = audio
        let first = try MovieChannel(url: directory.appendingPathComponent(key.videoName(.horizontal)),
                                     side: .horizontal, profile: profile, microphone: format)
        do {
            let second = try MovieChannel(url: directory.appendingPathComponent(key.videoName(.vertical)),
                                          side: .vertical, profile: profile, microphone: format)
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
        guard !closing, !audioFailed else { return }
        if draining {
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
                let tolerance = 1.0 / Double(profile.fps)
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
