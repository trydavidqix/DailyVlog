import Foundation

/// One user action can produce additional pairs only on a strict downgrade.
/// Cancelling during close or hardware reconfiguration invalidates the restart.
struct TakeSequence {
    private(set) var key = SegmentKey()
    private(set) var pending: CaptureProfile?
    private(set) var stopRequested = false
    private(set) var previousSeconds: Double = 0
    private(set) var previousLosses = 0
    var orientation: SensorRotation
    var secondaryOrientation: SensorRotation?
    var upscaleConsent: UpscaleConsent?

    mutating func requestLower(_ mode: CaptureProfile, current: CaptureProfile, hasVideo: Bool) {
        guard mode < current, mode.fits(under: current), !stopRequested else { return }
        // A failed ProRes start is not a running take that can be continued in HD.
        if current.quality.proRes && key.number == 1 && !hasVideo {
            stop()
            return
        }
        pending = min(pending ?? mode, mode)
    }

    mutating func stop() {
        pending = nil
        stopRequested = true
    }

    mutating func advance(after closed: Segment?) -> CaptureProfile? {
        guard !stopRequested, let next = pending else { return nil }
        if let closed {
            guard closed.id == key else { return nil }
            previousSeconds += closed.duration
            previousLosses += closed.lossCount
        }
        pending = nil
        key = key.next
        return next
    }
}

/// An audio watermark advances only after two successful video appends. The
/// generic clock keeps exact CMTime on device and permits integer clock tests.
struct PairWindow<Time: Comparable> {
    enum Admission { case accept, stale, discontinuity }

    private(set) var origin: Time?
    private(set) var last: Time?
    private(set) var end: Time?
    private(set) var epoch: Int64?

    /// Both views need microphone coverage. Measure the entire offset from
    /// the last committed output boundary, including every previous pause.
    func resumeOffset(primary: Time, secondary: Time, firstAudio: Time,
                      subtract: (Time, Time) -> Time) -> Time? {
        guard let end, min(primary, secondary) >= firstAudio else { return nil }
        return subtract(primary, end)
    }

    func admission(pts: Time, finish: Time, epoch: Int64) -> Admission {
        if let current = self.epoch, current != epoch { return .discontinuity }
        if let last, pts <= last { return .stale }
        if finish <= pts || end.map({ finish <= $0 }) == true { return .discontinuity }
        return .accept
    }

    mutating func confirm(pts: Time, finish: Time, epoch: Int64) {
        if origin == nil {
            origin = pts
            self.epoch = epoch
        }
        last = pts
        end = finish
    }
}

/// Compresses real time into a timelapse before the recorder sees a frame.
/// It keeps one sensor frame per `speed` frames and restamps it on an exact
/// output cadence, so the writers, the cadence check and the audio coverage
/// logic stay unchanged. Times are seconds on the shared capture clock.
struct TimelapseClock: Equatable, Sendable {
    static let speeds = [5, 10, 15, 30, 60]

    let speed: Int
    let fps: Int
    private(set) var origin: Double?
    private(set) var emitted = 0

    init(speed: Int, fps: Int) {
        self.speed = max(2, speed)
        self.fps = max(1, fps)
    }

    var frameStep: Double { 1 / Double(fps) }
    /// Real seconds between kept frames.
    var interval: Double { Double(speed) / Double(fps) }
    /// End of the last emitted frame on the output clock.
    var outputEnd: Double? { origin.map { $0 + Double(emitted) * frameStep } }

    /// The output frame index for a real frame time, or nil when it is skipped.
    /// Output time is origin + index / fps; the caller keeps it on the capture clock.
    mutating func admit(real time: Double) -> Int? {
        guard time.isFinite else { return nil }
        guard let origin else {
            self.origin = time
            emitted = 1
            return 0
        }
        // Half a sensor frame of tolerance absorbs capture jitter without drift.
        let due = origin + Double(emitted) * interval - 0.5 * frameStep
        guard time >= due else { return nil }
        emitted += 1
        return emitted - 1
    }

    /// Whether a silent audio packet starting at `start` (output clock) is still needed.
    /// Audio may run at most `lead` seconds past the last emitted frame.
    func acceptsAudio(at start: Double, lead: Double = 0.1) -> Bool {
        guard start.isFinite else { return false }
        guard let end = outputEnd else { return true }
        return start < end + lead
    }

    /// The pair watchdog must allow for the real gap between kept frames, and for
    /// a hardware encoder that may hold up to three of them before output.
    var stallLimit: Double { 1.5 + 4 * interval }
    /// Extra time to the first committed pair, for the same reasons.
    var startAllowance: Double { 4 * interval }

    static func label(_ speed: Int) -> String { "TL · \(speed)x" }
}
