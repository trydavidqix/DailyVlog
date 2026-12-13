import Foundation

/// Capture and encoder settings are immutable for the lifetime of a file pair.
enum CaptureProfile: Int, CaseIterable, Identifiable, Codable, Comparable, Sendable {
    case economy, hd30, hd60, uhd30, uhd60

    var id: Int { rawValue }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    static let selectable: [Self] = [.hd30, .hd60, .uhd30, .uhd60]

    var isUHD: Bool { self >= .uhd30 }
    var fps: Int { self == .hd60 || self == .uhd60 ? 60 : 30 }
    var width: Int { isUHD ? 3840 : 1920 }
    var height: Int { isUHD ? 2160 : 1080 }
    var label: String {
        if self == .economy { return "1080p · 30 Eco" }
        return (isUHD ? "4K" : "1080p") + " · " + String(fps)
    }

    /// Per video. The disk budget includes two video streams and two AAC streams.
    var bitRate: Int {
        switch self {
        case .economy: return 8_000_000
        case .hd30: return 12_000_000
        case .hd60: return 22_000_000
        case .uhd30: return 38_000_000
        case .uhd60: return 60_000_000
        }
    }

    func bestAvailable(in supported: [Self]) -> Self? {
        supported.filter { $0 <= self && $0.fps <= fps }.max()
    }

    func nextLower(in supported: [Self]) -> Self? {
        supported.filter { $0 < self && $0.fps <= fps }.max()
    }
}

/// Aicoco's resolution/FPS search, adapted to two perpendicular footprints.
/// Scores exact sides instead of matching area. Prefer UHD input for both HD
/// crops when possible. The economy profile deliberately removes that cost.
struct SensorCandidate: Equatable, Sendable {
    let width: Int
    let height: Int
    let fullRange: Bool
    let binned: Bool
    let supportsStandardStabilization: Bool

    func rank(for profile: CaptureProfile, stabilize: Bool) -> Int? {
        guard width >= profile.width, height >= profile.height,
              width <= 4096, height <= 3072, width >= height else { return nil }
        if profile == .economy && (width != 1920 || height != 1080) { return nil }
        // A 4:3 input with a large short edge can contain both HD crops.
        let nativeHD = height >= 1920
        let preferredUHD = width == 3840 && height == 2160
        var score = nativeHD ? 10_000 : 0
        if preferredUHD { score += 1_000 }
        if stabilize && supportsStandardStabilization { score += 500 }
        if !binned { score += 100 }
        if fullRange { score += 10 }
        if width == 1920 && height == 1080 { score += 5 }
        return score
    }
}

enum VideoSide: String, CaseIterable, Codable, Identifiable, Sendable {
    case horizontal = "H", vertical = "V"
    var id: String { rawValue }
    var ratio: String { self == .horizontal ? "16:9" : "9:16" }
    var label: String { self == .horizontal ? "Horizontal" : "Vertical" }

    func size(for profile: CaptureProfile) -> Size2 {
        let w = Double(profile.width)
        let h = Double(profile.height)
        return self == .horizontal ? Size2(w, h) : Size2(h, w)
    }
}
