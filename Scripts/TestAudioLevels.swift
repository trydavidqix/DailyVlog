// Standalone offline control. Compile with Core/VoiceFilter.swift and SyncProbeTests.swift.
// Binary input/output is 48 kHz mono or interleaved stereo Float32 PCM on a little-endian host.
import Foundation

/// Experimental controls for offline AAC comparisons. No product target uses them.
private struct PeakExperiment {
    var gain: Float = 1
    let attack = Float(1 - exp(-1 / (48_000.0 * 0.001)))
    let release = Float(1 - exp(-1 / (48_000.0 * 0.100)))

    mutating func process(_ pair: SIMD2<Float>, mode: String) throws -> SIMD2<Float> {
        switch mode {
        case "current": return VoiceFilter.protect(pair)
        case "fixed": return VoiceFilter.protect(pair) * 0.7079458 // -3 dB
        case "linear": return pair * 0.5
        case "transient":
            // Cap an isolated spike without ducking the next syllable for 100 ms.
            // Sustained peaks progressively engage a shared gain, with no delay.
            let peak = max(abs(pair.x), abs(pair.y))
            let ceiling: Float = 0.5 / max(0.5, peak)
            gain += (ceiling - gain) * (ceiling < gain ? attack : release)
            return pair * min(ceiling, gain)
        case "linked", "linked45":
            let limit: Float = mode == "linked" ? 0.5 : 0.45
            let peak = max(abs(pair.x), abs(pair.y))
            // Immediate stereo-linked attack and 100 ms exponential recovery.
            let ceiling = limit / max(limit, peak)
            gain = min(ceiling, gain + release * (1 - gain))
            return pair * gain
        default: throw TestAudioLevels.Failure.invalidPCM
        }
    }
}

@main
enum TestAudioLevels {
    static let count = 66 * SyncProbe.rate

    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 4, args[1] == "filter", let channels = Int(args[3]), (1...2).contains(channels) {
            let bytes = FileHandle.standardInput.readDataToEndOfFile()
            guard !bytes.isEmpty, bytes.count.isMultiple(of: channels * 4) else { throw Failure.invalidPCM }
            var pcm = [Float](repeating: 0, count: bytes.count / 4)
            _ = pcm.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
            guard pcm.allSatisfy(\.isFinite) else { throw Failure.invalidPCM }
            var filter = PeakExperiment()
            for i in stride(from: 0, to: pcm.count, by: channels) {
                let input = SIMD2<Float>(pcm[i], channels == 2 ? pcm[i + 1] : 0)
                let output = try filter.process(input, mode: args[2])
                pcm[i] = output.x
                if channels == 2 { pcm[i + 1] = output.y }
            }
            pcm.withUnsafeBytes { FileHandle.standardOutput.write(Data($0)) }
        } else if args.count == 4, args[1] == "emit", let gain = Int(args[2]),
           (1...6).contains(gain), ["off", "on"].contains(args[3]) {
            var filter = VoiceFilter(sampleRate: Double(SyncProbe.rate))
            let enhance = args[3] == "on"
            var pcm = [Float]()
            pcm.reserveCapacity(count)
            for i in 0..<count {
                let x = Float(gain) * SyncProbe.sample(i)
                let input = enhance ? filter.process(x, x) : SIMD2<Float>(x, x)
                pcm.append(VoiceFilter.protect(input).x)
            }
            pcm.withUnsafeBytes { FileHandle.standardOutput.write(Data($0)) }
        } else if args.count == 2, args[1] == "measure" {
            let bytes = FileHandle.standardInput.readDataToEndOfFile()
            guard bytes.count == count * MemoryLayout<Float>.size else {
                throw Failure.unexpectedSampleCount
            }
            var pcm = [Float](repeating: 0, count: count)
            _ = pcm.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
            guard pcm.allSatisfy(\.isFinite) else { throw Failure.invalidPCM }
            var offsets = [Int]()
            for tick in 0..<1980 {
                guard let offset = SyncProbe.lag(in: pcm, at: 800 + tick * 1600) else {
                    throw Failure.missingMarker(tick)
                }
                offsets.append(offset)
            }
            let over = pcm.reduce(0) { $0 + (abs($1) >= 1 ? 1 : 0) }
            let peak = pcm.reduce(Float.zero) { max($0, abs($1)) }
            let low = offsets.min() ?? 0, high = offsets.max() ?? 0
            print("pcm=\(count) peak=\(peak) over=\(over) lag=\(low)...\(high)")
            guard max(abs(low), abs(high), high - low) <= SyncProbe.tolerance else {
                throw Failure.sync
            }
        } else {
            throw Failure.expectedEmitGainOffOrOnOrMeasure
        }
    }

    enum Failure: Error {
        case unexpectedSampleCount, invalidPCM, missingMarker(Int), sync, expectedEmitGainOffOrOnOrMeasure
    }
}
