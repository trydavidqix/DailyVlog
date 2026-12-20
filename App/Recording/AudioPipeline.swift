// Audio configuration adapted from Andrewmika/NextLevel 5ef6e5b2aa (MIT).
// Bounded sample admission extends CoachNow/NextLevel d99d10d724 (MIT).
import AVFoundation
import AudioToolbox

struct MicrophoneFormat {
    let source: CMFormatDescription
    let sampleRate: Int32
    let channels: Int
    let isInterleaved: Bool
    private let bits: Int
    private let floating: Bool

    init(_ packet: CMSampleBuffer) throws {
        guard let format = CMSampleBufferGetFormatDescription(packet),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM,
              let rate = Int32(exactly: asbd.mSampleRate), rate >= 8000, rate <= 192000,
              (1...2).contains(asbd.mChannelsPerFrame) else {
            throw RecordingError.audio("Escolhe um microfone PCM mono ou estéreo.")
        }
        bits = Int(asbd.mBitsPerChannel)
        floating = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard floating ? bits == 32 : [16, 24, 32].contains(bits) else {
            throw RecordingError.audio("Precisão de microfone não suportada para gravação PCM.")
        }
        source = format
        sampleRate = rate
        channels = Int(asbd.mChannelsPerFrame)
        isInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
    }

    /// MOV keeps the microphone rate and precision. Only the channel packing changes.
    var settings: [String: Any] {
        return [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: bits,
            AVLinearPCMIsFloatKey: floating,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }
}

/// One bounded queue serves both movies. Original (absolute) timestamps are
/// passed through to both writers. Only the two edge packets may be shortened.
struct AudioPipeline {
    let format: MicrophoneFormat
    private var packets: [CMSampleBuffer] = []
    private var lastPacketStart: CMTime?
    private var lastPacketEnd: CMTime?
    private(set) var firstWritten: CMTime?
    private(set) var writtenUntil: CMTime?
    private(set) var discontinuities = 0

    init(format: MicrophoneFormat) { self.format = format }

    /// Cut at a sample boundary while keeping the first/last written times
    /// and counters across all parts of one take.
    mutating func beginNewInterval() {
        packets.removeAll(keepingCapacity: true)
        lastPacketStart = nil
        lastPacketEnd = nil
    }

