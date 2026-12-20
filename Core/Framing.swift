import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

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
    /// Ordinary camera gestures always fill both files. The diagnostic suite
    /// can still construct an explicit matte to test the low-level renderer.
    mutating func fillOutputs() {
        horizontal.zoom = CropGeometry.clamp(horizontal.zoom, 1, 4)
        vertical.zoom = CropGeometry.clamp(vertical.zoom, 1, 4)
    }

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

/// The dialog approves particular 4K outputs of one profile, not a future profile.
struct UpscaleConsent: Equatable, Sendable {
    let profile: CaptureProfile
    let sides: Set<VideoSide>

    init(profile: CaptureProfile, enlarged: Set<VideoSide>) {
        self.profile = profile
        sides = enlarged.filter { profile[$0].resolution == .uhd }
    }

    func permits(_ plan: CropPlan, side: VideoSide, active: CaptureProfile) -> Bool {
        guard active[side].resolution == .uhd && plan.upscales else { return true }
        return active == profile && sides.contains(side)
    }
}

/// Screen geometry only. Channel IDs never change when switching the monitor.
struct PreviewLayout {
    /// A preview of one output must not crop the other camera's file again.
    static func fillsBounds(frontBack: Bool, inset: Bool, showWhole: Bool) -> Bool {
        !frontBack && !inset && !showWhole
    }

    static func imageRect(image: CGSize, in bounds: CGSize, fill: Bool) -> CGRect {
        guard image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let x = bounds.width / image.width, y = bounds.height / image.height
        let scale = fill ? max(x, y) : min(x, y)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    static func normalizedUIKitPoint(_ point: CGPoint, image: CGSize, in bounds: CGSize,
                                     fill: Bool = false) -> Point2? {
        let rect = imageRect(image: image, in: bounds, fill: fill)
        guard rect.width > 0, rect.height > 0, CGRect(origin: .zero, size: bounds).contains(point),
              rect.contains(point) else { return nil }
        return Point2((point.x - rect.minX) / rect.width, (point.y - rect.minY) / rect.height)
    }

    let main: VideoSide
    let floating: Bool
    let primary: CGRect
    let secondary: CGRect

    init(size: CGSize, layout: OutputLayout, multi: Bool, frontFirst: Bool, floating: Bool,
         swapped: Bool, topInset: CGFloat) {
        self.floating = floating
        let w = max(1, size.width), h = max(1, size.height)
        let wide = w > h
        let rear: VideoSide = frontFirst ? .vertical : .horizontal
        let base: VideoSide = multi ? rear : (wide ? .horizontal : .vertical)
        main = swapped ? (base == .horizontal ? .vertical : .horizontal) : base
        if !floating {
            let width = wide ? (w - 1) / 2 : w
            let height = wide ? h : (h - 1) / 2
            primary = CGRect(x: 0, y: 0, width: width, height: height)
            secondary = CGRect(x: w - width, y: h - height, width: width, height: height)
            return
        }
        primary = CGRect(x: 0, y: 0, width: w, height: h)
        let other: VideoSide = main == .horizontal ? .vertical : .horizontal
        let ratio: CGFloat = layout[other] == .horizontal ? 16.0 / 9 : 9.0 / 16
        if !multi {
            let width = max(0, min(w - 12, (h - 12) * ratio))
            secondary = CGRect(x: (w - width) / 2, y: (h - width / ratio) / 2,
                               width: width, height: width / ratio)
        } else {
            var width = min(w * (wide ? 0.29 : (ratio > 1 ? 0.53 : 0.36)), h * (wide ? 0.51 : 0.35) * ratio)
            var x = wide ? max(12, w * 0.5 - width / 2) : w - width - 16
            var y = wide ? 14 : min(topInset + 66, h - width / ratio - 16)
            // Keep the floating camera outside a centered cross-format output.
            if !wide && layout[main] == .horizontal {
                let room = (h - w * 9 / 16) / 2 - topInset - 74
                if room >= 48 {
                    width = min(width, room * ratio)
                    x = w - width - 16
                    y = topInset + 66
                }
            } else if wide && layout[main] == .vertical {
                let room = (w - h * 9 / 16) / 2 - 24
                if room >= 48 {
                    width = min(width, room)
                    x = (w - h * 9 / 16) / 2 - width - 10
                    y = max(10, (h - width / ratio) / 2)
                }
            }
            secondary = CGRect(x: x, y: y, width: width, height: width / ratio)
        }
    }

    func rect(for side: VideoSide) -> CGRect { side == main ? primary : secondary }
}
