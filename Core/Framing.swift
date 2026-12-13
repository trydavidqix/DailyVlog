import Foundation

/// AVFoundation clockwise rotation relative to a nonmirrored rear sensor.
/// The rotation is frozen for all segments of the same take.
enum SensorRotation: Int, CaseIterable, Sendable {
    case up = 0, right = 90, down = 180, left = 270

    init(degrees: Double) {
        guard degrees.isFinite else { self = .right; return }
        let quarter = Int((degrees.truncatingRemainder(dividingBy: 360) / 90).rounded())
        self = Self(rawValue: ((quarter + 4) % 4) * 90) ?? .right
    }

    func orientedSize(_ sensor: Size2) -> Size2 {
        switch self {
        case .up, .down: return sensor
        case .right, .left: return Size2(sensor.height, sensor.width)
        }
    }

    func devicePoint(_ p: Point2) -> Point2 {
        switch self {
        case .up: return p
        case .right: return Point2(p.y, 1 - p.x)
        case .down: return Point2(1 - p.x, 1 - p.y)
        case .left: return Point2(1 - p.y, p.x)
        }
    }
}

struct Framing: Sendable {
    let rotation: SensorRotation
    let horizontal: CropPlan
    let vertical: CropPlan

    init(sensor: Size2, rotation: SensorRotation, profile: CaptureProfile) throws {
        self.rotation = rotation
        let size = rotation.orientedSize(sensor)
        horizontal = try CropGeometry.plan(source: size, output: VideoSide.horizontal.size(for: profile),
                                           angle: 0, fullTurn: false)
        vertical = try CropGeometry.plan(source: size, output: VideoSide.vertical.size(for: profile),
                                         angle: 0, fullTurn: false)
    }

    subscript(side: VideoSide) -> CropPlan { side == .horizontal ? horizontal : vertical }

    /// Inverse of the exact crop used by the writer, converting UIKit ↔ Core Image.
    func devicePoint(for tap: Point2, side: VideoSide) -> Point2? {
        guard (0...1).contains(tap.x), (0...1).contains(tap.y) else { return nil }
        let plan = self[side]
        let source = plan.outputToSource(Point2(tap.x * plan.output.width, (1 - tap.y) * plan.output.height))
        let p = rotation.devicePoint(Point2(source.x / plan.source.width, 1 - source.y / plan.source.height))
        return Point2(CropGeometry.clamp(p.x, 0, 1), CropGeometry.clamp(p.y, 0, 1))
    }

    var enlargedSide: VideoSide? {
        if horizontal.upscales { return .horizontal }
        if vertical.upscales { return .vertical }
        return nil
    }
}

/// Two clocked inputs share a session. Consume each frame at most once and keep
/// only a bounded amount of skew. The offset is measured in the session clock.
struct FrameMatcher<Frame> {
    private struct Stamped {
        let value: Frame
        let pts: Double
    }
    private var first: [Stamped] = []
    private var second: [Stamped] = []
    private(set) var discarded = 0

    mutating func push(_ value: Frame, time: Double, secondary: Bool, fps: Int) -> (Frame, Frame)? {
        guard time.isFinite, fps > 0 else { discarded += 1; return nil }
        let entry = Stamped(value: value, pts: time)
        if secondary { second.append(entry) } else { first.append(entry) }
        if first.count > 3 { first.removeFirst(); discarded += 1 }
        if second.count > 3 { second.removeFirst(); discarded += 1 }
        let tolerance = 0.5 / Double(fps) + 0.0001
        while let a = first.first, let b = second.first {
            if abs(a.pts - b.pts) <= tolerance {
                first.removeFirst()
                second.removeFirst()
                return (a.value, b.value)
            }
            if a.pts < b.pts { first.removeFirst() } else { second.removeFirst() }
            discarded += 1
        }
        return nil
    }
}
