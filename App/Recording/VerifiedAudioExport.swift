import AVFoundation
import AudioToolbox
import CryptoKit

/// Offline only. One verified AAC stream per part, reused for both framings.
/// The caller owns the review folder. Never write into a source file.
enum VerifiedAudioExport {
    private static let invalid = RecordingError.audio(
        "Não foi possível verificar o som e a duração. Os originais continuam disponíveis.")
    private static let mismatch = RecordingError.audio(
        "As pistas de som não coincidem. Partilha os originais para preservar cada pista.")

    private struct Sound {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let range: CMTimeRange
        let rate: Int32
        let channels: Int
        let codec: FourCharCode

        init(_ url: URL) async throws {
            let source = AVURLAsset(url: url)
            let tracks = try await source.loadTracks(withMediaType: .audio)
            guard tracks.count == 1, let audio = tracks.first,
                  let description = try await audio.load(.formatDescriptions).first,
                  let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                  let hz = Int32(exactly: stream.mSampleRate), (8_000...192_000).contains(hz),
                  (1...2).contains(stream.mChannelsPerFrame) else { throw invalid }
            asset = source
            track = audio
            rate = hz
            channels = Int(stream.mChannelsPerFrame)
            codec = stream.mFormatID
            range = try await audio.load(.timeRange)
            guard range.start.isNumeric, range.start >= .zero,
                  range.duration.isNumeric, range.duration > .zero else { throw invalid }
        }

        func matches(_ other: Sound, at start: CMTime) -> Bool {
            channels == other.channels && rate == other.rate &&
                AudioClock.sameSample(delta: (range.start - start).seconds, rate: rate) &&
                AudioClock.sameSample(delta: (range.duration - other.range.duration).seconds, rate: rate) &&
                AudioClock.sameSample(delta: (range.end - (start + other.range.duration)).seconds, rate: rate)
        }
    }

    private struct Scan {
        let peak: Float
        let frames: Int
        let digest: SHA256.Digest
        let landmarks: AudioLandmarks
    }

    /// The reader returns interleaved Float32. Keep only the presentation range,
    /// so AAC encoder priming and trailing padding cannot move a marker.
    private final class PCMReader {
        let sound: Sound
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        private var window: AudioPresentation
        var cursor: Int { window.cursor }
        var total: Int { window.total }

        init(_ sound: Sound) throws {
            let duration = CMTimeConvertScale(sound.range.duration, timescale: sound.rate,
                                              method: .roundHalfAwayFromZero)
            guard duration.isNumeric else { throw invalid }
            window = try AudioPresentation(total: Int(duration.value))
            self.sound = sound
            reader = try AVAssetReader(asset: sound.asset)
            output = AVAssetReaderTrackOutput(track: sound.track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw invalid }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? invalid }
        }

        deinit {
            if reader.status == .reading { reader.cancelReading() }
        }

