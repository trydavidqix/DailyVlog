import Foundation

/// One non-positive gain for the entire take, shared across channels.
/// Always encode from the original, including after a failed verification.
struct AudioHeadroom {
    enum Failure: Error { case invalidPeak, exhausted }

    private(set) var gainDB: Double
    private(set) var attempt = 1
    var gain: Float { Float(pow(10, gainDB / 20)) }

    init(peak: Float) throws {
        gainDB = min(0, -1.2 - (try Self.decibels(peak)))
    }

    /// True only when the decoded candidate passes. False requests a fresh encode.
    mutating func accept(decodedPeak: Float) throws -> Bool {
        let level = try Self.decibels(decodedPeak)
        if level <= -1 { return true }
        guard attempt < 4 else { throw Failure.exhausted }
        attempt += 1
        gainDB += -1.4 - level
        return false
    }

    private static func decibels(_ peak: Float) throws -> Double {
        guard peak.isFinite, peak >= 0 else { throw Failure.invalidPeak }
        return 20 * log10(max(1e-12, Double(peak)))
    }
}

/// Four phases of a normalized windowed sinc. Keep history across packet
/// boundaries, including the last half-window at EOF. Experimental peak estimate.
struct AudioPeak {
    private static let taps: [SIMD4<Float>] = (0..<12).map { index in
        var result = SIMD4<Float>.zero
        for phase in 0..<4 {
            let x = Double(index - 5) - Double(phase) / 4
            let sinc = x == 0 ? 1 : sin(.pi * x) / (.pi * x)
            result[phase] = Float(sinc * (0.5 + 0.5 * cos(.pi * x / 6)))
        }
        return result
    }
    private static let scale = SIMD4<Float>(repeating: 1) / taps.reduce(.zero, +)

    private struct Channel {
        var history = SIMD16<Float>.zero
        var peak: Float = 0

        mutating func push(_ sample: Float) {
            var sum = SIMD4<Float>.zero
            for i in 0..<11 {
                history[i] = history[i + 1]
                sum += AudioPeak.taps[i] * history[i]
            }
            history[11] = sample
            sum += AudioPeak.taps[11] * sample
            let p = sum * AudioPeak.scale
            peak = max(peak, abs(sample), abs(p[1]), abs(p[2]), abs(p[3]))
        }
    }

    private var left = Channel()
    private var right = Channel()
    private(set) var frames = 0
    private let channels: Int

    init(channels: Int) throws {
        guard (1...2).contains(channels) else { throw AudioHeadroom.Failure.invalidPeak }
        self.channels = channels
    }

    mutating func append(_ samples: [Float]) throws {
        guard samples.count % channels == 0 else { throw AudioHeadroom.Failure.invalidPeak }
        for i in stride(from: 0, to: samples.count, by: channels) {
            guard samples[i].isFinite else { throw AudioHeadroom.Failure.invalidPeak }
            left.push(samples[i])
            if channels == 2 {
                guard samples[i + 1].isFinite else { throw AudioHeadroom.Failure.invalidPeak }
                right.push(samples[i + 1])
            }
        }
        frames += samples.count / channels
    }

    func finish() throws -> Float {
        guard frames > 0 else { throw AudioHeadroom.Failure.invalidPeak }
        var a = left, b = right
        for _ in 0..<6 {
            a.push(0)
            b.push(0)
        }
        return max(a.peak, b.peak)
    }
}

/// Keep only the presentation interval. Priming and padding can each span
/// multiple decoded packets. Never silently close gaps or duplicate samples.
struct AudioPresentation {
    enum Failure: Error { case invalid, discontinuity }

    let total: Int
    private(set) var cursor = 0

    init(total: Int) throws {
        guard total > 0 else { throw Failure.invalid }
        self.total = total
    }

