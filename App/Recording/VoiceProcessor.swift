import AVFoundation
import AudioToolbox

/// Never write to the session's shared buffers. Preserve count, channel layout
/// and clock. The same conditioned sample is sent to both destinations.
final class VoiceProcessor {
    private let format: MicrophoneFormat
    private let audioFormat: AVAudioFormat
    private var filter: VoiceFilter

    private func conditioned(_ left: Float, _ right: Float) -> SIMD2<Float> {
        VoiceFilter.protect(filter.process(left, right))
    }

    init(_ format: MicrophoneFormat) throws {
        guard let description = CMAudioFormatDescriptionGetStreamBasicDescription(format.source),
              let pcm = AVAudioFormat(streamDescription: description),
              pcm.commonFormat == .pcmFormatFloat32 || pcm.commonFormat == .pcmFormatInt16,
              description.pointee.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else {
            throw RecordingError.audio("O microfone requer áudio original. Desativa o realce de voz.")
        }
        self.format = format
        audioFormat = pcm
        filter = VoiceFilter(sampleRate: Double(format.sampleRate))
    }

    func apply(_ original: CMSampleBuffer) throws -> CMSampleBuffer {
        let count = CMSampleBufferGetNumSamples(original)
        guard count > 0, count <= format.sampleRate,
              let pcm = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(count)) else {
            throw RecordingError.audio("Pacote de voz inválido.")
        }
        pcm.frameLength = AVAudioFrameCount(count)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(original, at: 0, frameCount: Int32(count),
            into: pcm.mutableAudioBufferList) == noErr else {
            throw RecordingError.audio("Falhou a cópia do microfone.")
        }
        let stereo = format.channels == 2
        let stride = format.isInterleaved ? format.channels : 1
        if let channels = pcm.floatChannelData {
            for i in 0..<count {
                let j = i * stride
                let sample = conditioned(channels[0][j], stereo ? channels[1][j] : 0)
                channels[0][j] = sample.x
                if stereo { channels[1][j] = sample.y }
            }
        } else if let channels = pcm.int16ChannelData {
            for i in 0..<count {
                let j = i * stride
                let sample = conditioned(Float(channels[0][j]) / 32768,
                                            stereo ? Float(channels[1][j]) / 32768 : 0)
                channels[0][j] = Int16(clamping: Int(sample.x * 32768))
                if stereo { channels[1][j] = Int16(clamping: Int(sample.y * 32768)) }
            }
        } else { throw RecordingError.audio("Formato PCM incompatível com o filtro de voz.") }

        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: format.sampleRate),
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(original), decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
              makeDataReadyCallback: nil, refcon: nil, formatDescription: format.source, sampleCount: count,
              sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0,
              sampleSizeArray: nil, sampleBufferOut: &copy) == noErr, let copy,
              CMSampleBufferSetDataBufferFromAudioBufferList(copy, blockBufferAllocator: kCFAllocatorDefault,
                  blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList) == noErr,
              CMSampleBufferSetDataReady(copy) == noErr else {
            throw RecordingError.audio("Falhou a preparação da voz.")
        }
        return copy
    }
}