        func next() throws -> (samples: [Float], format: CMFormatDescription)? {
            while let packet = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let pts = CMSampleBufferGetPresentationTimeStamp(packet)
                let offset = CMTimeConvertScale(pts - sound.range.start, timescale: sound.rate,
                                                method: .roundHalfAwayFromZero)
                guard let format = CMSampleBufferGetFormatDescription(packet),
                      let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                      stream.mFormatID == kAudioFormatLinearPCM, stream.mBitsPerChannel == 32,
                      stream.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                      stream.mFormatFlags & (kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsBigEndian) == 0,
                      stream.mChannelsPerFrame == UInt32(sound.channels),
                      stream.mSampleRate == Double(sound.rate), offset.isNumeric,
                      let block = CMSampleBufferGetDataBuffer(packet) else { throw invalid }
                let index = Int(offset.value)
                let count = CMSampleBufferGetNumSamples(packet)
                guard let slice = try window.accept(index: index, count: count) else { continue }
                var samples = [Float](repeating: 0, count: slice.count * sound.channels)
                let status = samples.withUnsafeMutableBytes { region in
                    CMBlockBufferCopyDataBytes(block, atOffset: slice.lowerBound * sound.channels * 4,
                                               dataLength: region.count, destination: region.baseAddress!)
                }
                guard status == noErr else { throw invalid }
                return (samples, format)
            }
            guard reader.status == .completed else { throw reader.error ?? invalid }
            try window.finish()
            return nil
        }
    }

    private static func scan(_ sound: Sound) throws -> Scan {
        try Task.checkCancellation()
        let reader = try PCMReader(sound)
        var landmarks = try AudioLandmarks(frames: reader.total, channels: sound.channels)
        var meter = try AudioPeak(channels: sound.channels)
        var hash = SHA256()
        while let block = try autoreleasepool(invoking: { try reader.next() }) {
            try meter.append(block.samples)
            try landmarks.append(block.samples)
            block.samples.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
        return try Scan(peak: meter.finish(), frames: meter.frames, digest: hash.finalize(), landmarks: landmarks)
    }

    /// Check the temporary pair before removal. Persist only the peak estimate.
    /// The second pass needs no interpolation once the PCM digests agree.
    static func calibrationPeak(_ first: URL, _ second: URL, cancelled: () -> Bool) async throws -> Float {
        let a = try await Sound(first)
        let b = try await Sound(second)
        guard a.codec == kAudioFormatLinearPCM, b.codec == a.codec,
              b.matches(a, at: a.range.start) else { throw mismatch }
        var meter = try AudioPeak(channels: a.channels)
        func digest(_ sound: Sound, measure: Bool) throws -> SHA256.Digest {
            let reader = try PCMReader(sound)
            var hash = SHA256()
            while let block = try autoreleasepool(invoking: { try reader.next() }) {
                if cancelled() { throw CancellationError() }
                if measure { try meter.append(block.samples) }
                block.samples.withUnsafeBytes { hash.update(bufferPointer: $0) }
            }
            return hash.finalize()
        }
        let reference = try digest(a, measure: true)
        guard try digest(b, measure: false) == reference else { throw mismatch }
        return try meter.finish()
    }

    /// New memory for the adjusted samples. Never mutate AVAssetReader's buffers.
    private static func adjusted(_ samples: [Float], format: CMFormatDescription, gain: Float,
                                 index: Int, sound: Sound) throws -> CMSampleBuffer {
        let bytes = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: bytes, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block) == noErr,
            let block else { throw invalid }
        let status = samples.map { $0 * gain }.withUnsafeBytes { region in
            CMBlockBufferReplaceDataBytes(with: region.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: bytes)
        }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: sound.rate),
            presentationTimeStamp: CMTime(value: Int64(index), timescale: sound.rate), decodeTimeStamp: .invalid)
        var stride = sound.channels * 4
        var result: CMSampleBuffer?
        guard status == noErr, CMSampleBufferCreateReady(allocator: kCFAllocatorDefault,
            dataBuffer: block, formatDescription: format, sampleCount: samples.count / sound.channels,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &stride, sampleBufferOut: &result) == noErr, let result else { throw invalid }
        return result
    }

    private static func encode(_ source: Sound, gain: Float, to url: URL) async throws {
        // Keep AAC in the delivery container. M4A → MOV passthrough on
        // macOS 15 shortened the track by 2,112 samples at 48 kHz.
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Double(source.rate),
            AVNumberOfChannelsKey: source.channels,
            AVEncoderBitRateKey: min(160_000, Int(source.rate) * 4) * source.channels
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .audio) else {
            throw RecordingError.audio("O codificador AAC não aceita esta frequência. Partilha o original.")
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        guard writer.canAdd(input) else { throw invalid }
        writer.add(input)
        writer.movieTimeScale = source.rate
        guard writer.startWriting() else { throw writer.error ?? invalid }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        let reader = try PCMReader(source)
        while true {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw writer.error ?? invalid }
                try await Task.sleep(for: .milliseconds(5))
            }
            let appended = try autoreleasepool { () throws -> Bool in
                let index = reader.cursor
                guard let block = try reader.next() else { return false }
                let packet = try adjusted(block.samples, format: block.format, gain: gain, index: index, sound: source)
                guard input.append(packet) else { throw writer.error ?? invalid }
                return true
            }
            if !appended { break }
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(reader.cursor), timescale: source.rate))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? invalid }
    }

    private static func verified(_ source: Sound, reference: Scan, folder: URL) async throws -> (Sound, Scan) {
        var policy = try AudioHeadroom(peak: reference.peak)
        while true {
            try Task.checkCancellation()
            let url = folder.appendingPathComponent("audio-\(policy.attempt).mov")
            try await encode(source, gain: policy.gain, to: url)
            let candidate = try await Sound(url)
            guard candidate.codec == kAudioFormatMPEG4AAC, candidate.matches(source, at: .zero) else { throw invalid }
            let check = try scan(candidate)
            guard check.frames == reference.frames, check.peak > 0 || reference.peak == 0 else { throw invalid }
            if try policy.accept(decodedPeak: check.peak) {
                guard try reference.landmarks.detectedShift(in: check.landmarks) == nil else {
                    throw RecordingError.audio("Foi detetado um desvio no AAC. Partilha o som original.")
                }
                return (candidate, check)
            }
            try FileManager.default.removeItem(at: url)
        }
    }

    /// The pre-iOS 18 export API needs an explicit cancellation request.
    static func writeCopy(_ session: AVAssetExportSession, to output: URL) async throws {
        try Task.checkCancellation()
        if #available(iOS 18, macOS 15, *) {
            try await session.export(to: output, as: .mov)
        } else {
            session.outputURL = output
            session.outputFileType = .mov
            await withTaskCancellationHandler {
                await session.export()
            } onCancel: {
                session.cancelExport()
            }
            guard session.status == .completed else { throw session.error ?? invalid }
        }
        try Task.checkCancellation()
    }

    private static func mux(_ source: Sound, audio: Sound, checked: Scan, output: URL) async throws {
        let tracks = try await source.asset.loadTracks(withMediaType: .video)
        let composition = AVMutableComposition()
        guard tracks.count == 1, let video = tracks.first,
              let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw invalid }
        let range = try await video.load(.timeRange)
        picture.preferredTransform = try await video.load(.preferredTransform)
        try picture.insertTimeRange(range, of: video, at: range.start)
        try sound.insertTimeRange(audio.range, of: audio.track, at: source.range.start)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
        else { throw invalid }
        try await writeCopy(session, to: output)
        let result = try await Sound(output)
        guard result.codec == kAudioFormatMPEG4AAC, result.matches(source, at: source.range.start),
              let copied = try await result.asset.loadTracks(withMediaType: .video).first else { throw invalid }
        let copiedRange = try await copied.load(.timeRange)
        // Preserve the actual A/V offset at both edges, including any
        // nonzero start in a trimmed take, on the microphone sample grid.
        let startDelta = (result.range.start - copiedRange.start) - (source.range.start - range.start)
        let endDelta = (result.range.end - copiedRange.end) - (source.range.end - range.end)
        guard AudioClock.sameSample(delta: startDelta.seconds, rate: source.rate),
              AudioClock.sameSample(delta: endDelta.seconds, rate: source.rate) else { throw invalid }
        let final = try scan(result)
        guard final.frames == checked.frames, final.digest == checked.digest else { throw invalid }
    }

    static func export(_ urls: [URL], in destination: URL) async throws -> [URL] {
        try Task.checkCancellation()
        guard (1...2).contains(urls.count), let first = urls.first else { throw invalid }
        let fm = FileManager.default
        let folder = destination.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var complete = false
        defer { if !complete { try? fm.removeItem(at: folder) } }
        do {
            let source = try await Sound(first)
            guard source.codec == kAudioFormatLinearPCM else {
                throw RecordingError.audio("A verificação requer o original PCM. Escolhe Manter som original para esta gravação.")
            }
            let bytes = try urls.reduce(Int64(0)) { sum, url in
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw invalid }
                return sum + Int64(size)
            }
            let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            // Allow one temporary AAC stream plus two copies and a closing margin.
            let overhead = 100_000_000 + 150_000 * source.range.duration.seconds
            guard let available = free.volumeAvailableCapacityForImportantUsage,
                  Double(available) >= Double(bytes) * 1.02 + overhead else {
                throw RecordingError.storage("Espaço insuficiente para as cópias AAC. Partilha os originais.")
            }
            var sources = [source]
            let reference = try scan(source)
            for url in urls.dropFirst() {
                let other = try await Sound(url)
                guard other.codec == source.codec, other.matches(source, at: source.range.start),
                      try scan(other).digest == reference.digest else { throw mismatch }
                sources.append(other)
            }
            let (audio, checked) = try await verified(source, reference: reference, folder: folder)
            var outputs = [URL]()
            for original in sources {
                try Task.checkCancellation()
                let base = original.asset.url.deletingPathExtension().lastPathComponent
                let url = folder.appendingPathComponent(base + "_AAC.mov")
                try await mux(original, audio: audio, checked: checked, output: url)
                outputs.append(url)
            }
            try Task.checkCancellation()
            try fm.removeItem(at: audio.asset.url)
            complete = true
            return outputs
        } catch is AudioPresentation.Failure {
            throw RecordingError.audio("O som tem lacunas ou duração inesperada. Partilha os originais.")
        } catch is AudioHeadroom.Failure {
            throw RecordingError.audio("A margem de áudio não foi confirmada. Partilha os originais.")
        }
    }
}