    mutating func accept(index: Int, count: Int) throws -> Range<Int>? {
        guard count > 0 else { throw Failure.invalid }
        if index <= -count || index >= total { return nil }
        let lower = max(0, -index)
        guard index + lower == cursor else { throw Failure.discontinuity }
        let kept = min(count - lower, total - cursor)
        cursor += kept
        return lower..<(lower + kept)
    }

    func finish() throws {
        guard cursor == total else { throw Failure.discontinuity }
    }
}

/// A time rounded to a different track clock must still address the same PCM sample.
enum AudioClock {
    static func sameSample(delta: Double, rate: Int32) -> Bool {
        rate > 0 && abs(delta * Double(rate)) < 0.5
    }
}

/// Look for a definite change in content timing even when the AAC timestamps
/// were rewritten. Only three short windows per channel survive the scan.
struct AudioLandmarks {
    private static let radius = 1024
    private static let width = 512
    private let channels: Int
    private let total: Int
    private let starts: [Int]
    private var blocks: [[Float]]
    private var cursor = 0

    init(frames: Int, channels: Int) throws {
        guard frames > 0, (1...2).contains(channels) else { throw AudioPresentation.Failure.invalid }
        total = frames
        self.channels = channels
        let span = frames - (2 * Self.radius + Self.width)
        starts = span < 0 ? [] : Array(Set([0, span / 2, span])).sorted()
        blocks = Array(repeating: [], count: starts.count)
    }

    mutating func append(_ samples: [Float]) throws {
        let count = samples.count / channels
        guard samples.count % channels == 0, count <= total - cursor else {
            throw AudioPresentation.Failure.invalid
        }
        let end = cursor + count
        for (i, start) in starts.enumerated() {
            let lo = max(cursor, start)
            let hi = min(end, start + 2 * Self.radius + Self.width)
            if lo < hi {
                blocks[i].append(contentsOf: samples[(lo - cursor) * channels..<(hi - cursor) * channels])
            }
        }
        cursor = end
    }

    /// Positive lag means late audio. Ambiguous or silent windows are not
    /// evidence of a shift. Exact sample counts and time checks still apply.
    func detectedShift(in candidate: Self) throws -> Int? {
        guard total == candidate.total, channels == candidate.channels,
              cursor == total, candidate.cursor == total else { throw AudioPresentation.Failure.discontinuity }
        for i in blocks.indices {
            for channel in 0..<channels {
                try Task.checkCancellation()
                let source = blocks[i], decoded = candidate.blocks[i]
                let token = (0..<Self.width).map { source[(Self.radius + $0) * channels + channel] }
                let signal = stride(from: channel, to: decoded.count, by: channels).map { decoded[$0] }
                if let shift = Self.shift(token, signal) { return shift }
            }
        }
        return nil
    }

    private static func shift(_ token: [Float], _ signal: [Float]) -> Int? {
        let mean = token.reduce(0, +) / Float(width)
        let centered = token.map { $0 - mean }
        let energy = centered.reduce(Float.zero) { $0 + $1 * $1 }
        guard energy > Float(width) * 1e-8 else { return nil }

        // Normalized correlation is insensitive to the single gain used for export.
        var scores = [Float](repeating: 0, count: 2 * radius + 1)
        for offset in scores.indices {
            var dot: Float = 0, sum: Float = 0, squares: Float = 0
            for j in 0..<width {
                let x = signal[offset + j]
                dot += centered[j] * x
                sum += x
                squares += x * x
            }
            let variance = squares - sum * sum / Float(width)
            if variance > 1e-10 { scores[offset] = dot / sqrt(energy * variance) }
        }
        guard let best = scores.indices.max(by: { scores[$0] < scores[$1] }),
              scores[best] >= 0.75, scores[best] - scores[radius] > 0.04 else { return nil }
        // A periodic tone may have several equally plausible alignments.
        for i in scores.indices where abs(i - best) > 4 {
            if scores[i] > scores[best] - 0.04 { return nil }
        }
        return best - radius
    }
}
