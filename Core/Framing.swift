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

/// Recrop is per output. 1 fills the frame and <1 intentionally reveals
/// unused sensor detail with black mattes. Optical selection stays upstream.
struct ViewCrop: Equatable, Sendable {
    var zoom = 1.0
    var center = Point2(0.5, 0.5)  // normalized, lower left
    var roll = 0.0
    /// Front camera only. Flips the finished output like a mirror.
    var mirror = false

    static func minimum(source: Size2, output: Size2) -> Double {
        guard source.isValid, output.isValid else { return 1 }
        let x = output.width / source.width, y = output.height / source.height
        return min(x, y) / max(x, y)
    }

    func plan(source: Size2, output: Size2) throws -> CropPlan {
        guard source.isValid, output.isValid, zoom.isFinite, roll.isFinite,
              center.x.isFinite, center.y.isFinite else { throw GeometryError.invalidInput }
        let factor = CropGeometry.clamp(zoom, Self.minimum(source: source, output: output), 4)
        let focus = Point2(center.x * source.width, center.y * source.height)
        if factor >= 1 {
            var plan = try CropGeometry.plan(source: source, output: output, angle: roll, zoom: factor,
                                             fullTurn: false, requestedCenter: focus)
            plan.mirrored = mirror
            return plan
        }
        let scale = max(output.width / source.width, output.height / source.height) * factor
        let half = output.center * (1 / scale)
        func constraint(_ p: Double, _ r: Double, _ size: Double) -> Double {
            2 * r >= size ? size / 2 : CropGeometry.clamp(p, r, size - r)
        }
        let position = Point2(constraint(focus.x, half.x, source.width),
                              constraint(focus.y, half.y, source.height))
        return CropPlan(source: source, output: output, angle: 0, zoom: factor, scale: scale,
                        center: position, wasClamped: (position - focus).length > 0.25, halfFootprint: half,
                        mirrored: mirror)
    }
}

struct FrameAdjustments: Equatable, Sendable {
    var horizontal = ViewCrop()
    var vertical = ViewCrop()
    subscript(side: VideoSide) -> ViewCrop {
        get { side == .horizontal ? horizontal : vertical }
        set { if side == .horizontal { horizontal = newValue } else { vertical = newValue } }
    }
}

extension CropPlan {
    var isIdentity: Bool {
        source == output && angle == 0 && scale == 1 && center == source.center && !mirrored
    }

    /// Rows of the Metal output-to-source transform in top-left normalized
    /// coordinates. The same transform is used for luma, 4:2:0 and 4:2:2.
    var textureRows: (SIMD4<Float>, SIMD4<Float>) {
        let c = cos(angle), s = sin(angle)
        let x = scale * source.width, y = scale * source.height
        // A mirror negates the output x offset before sampling the source.
        let flip = mirrored ? -1.0 : 1.0
        return (SIMD4(Float(flip * c * output.width / x), Float(-s * output.height / x),
                      Float(center.x / source.width), zoom < 1 ? 1 : 0),
                SIMD4(Float(flip * s * output.width / y), Float(c * output.height / y),
                      Float(1 - center.y / source.height), 0))
    }

    func normalizedSource(_ p: Point2) -> Point2? {
        guard (0...1).contains(p.x), (0...1).contains(p.y) else { return nil }
        let q = outputToSource(Point2(p.x * output.width, (1 - p.y) * output.height))
        let result = Point2(q.x / source.width, q.y / source.height)
        guard (-0.000001...1.000001).contains(result.x), (-0.000001...1.000001).contains(result.y) else { return nil }
        return result
    }
}

struct Framing: Sendable {
    let rotation: SensorRotation
    let horizontal: CropPlan
    let vertical: CropPlan

    init(sensor: Size2, rotation: SensorRotation, profile: CaptureProfile,
         adjustments: FrameAdjustments = FrameAdjustments()) throws {
        self.rotation = rotation
        let size = rotation.orientedSize(sensor)
        horizontal = try adjustments.horizontal.plan(source: size, output: VideoSide.horizontal.size(for: profile))
        vertical = try adjustments.vertical.plan(source: size, output: VideoSide.vertical.size(for: profile))
    }

    subscript(side: VideoSide) -> CropPlan { side == .horizontal ? horizontal : vertical }

    /// Inverse of the exact crop used by the writer, converting UIKit ↔ Core Image.
    func devicePoint(for tap: Point2, side: VideoSide) -> Point2? {
        guard let point = self[side].normalizedSource(tap) else { return nil }
        let p = rotation.devicePoint(Point2(point.x, 1 - point.y))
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
