import Foundation

/// A brightness classification, not a time of day or location estimate.
/// Exposure and the sensor's ISO disambiguate a brightened low-light preview.
enum SceneLight: String, Sendable {
    case daylight = "Luz forte"
    case balanced = "Luz média"
    case low = "Pouca luz"

    func update(luma: Double, iso: Double, exposure: Double) -> Self {
        guard luma.isFinite, iso.isFinite, exposure.isFinite, iso > 0, exposure > 0 else { return self }
        let sensitivity = iso * exposure * 30
        if luma < 0.16 || sensitivity >= 460 { return .low }
        if self == .low && (luma < 0.23 || sensitivity > 300) { return .low }
        if luma > 0.63 || (sensitivity <= 38 && luma > 0.32) { return .daylight }
        if self == .daylight && (luma > 0.56 || sensitivity < 55) { return .daylight }
        return .balanced
    }
}

struct LumaStats: Sendable {
    private var counts = Array(repeating: 0, count: 48)
    private var sum = 0.0
    private var total = 0
    mutating func add(_ luma: Double) {
        guard luma.isFinite else { return }
        let value = min(1, max(0, luma))
        counts[min(counts.count - 1, Int(value * Double(counts.count)))] += 1
        sum += value
        total += 1
    }
    var allBlack: Bool { total > 0 && sum == 0 }
    var average: Double { sum / Double(max(1, total)) }
    var display: [Double] {
        let peak = Double(max(1, counts.max() ?? 1))
        return counts.map { sqrt(Double($0) / peak) }
    }
}

/// Detect persistent black frames before any crop or screen rendering.
/// Only a hint: a covered lens and missing sensor data can look identical.
struct BlackPreviewMonitor {
    private var since: Double?
    private var last: Double?
    private var samples = 0

    mutating func update(_ light: LumaStats, at time: Double) -> Bool {
        guard time.isFinite, light.allBlack else { self = Self(); return false }
        if let last, time <= last || time - last > 2 { self = Self() }
        if since == nil { since = time }
        samples += 1
        last = time
        return samples >= 3 && time - (since ?? time) >= 2
    }
}

/// Vision coordinates are unmirrored, normalized and use a lower-left origin.
/// Observations and their short-lived velocities never leave memory.
struct SubjectBox: Equatable, Sendable {
    enum Kind: Sendable { case face, body }
    let kind: Kind
    let center: Point2
    let size: Size2
    var focus: Point2 {
        kind == .face ? center : Point2(center.x, center.y + size.height * 0.21)
    }

    func contains(_ point: Point2, padding: Double = 0.02) -> Bool {
        abs(point.x - center.x) <= size.width / 2 + padding &&
        abs(point.y - center.y) <= size.height / 2 + padding
    }

    static func select(at point: Point2, from boxes: [Self]) -> Self? {
        boxes.filter { $0.contains(point) }.min {
            if $0.kind != $1.kind { return $0.kind == .face }
            return ($0.center - point).length < ($1.center - point).length
        }
    }

    func rect(in plan: CropPlan) -> (origin: Point2, size: Size2)? {
        let points = [-0.5, 0.5].flatMap { x in
            [-0.5, 0.5].map { y in
                plan.sourceToOutput(Point2((center.x + x * size.width) * plan.source.width,
                                           (center.y + y * size.height) * plan.source.height))
            }
        }
        let left = max(0, points.map(\.x).min() ?? 0)
        let right = min(plan.output.width, points.map(\.x).max() ?? 0)
        let bottom = max(0, points.map(\.y).min() ?? 0)
        let top = min(plan.output.height, points.map(\.y).max() ?? 0)
        guard right > left, top > bottom else { return nil }
        return (Point2(left / plan.output.width, 1 - top / plan.output.height),
                Size2((right - left) / plan.output.width, (top - bottom) / plan.output.height))
    }
}

enum FollowState: Equatable, Sendable { case selected, searching, lost }

/// Association is geometric. Ambiguous crossings hold the last framing instead
/// of silently switching to the closest unrelated person anywhere in the scene.
struct SubjectFollower: Sendable {
    private(set) var target: SubjectBox?
    private(set) var status: FollowState?
    private var lastMatch = 0.0
    private var velocity = Point2.zero
    private var lastFrame: Double?
    private(set) var position = Point2(0.5, 0.5)

    mutating func select(_ box: SubjectBox, time: Double) {
        target = box
        status = .selected
        lastMatch = time
        velocity = .zero
    }

    mutating func release() {
        target = nil
        status = nil
        velocity = .zero
        // Keep the last center. advance() eases it back without a jump.
    }