    /// A zeroed copy of a PCM packet at a new time. Timelapse takes carry silence,
    /// so the writers still receive continuous PCM that covers every frame.
    static func silent(like packet: CMSampleBuffer, at time: CMTime) throws -> CMSampleBuffer {
        let failure = RecordingError.audio("Não foi possível preparar o som do timelapse.")
        guard let format = CMSampleBufferGetFormatDescription(packet),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mBytesPerFrame > 0, time.isNumeric else { throw failure }
        let frames = CMSampleBufferGetNumSamples(packet)
        guard frames > 0 else { throw failure }
        let planes = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? Int(asbd.mChannelsPerFrame) : 1
        let length = frames * Int(asbd.mBytesPerFrame) * planes
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                  blockLength: length, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                  offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag,
                  blockBufferOut: &block) == kCMBlockBufferNoErr, let block,
              CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0,
                                         dataLength: length) == kCMBlockBufferNoErr else { throw failure }
        var result: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault,
                  dataBuffer: block, formatDescription: format, sampleCount: frames,
                  presentationTimeStamp: time, packetDescriptions: nil,
                  sampleBufferOut: &result) == noErr, let result else { throw failure }
        return result
    }

    static func shifted(_ packet: CMSampleBuffer, by offset: CMTime) throws -> CMSampleBuffer {
        if offset == .zero { return packet }
        var timing = CMSampleTimingInfo()
        var entries = 0
        guard CMSampleBufferGetSampleTimingInfoArray(packet, entryCount: 1,
            arrayToFill: &timing, entriesNeededOut: &entries) == noErr, entries == 1,
            timing.presentationTimeStamp.isNumeric, offset.isNumeric else {
            throw RecordingError.audio("O microfone mudou de relógio durante a pausa.")
        }
        timing.presentationTimeStamp = CMTimeSubtract(timing.presentationTimeStamp, offset)
        if timing.decodeTimeStamp.isNumeric { timing.decodeTimeStamp = CMTimeSubtract(timing.decodeTimeStamp, offset) }
        var result: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault,
            sampleBuffer: packet, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleBufferOut: &result) == noErr, let result else {
            throw RecordingError.audio("Não foi possível retomar o áudio em sincronia.")
        }
        return result
    }

    private func end(of packet: CMSampleBuffer) -> CMTime {
        let amount = CMTime(value: Int64(CMSampleBufferGetNumSamples(packet)), timescale: format.sampleRate)
        return CMTimeAdd(CMSampleBufferGetPresentationTimeStamp(packet), amount)
    }

    mutating func enqueue(_ packet: CMSampleBuffer) throws {
        guard CMSampleBufferDataIsReady(packet), CMSampleBufferGetNumSamples(packet) > 0 else { return }
        guard let incoming = CMSampleBufferGetFormatDescription(packet),
              CMFormatDescriptionEqual(incoming, otherFormatDescription: format.source) else {
            throw RecordingError.audio("Mudou o formato do microfone. Inicia uma nova tomada.")
        }
        let start = CMSampleBufferGetPresentationTimeStamp(packet)
        guard start.isNumeric else { throw RecordingError.audio("O microfone enviou um tempo inválido.") }
        if let lastPacketStart, start.epoch != lastPacketStart.epoch || start <= lastPacketStart {
            throw RecordingError.audio("O microfone repetiu uma amostra ou mudou de relógio.")
        }
        if let lastPacketEnd {
            let gap = CMTimeSubtract(start, lastPacketEnd).seconds
            guard gap.isFinite, gap > -0.002 else {
                throw RecordingError.audio("O relógio do microfone recuou.")
            }
            if abs(gap) > 0.002 { discontinuities += 1 }
        }
        let finish = end(of: packet)
        if let oldest = packets.first,
           (packets.count >= 96 || CMTimeSubtract(finish, CMSampleBufferGetPresentationTimeStamp(oldest)).seconds > 0.75) {
            throw RecordingError.capacity("A fila de som atingiu o limite.")
        }
        packets.append(packet)
        lastPacketStart = start
        lastPacketEnd = finish
    }

    func hasReached(_ end: CMTime) -> Bool {
        guard let lastPacketEnd else { return false }
        return lastPacketEnd >= end
    }

    /// Retain the packet straddling a *moving* video watermark. Trimming that
    /// packet at every frame would lose samples at fractional frame rates.
    mutating func drain(from t0: CMTime, through watermark: CMTime, final: Bool,
                        ready: () throws -> Bool,
                        write: (CMSampleBuffer) throws -> Void) throws -> Bool {
        while let packet = packets.first {
            let start = CMSampleBufferGetPresentationTimeStamp(packet)
            guard start.epoch == t0.epoch, start.epoch == watermark.epoch else {
                throw RecordingError.audio("O relógio do som mudou durante a gravação.")
            }
            let finish = end(of: packet)
            let floor = max(t0, writtenUntil ?? t0)
            if finish <= floor { packets.removeFirst(); continue }
            if start >= watermark { break }
            if !final && finish > watermark { break }
            guard try ready() else { return false }
            if let trimmed = try slice(packet, start: floor, end: watermark) {
                try write(trimmed)
                if firstWritten == nil { firstWritten = CMSampleBufferGetPresentationTimeStamp(trimmed) }
                writtenUntil = end(of: trimmed)
            }
            packets.removeFirst()
        }
        return true
    }

    func slice(_ packet: CMSampleBuffer, start: CMTime, end: CMTime) throws -> CMSampleBuffer? {
        let pts = CMSampleBufferGetPresentationTimeStamp(packet)
        let count = CMSampleBufferGetNumSamples(packet)
        guard start.isNumeric, end.isNumeric, pts.isNumeric,
              pts.epoch == start.epoch, pts.epoch == end.epoch else {
            throw RecordingError.audio("O relógio de áudio mudou.")
        }
        func sampleIndex(_ time: CMTime, _ direction: CMTimeRoundingMethod) throws -> Int {
            let t = CMTimeConvertScale(CMTimeSubtract(time, pts), timescale: format.sampleRate, method: direction)
            guard t.isNumeric else { throw RecordingError.audio("Limite de áudio inválido.") }
            return min(count, max(0, Int(t.value)))
        }
        let lo = start <= pts ? 0 : try sampleIndex(start, .roundTowardPositiveInfinity)
        let hi = end >= self.end(of: packet) ? count : try sampleIndex(end, .roundTowardNegativeInfinity)
        guard lo < hi else { return nil }
        if lo == 0 && hi == count { return packet }

        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
        guard CMSampleBufferGetSampleTimingInfo(packet, at: lo, timingInfoOut: &timing) == noErr else {
            throw RecordingError.audio("Não foi possível localizar o início do som.")
        }
        var copy: CMSampleBuffer?
        if format.isInterleaved {
            let status = CMSampleBufferCopySampleBufferForRange(
                allocator: kCFAllocatorDefault, sampleBuffer: packet,
                sampleRange: CFRange(location: lo, length: hi - lo), sampleBufferOut: &copy
            )
            guard status == noErr else { throw RecordingError.audio("Não foi possível recortar o áudio.") }
        } else {
            // Core Media's range-copy function excludes non-interleaved PCM.
            let n = hi - lo
            guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format.source),
                  let audioFormat = AVAudioFormat(streamDescription: asbd),
                  let buffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(n)) else {
                throw RecordingError.audio("Memória insuficiente para o áudio.")
            }
            buffer.frameLength = AVAudioFrameCount(n)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(packet, at: Int32(lo), frameCount: Int32(n),
                                                               into: buffer.mutableAudioBufferList) == noErr,
                  CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
                                       makeDataReadyCallback: nil, refcon: nil, formatDescription: format.source,
                                       sampleCount: n, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                       sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &copy) == noErr,
                  let planar = copy,
                  CMSampleBufferSetDataBufferFromAudioBufferList(planar, blockBufferAllocator: kCFAllocatorDefault,
                      blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: buffer.audioBufferList) == noErr,
                  CMSampleBufferSetDataReady(planar) == noErr else {
                throw RecordingError.audio("Não foi possível copiar o áudio por canal.")
            }
        }
        guard let result = copy, CMSampleBufferGetPresentationTimeStamp(result) == timing.presentationTimeStamp else {
            throw RecordingError.audio("O recorte alterou a origem temporal do som.")
        }
        return result
    }
}

enum AudioMeter {
    /// Read microphone PCM in place. A bounded peak measurement handles both
    /// planar and interleaved buffers without retaining or modifying samples.
    static func decibels(_ packet: CMSampleBuffer) -> Float? {
        guard let description = CMSampleBufferGetFormatDescription(packet),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else { return nil }
        return try? packet.withAudioBufferList { buffers, _ -> Float? in
            var peak = Float.zero
            for buffer in buffers {
                guard let memory = buffer.mData else { continue }
                if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 && asbd.mBitsPerChannel == 32 {
                    let samples = memory.assumingMemoryBound(to: Float.self)
                    for index in 0..<min(4096, Int(buffer.mDataByteSize) / 4) {
                        peak = max(peak, abs(samples[index]))
                    }
                } else if asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 && asbd.mBitsPerChannel == 16 {
                    let samples = memory.assumingMemoryBound(to: Int16.self)
                    for index in 0..<min(4096, Int(buffer.mDataByteSize) / 2) {
                        peak = max(peak, abs(Float(samples[index])) / 32768)
                    }
                } else { return nil }
            }
            return 20 * log10(max(peak, 0.00001))
        }
    }
}
