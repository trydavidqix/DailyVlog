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

    /// An established LT pair can keep its clock under system heat by spending
    /// less on the viewfinders. Camera pressure, overload and disk still win.
    static func recording(current: CaptureProfile, supported: [CaptureProfile],
                          system: LoadLevel, camera: LoadLevel, live: Bool,
                          overloaded: Bool, lowSpace: Bool) -> QualityDecision {
        if live && current.dualLT && system == .serious && camera < .serious &&
            !overloaded && !lowSpace {
            return .keep
        }
        return evaluate(current: current, supported: supported, load: max(system, camera),
                        overloaded: overloaded, lowSpace: lowSpace)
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

    // Reserve for both MOVs at the largest accepted input, even before the
    // microphone delivers its first packet (192 kHz stereo, 32 bits).
    static let maximumPCMRate = 2 * 192_000 * 2 * 32

    private var bytesPerSecond: Int64 {
        let bits = Int64(profile.totalBitRate + Self.maximumPCMRate)
        // In the large ProRes modes reserve a second copy for automatic Photos import.
        let copies: Int64 = profile.quality.proRes ? 2 : 1
        return (bits * 11 + 79) / 80 * copies
    }

    /// Temporary trials never use Photos. Include a second margin for
    /// ProRes variability and closing the active fragments.
    func trialBytes(seconds: Int) -> Int64? {
        guard seconds == 10 || HDPlan.durations.contains(seconds) else { return nil }
        let bits = Int64(profile.totalBitRate + Self.maximumPCMRate)
        let margin = profile.quality.proRes ? 12 : 11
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

/// Only thermal reductions can schedule a return. A stable interval avoids
/// relaunching the camera on a transient dip in system or camera pressure.
struct ThermalRecovery {
    private(set) var pending = false
    private var stableSince: Double?
    private var previousSample: Double?
    private var retryAfter = 0.0

    mutating func reduced() {
        pending = true
        stableSince = nil
        previousSample = nil
    }

    mutating func restored() {
        pending = false
        stableSince = nil
        previousSample = nil
    }

    mutating func shouldRestore(at time: Double, load: LoadLevel, eligible: Bool) -> Bool {
        guard pending, eligible, load < .serious else {
            stableSince = nil
            previousSample = nil
            return false
        }
        if let last = previousSample, time - last > 1 || time < last { stableSince = nil }
        previousSample = time
        guard let start = stableSince else { stableSince = time; return false }
        guard time - start >= 10, time >= retryAfter else { return false }
        retryAfter = time + 60
        stableSince = nil
        return true
    }
}

/// Presentation times only. No camera data or unbounded per-frame arrays.
struct PreviewTiming: Codable, Sendable {
    private(set) var frames = 0
    private(set) var intervals = 0
    private(set) var seconds = 0.0
    private(set) var maxMS = 0.0
    private(set) var over50ms = 0
    private(set) var over100ms = 0
    private(set) var firstGapsMS = [Double]()
    private(set) var peakAtSeconds = 0.0
    private var last: Double?
    enum CodingKeys: String, CodingKey {
        case frames, intervals, seconds, maxMS, over50ms, over100ms, firstGapsMS, peakAtSeconds
    }
    mutating func pause() { last = nil }
    mutating func accept(_ timestamp: Double) {
        guard timestamp.isFinite, timestamp > 0 else { return }
        if let last {
            guard timestamp > last else { return }
            let delta = timestamp - last
            let ms = delta * 1000
            if ms > maxMS { maxMS = ms; peakAtSeconds = seconds }
            intervals += 1
            seconds += delta
            if ms > 50.5 { over50ms += 1 }
            if ms > 100.5 { over100ms += 1 }
            if firstGapsMS.count < 180 { firstGapsMS.append(ms) }
        }
        last = timestamp
        frames += 1
    }
}

/// Clock the monitor with captured PTS. Delivery jitter must not halve the
/// preview rate. A discontinuity starts a fresh window without a catch-up burst.
struct PreviewCadence {
    private var next: Double?
    private var previous: Double?
    private var rate = 0

    mutating func accepts(pts: Double, sourceRate: Int, limit: Int) -> Bool {
        guard pts.isFinite, limit > 0, sourceRate > limit else { next = nil; return true }
        let step = 1.0 / Double(limit)
        let slack = 0.25 / Double(sourceRate)
        defer { self.previous = pts; rate = limit }
        guard rate == limit, let due = next, let previous, pts >= previous, pts - previous < 2 * step else {
            next = pts + step
            return true
        }
        guard pts + slack >= due else { return false }
        next = pts - due >= step - slack ? pts + step : due + step
        return true
    }
}

/// Reduce preview pixels before cadence. Recording resolution stays independent.
struct HDPreviewBudget {
    let load: LoadLevel
    let eco: Bool
    let busy: Bool
    let multi: Bool

    var fps: Int { load == .critical ? 12 : 30 }
    var scale: Double {
        if load >= .serious { return 1.0 / 3 }
        if load == .elevated || eco { return 0.5 }
        return busy || multi ? 2.0 / 3 : 1
    }
}

/// Preview and optional analysis only. Neither clock controls sample admission.
struct ProResPreviewBudget {
    let load: LoadLevel
    let recording: Bool
    var longTake = false

    var fps: Int {
        if longTake && recording {
            if load >= .serious { return 3 }
            return load == .elevated ? 8 : 12
        }
        if load >= .serious { return 6 }
        if load == .elevated { return recording ? 10 : 12 }
        return recording ? 15 : 20
    }

    var scale: Double {
        if longTake && recording { return load >= .elevated ? 1.0 / 3.0 : 0.5 }
        if load >= .elevated { return 0.5 }
        return recording ? 2.0 / 3.0 : 1
    }
    var lightInterval: Double { load >= .elevated ? 1.5 : 0.75 }
}

struct PressureHistory: Codable, Sendable {
    private(set) var peakSystem = 0
    private(set) var peakCamera = 0
    private(set) var systemAtEnd = 0
    private(set) var cameraAtEnd = 0
    private(set) var firstSeriousSeconds: Double?

    mutating func observe(system: LoadLevel, camera: LoadLevel, elapsed: Double) {
        systemAtEnd = system.rawValue
        cameraAtEnd = camera.rawValue
        peakSystem = max(peakSystem, systemAtEnd)
        peakCamera = max(peakCamera, cameraAtEnd)
        if max(system, camera) >= .serious && firstSeriousSeconds == nil {
            firstSeriousSeconds = elapsed
        }
    }

    static func cause(system: LoadLevel, camera: LoadLevel) -> String {
        if system >= .serious && camera >= .serious { return "Temperatura e pressão da câmara elevadas" }
        return system >= .serious ? "Temperatura elevada do iPhone" : "Pressão elevada da câmara"
    }
}
