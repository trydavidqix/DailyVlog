// Compile with Core/AudioHeadroom.swift. Input is mono 48 kHz Float32 on stdin.
// Each invocation replays the prior measured peaks to reconstruct the retry state.
import Foundation

@main
struct TestAudioHeadroom {
    struct Result: Encodable {
        let frames: Int
        let peak: Float
        let peakDB: Double
        let gainDB: Double
        let accepted: Bool
    }

    /// Read one short reference followed by equal-length decoded controls.
    private static func checkAlignment(_ args: [String]) throws {
        guard args.count == 4, let channels = Int(args[2]), (1...2).contains(channels),
              let frames = Int(args[3]), (2560...192_000).contains(frames)
        else { throw AudioPresentation.Failure.invalid }
        let count = frames * channels
        let input = FileHandle.standardInput
        var source: AudioLandmarks?
        var shifts = [Int?]()
        while true {
            let bytes = input.readData(ofLength: count * 4)
            if bytes.isEmpty { break }
            guard bytes.count == count * 4 else { throw AudioPresentation.Failure.discontinuity }
            var block = [Float](repeating: 0, count: count)
            _ = block.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
            var landmarks = try AudioLandmarks(frames: frames, channels: channels)
            let step = (source == nil ? 1470 : 1024) * channels
            for i in stride(from: 0, to: count, by: step) {
                try landmarks.append(Array(block[i..<min(i + step, count)]))
            }
            if let source {
                shifts.append(try source.detectedShift(in: landmarks))
            } else {
                source = landmarks
            }
        }
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(shifts))
    }

    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "--alignment" {
            try checkAlignment(CommandLine.arguments)
            return
        }
        let previous = try CommandLine.arguments.dropFirst().map { value -> Float in
            guard let peak = Float(value) else { throw AudioHeadroom.Failure.invalidPeak }
            return peak
        }
        var meter = try AudioPeak(channels: 1)
        let input = FileHandle.standardInput
        while true {
            let bytes = input.readData(ofLength: 65_536)
            if bytes.isEmpty { break }
            guard bytes.count % 4 == 0 else { throw AudioHeadroom.Failure.invalidPeak }
            var block = [Float](repeating: 0, count: bytes.count / 4)
            _ = block.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
            try meter.append(block)
        }
        let peak = try meter.finish()
        var policy = try AudioHeadroom(peak: previous.first ?? peak)
        for value in previous.dropFirst() {
            if try policy.accept(decodedPeak: value) { throw AudioHeadroom.Failure.invalidPeak }
        }
        let ok = previous.isEmpty ? false : try policy.accept(decodedPeak: peak)
        let result = Result(frames: meter.frames, peak: peak, peakDB: 20 * log10(Double(max(peak, 1e-12))),
                            gainDB: policy.gainDB, accepted: ok)
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(result))
    }
}
