import Foundation

enum LoadLevel: Int, Comparable, Sendable {
    case normal, elevated, serious, critical
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

enum QualityDecision: Equatable {
    case keep, reduce(CaptureProfile), stop
}

/// Only a lower mode is allowed during a take, never a repeated retry at the
/// same profile. A new pair is required before dimensions or FPS can change.
enum QualityPolicy {
    /// Apply the same thermal ceiling on session start and during live preview.
    /// No recorder exists yet, so disk space only gates the record button.
    static func preview(current: CaptureProfile, supported: [CaptureProfile], load: LoadLevel) -> QualityDecision {
        evaluate(current: current, supported: supported, load: load, overloaded: false, lowSpace: false)
    }

    static func evaluate(current: CaptureProfile, supported: [CaptureProfile],
                         load: LoadLevel, overloaded: Bool, lowSpace: Bool) -> QualityDecision {
        if lowSpace || load == .critical { return .stop }
        if load == .serious {
            // Prefer a lower sensor cost under heat, even when the encoders keep up.
            guard let safe = supported.filter({
                $0.fits(under: current) && !$0.isUHD && $0.fps <= 30 && $0.isPAL == current.isPAL
            }).max(by: { a, b in
                if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
                return a < b
            }) else { return .stop }
            if safe < current { return .reduce(safe) }
        }
        if overloaded {
            guard let next = current.nextLower(in: supported) else { return .stop }
            return .reduce(next)
        }
        return .keep
    }
}

/// Detect sustained pressure using delivered pairs, not advertised FPS.
/// Ignore short transients and avoid oscillating upward within a take.
struct ThroughputMonitor {
    private var start: Double?
    private var pairs = 0
    private var poorIntervals = 0
    private var losses = 0

    mutating func observe(seconds: Double, accepted: Int, dropped: Int, fps: Int) -> Bool {
        guard seconds.isFinite, fps > 0 else { return false }
        guard let start else {
            self.start = seconds
            pairs = accepted
            losses = dropped
            return false
        }
        let elapsed = seconds - start
        guard elapsed >= 2 else { return false }
        let complete = max(0, accepted - pairs)
        let missed = max(0, dropped - losses)
        let ratio = Double(complete) / (elapsed * Double(fps))
        let lossRate = Double(missed) / Double(max(1, complete + missed))
        poorIntervals = (ratio < 0.90 || lossRate > 0.05) ? poorIntervals + 1 : 0
        self.start = seconds
        pairs = accepted
        losses = dropped
        return poorIntervals >= 2
    }
}

/// Adapted from DualCam-Studio StorageMonitor (bcea728349, MIT).
/// Reserve room for both MOV fragments, their indexes and other apps.
struct StorageBudget {
    let profile: CaptureProfile

    private var bytesPerSecond: Int64 {
        // Two video encoders, two AAC tracks (up to 192 kb/s each), 10% margin.
        let bits = Int64(profile.totalBitRate + 384_000)
        // In the large LT mode reserve a second copy for automatic Photos import.
        let copies: Int64 = profile.quality == .proResLT ? 2 : 1
        return (bits * 11 + 79) / 80 * copies
    }

    /// Temporary trials never use Photos. Include a second margin for
    /// ProRes variability and closing the active fragments.
    func trialBytes(seconds: Int) -> Int64? {
        guard [10, 60, 300, 900, 1800].contains(seconds) else { return nil }
        let bits = Int64(profile.totalBitRate + 384_000)
        let margin = profile.quality == .proResLT ? 12 : 11
        return (bits * Int64(margin) / 80) * Int64(seconds) + reserve
    }

    var reserve: Int64 { max(300 * 1024 * 1024, 25 * bytesPerSecond) }
    var minimum: Int64 { max(600 * 1024 * 1024, reserve + 15 * bytesPerSecond) }

    func canStart(available: Int64?) -> Bool {
        guard let available else { return false }
        return available >= minimum
    }

    func mustStop(available: Int64?) -> Bool {
        guard let available else { return true }
        return available < reserve
    }

    func estimatedMinutes(available: Int64?) -> Int? {
        guard let available else { return nil }
        guard available > reserve else { return 0 }
        return Int((available - reserve) / (60 * bytesPerSecond))
    }
}
