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

    mutating func requestLower(_ mode: CaptureProfile, current: CaptureProfile) {
        guard mode < current, mode.fits(under: current), !stopRequested else { return }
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