    mutating func update(_ observations: [SubjectBox], time: Double) {
        guard let old = target, time >= lastMatch else { return }
        let elapsed = time - lastMatch
        guard elapsed <= 2.0 else {
            status = .lost
            target = nil
            velocity = .zero
            return
        }
        let expected = old.center + velocity * min(elapsed, 0.35)
        let radius = min(0.27, max(0.075, old.size.width * 0.85) + elapsed * 0.10)
        var ranked = [(box: SubjectBox, score: Double)]()
        for box in observations where box.kind == old.kind {
            let ratio = box.size.width / max(old.size.width, 0.001)
            let distance = (box.center - expected).length
            guard (0.50...2).contains(ratio), distance <= radius else { continue }
            ranked.append((box, distance + 0.045 * abs(log(ratio))))
        }
        ranked.sort { $0.score < $1.score }
        guard let winner = ranked.first, ranked.count == 1 || ranked[1].score - winner.score > 0.012 else {
            status = .searching
            return
        }
        if elapsed > 0.02 {
            let v = (winner.box.center - old.center) * (1 / elapsed)
            velocity = velocity * 0.4 + v * min(0.6, 0.35 / max(0.01, v.length))
        }
        target = winner.box
        status = .selected
        lastMatch = time
    }

    mutating func advance(time: Double) -> Point2 {
        let dt = min(0.10, max(0, time - (lastFrame ?? (time - 1 / 60))))
        lastFrame = time
        if target != nil && time - lastMatch > 2 {
            status = .lost
            target = nil
            velocity = .zero
        }
        let desired = target?.focus ?? Point2(0.5, 0.5)
        let delta = desired - position
        if delta.length > 0.002 {
            let ratio = min(1 - exp(-dt / 0.19), 0.67 * dt / delta.length)
            position = position + delta * ratio
        } else if target == nil {
            position = desired
        }
        return position
    }
}

/// Correct only residual roll around the frozen quarter turn. Fade to center
/// when gravity is unreliable. Limit crop and avoid rapid motion corrections.
struct LevelFilter {
    private(set) var correction = 0.0
    private var time: Double?
    mutating func update(gravity: Point2?, now: Double, enabled: Bool) -> Double {
        let dt = min(0.1, max(0, now - (time ?? now - 1 / 60)))
        time = now
        var target = 0.0
        if enabled, let g = gravity, g.length > 0.22 {
            let angle = atan2(g.x, -g.y)
            let quarter = Double.pi / 2
            let residual = angle - (angle / quarter).rounded() * quarter
            if abs(residual) < 0.44, abs(residual) > 0.006 {
                let fade = min(1, (0.44 - abs(residual)) / 0.18)
                target = max(-0.085, min(0.085, -residual)) * fade
            }
        }
        let step = (target - correction) * (1 - exp(-dt / 0.12))
        correction += max(-0.45 * dt, min(0.45 * dt, step))
        if abs(correction) < 0.0003 { correction = 0 }
        return correction
    }
}

/// User acceleration excludes gravity. The thresholds classify the intensity
/// of device motion only. No step counting, location or activity history.
enum MotionIntensity: Int, Comparable, Sendable {
    case calm, moving, strong

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct MotionWindow {
    private var lastTime: Double?
    private var energy = 0.0
    private var previous = 0.0
    private var older = 0.0
    private var since: Double?
    private var candidate = MotionIntensity.calm
    private(set) var value = MotionIntensity.calm

    mutating func update(acceleration: Double, time: Double) -> MotionIntensity {
        guard acceleration.isFinite, acceleration >= 0, time.isFinite else { return value }
        if let lastTime, time <= lastTime { return value }
        let dt = min(0.1, time - (lastTime ?? (time - 1 / 30)))
        if let lastTime, time - lastTime > 1 { self = Self() }
        lastTime = time
        // Reject an isolated bump before smoothing. Otherwise a single large
        // acceleration can keep RMS above the walk threshold for almost a second.
        let current = min(1.0, acceleration)
        let strength = max(min(current, previous), min(max(current, previous), older))
        older = previous
        previous = current
        energy += (strength * strength - energy) * (1 - exp(-dt / 0.4))
        let rms = sqrt(max(0, energy))
        let next: MotionIntensity
        if rms >= (value == .strong ? 0.17 : 0.26) { next = .strong }
        else if rms >= (value == .calm ? 0.085 : 0.05) { next = .moving }
        else { next = .calm }
        if candidate != next {
            candidate = next
            since = time
        }
        if let since, next != value, time - since >= (next > value ? 0.65 : 3.0) {
            value = next
        }
        return value
    }
}
