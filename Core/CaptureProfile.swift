import Foundation

enum Resolution: Int, CaseIterable, Codable, Hashable, Identifiable, Comparable, Sendable {
    case hd = 1080, uhd = 2160
    var id: Int { rawValue }
    var name: String { self == .uhd ? "4K" : "1080p" }
    var width: Int { self == .uhd ? 3840 : 1920 }
    var height: Int { rawValue }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

enum EncodingQuality: Int, Codable, CaseIterable, Identifiable, Sendable {
    case eco, standard, high, proResLT, proResHQ
    var id: Int { rawValue }
    var proRes: Bool { self == .proResLT || self == .proResHQ }
    var title: String {
        switch self {
        case .eco: return "Eco"
        case .standard: return "Normal"
        case .high: return "Alta"
        case .proResLT: return "ProRes LT"
        case .proResHQ: return "ProRes HQ"
        }
    }
}

struct OutputMode: Codable, Hashable, Sendable, Identifiable {
    var resolution: Resolution
    var fps: Int
    var id: String { "\(resolution.rawValue)-\(fps)" }
    var label: String { "\(resolution.name) · \(fps)" }

    func bitRate(_ quality: EncodingQuality) -> Int {
        let baseline = resolution == .uhd ? (fps > 30 ? 60 : 38) : (fps > 30 ? 22 : 12)
        switch quality {
        case .standard: return baseline * 1_000_000
        case .proResLT: return resolution == .uhd ? 60_000_000 : 204_000_000
        // Apple ProRes white paper targets at 29.97 FPS, scaled with the rate.
        case .proResHQ: return (resolution == .uhd ? 884_000_000 : 220_000_000) * max(fps, 1) / 30
        case .high: return baseline * 1_350_000
        case .eco: return baseline * 1_000_000 * 2 / 3
        }
    }
}

/// Each track has its own encoder dimensions and cadence. A single-lens session
/// can deliver exact submultiples only. No interpolation or duplicate frames.
struct CaptureProfile: Hashable, Identifiable, Comparable, Codable, Sendable {
    var horizontal: OutputMode
    var vertical: OutputMode
    var quality: EncodingQuality
    var log: Bool
    /// HLG with BT.2020 primaries, 10-bit HEVC. Never combined with Apple Log.
    var hdr: Bool

    init(_ h: Resolution, _ hFPS: Int, _ v: Resolution, _ vFPS: Int,
         quality: EncodingQuality = .standard, log: Bool = false, hdr: Bool = false) {
        horizontal = OutputMode(resolution: h, fps: hFPS)
        vertical = OutputMode(resolution: v, fps: vFPS)
        self.quality = quality
        self.log = log
        self.hdr = hdr
    }

    /// Both 10-bit modes share the capture and encoding path.
    var tenBit: Bool { log || hdr }
    var colorTitle: String { log ? "Apple Log 10 bits" : (hdr ? "HDR HLG 10 bits" : "SDR") }

    static let hd30 = Self(.hd, 30, .hd, 30)
    static let hd60 = Self(.hd, 60, .hd, 60)
    static let uhd30 = Self(.uhd, 30, .uhd, 30)
    static let uhd60 = Self(.uhd, 60, .uhd, 60)
    static let mixed30 = Self(.uhd, 30, .hd, 30)
    static let mixedPro = Self(.uhd, 60, .hd, 60, quality: .proResLT)
    /// Both framings in ProRes 422 HQ: about 8 GB per minute for the pair.
    static let proRes4K = Self(.uhd, 30, .hd, 30, quality: .proResHQ)
    static let economy = Self(.hd, 30, .hd, 30, quality: .eco)
    static let rates = [24, 25, 30, 50, 60]
    // 0.1.0 receipts used integer enum values 0...4, in this order.
    static let legacy: [Self] = [.economy, .hd30, .hd60, .uhd30, .uhd60]

    private enum CodingKeys: String, CodingKey { case horizontal, vertical, quality, log, hdr }
    init(from decoder: Decoder) throws {
        if let n = try? decoder.singleValueContainer().decode(Int.self), Self.legacy.indices.contains(n) {
            self = Self.legacy[n]
            return
        }
        let box = try decoder.container(keyedBy: CodingKeys.self)
        horizontal = try box.decode(OutputMode.self, forKey: .horizontal)
        vertical = try box.decode(OutputMode.self, forKey: .vertical)
        quality = try box.decode(EncodingQuality.self, forKey: .quality)
        log = try box.decode(Bool.self, forKey: .log)
        // Receipts before 0.4 have no HDR key.
        hdr = try box.decodeIfPresent(Bool.self, forKey: .hdr) ?? false
        guard isExact else {
            throw DecodingError.dataCorruptedError(forKey: .horizontal, in: box, debugDescription: "Cadência inválida.")
        }
    }

    var id: String { "\(horizontal.id)/\(vertical.id)/\(quality.rawValue)/\(log)" + (hdr ? "/hdr" : "") }
    subscript(side: VideoSide) -> OutputMode {
        get { side == .horizontal ? horizontal : vertical }
        set { if side == .horizontal { horizontal = newValue } else { vertical = newValue } }
    }
    var fps: Int { max(horizontal.fps, vertical.fps) }
    var minimumFPS: Int { min(horizontal.fps, vertical.fps) }
    var isExact: Bool {
        if log && hdr { return false }
        if quality == .proResLT { return self == .mixedPro }
        if quality == .proResHQ { return self == .proRes4K }
        return Self.rates.contains(horizontal.fps) && Self.rates.contains(vertical.fps) && fps % minimumFPS == 0
    }
    var isPAL: Bool { fps == 25 || fps == 50 }
    var isUHD: Bool { horizontal.resolution == .uhd || vertical.resolution == .uhd }
    var width: Int { max(horizontal.resolution.width, vertical.resolution.width) }
    var height: Int { max(horizontal.resolution.height, vertical.resolution.height) }
    var totalBitRate: Int { horizontal.bitRate(quality) + vertical.bitRate(quality) }
    var label: String {
        let pair = horizontal == vertical ? horizontal.label : "H \(horizontal.label) / V \(vertical.label)"
        return pair + (quality == .standard ? "" : " \(quality.title)") + (log ? " Log" : "") + (hdr ? " HDR" : "")
    }

    static func choices(log: Bool, hdr: Bool = false) -> [Self] {
        guard !(log && hdr) else { return [] }
        var modes = [Self]()
        for h in Resolution.allCases {
            for v in Resolution.allCases {
                for a in rates {
                    for b in rates where max(a, b) % min(a, b) == 0 {
                        for q in EncodingQuality.allCases where !q.proRes {
                            modes.append(Self(h, a, v, b, quality: q, log: log, hdr: hdr))
                        }
                    }
                }
            }
        }
        return modes
    }

    /// The order is monotonic for every individual dimension, rate and quality.
    static func < (lhs: Self, rhs: Self) -> Bool {
        func score(_ p: Self) -> Int {
            let pixels = (p.horizontal.resolution == .uhd ? 4 : 1) * p.horizontal.fps
                + (p.vertical.resolution == .uhd ? 4 : 1) * p.vertical.fps
            return pixels * 10 + p.quality.rawValue
        }
        return score(lhs) == score(rhs) ? lhs.id < rhs.id : score(lhs) < score(rhs)
    }

    func fits(under ceiling: Self) -> Bool {
        log == ceiling.log && hdr == ceiling.hdr && quality.rawValue <= ceiling.quality.rawValue &&
            VideoSide.allCases.allSatisfy {
                self[$0].resolution <= ceiling[$0].resolution && self[$0].fps <= ceiling[$0].fps
            }
    }

    func bestAvailable(in supported: [Self]) -> Self? {
        if supported.contains(self) { return self }
        return supported.filter { $0.fits(under: self) }.max()
    }

    func nextLower(in supported: [Self]) -> Self? {
        let feasible = supported.filter { $0 != self && $0.fits(under: self) }
        if quality == .proResHQ {
            // Same framing and rate in HEVC first, then the safe default.
            for fallback in [CaptureProfile.mixed30, .hd30] where feasible.contains(fallback) { return fallback }
        }
        if quality == .proResLT {
            // These profiles have actually run at sustained rates. Avoid
            // retrying a saturated HEVC pair at the same sensor frequency.
            for fallback in [CaptureProfile(.uhd, 50, .hd, 50), .mixed30, .hd30] {
                if feasible.contains(fallback) { return fallback }
            }
        }
        // Prefer a cheaper second stream before compromising the primary one.
        if horizontal.resolution == .uhd && vertical.resolution == .uhd {
            var mixed = self
            mixed.vertical.resolution = .hd
            if feasible.contains(mixed) { return mixed }
        }
        if let matching = feasible.filter({ $0.horizontal.resolution == horizontal.resolution &&
            $0.vertical.resolution == vertical.resolution && $0.isPAL == isPAL &&
            $0.fps < fps && $0.quality == quality && $0.fps == $0.minimumFPS
        }).max(), fps > 30 { return matching }
        if let sameRate = feasible.filter({ $0.fps == fps && $0.minimumFPS == minimumFPS &&
            $0.quality == quality && ($0.horizontal.resolution != horizontal.resolution ||
                $0.vertical.resolution != vertical.resolution) }).max() { return sameRate }
        let limit = fps > 30 ? (isPAL ? 25 : 30) : fps
        let reduced = feasible.filter { candidate in
            candidate.fps <= limit && candidate.isPAL == isPAL &&
            (candidate.fps < fps || candidate.horizontal.resolution != horizontal.resolution ||
             candidate.vertical.resolution != vertical.resolution)
        }
        return reduced.max() ?? feasible.filter { $0.fps == fps && $0.minimumFPS == minimumFPS }.max()
            ?? feasible.max()
    }
}

/// The source clock is not locked to the nominal FPS. Quantize only the
/// interval between consecutive samples, never the age of the entire take.
/// The original PTS still goes to each writer, including after a real gap.
struct SensorCadence: Sendable {
    private(set) var tick: Int64 = 0

    /// Call after the first frame. Returns the number of missing intervals,
    /// or nil for a stale/duplicate sample. A rejection must not change phase.
    mutating func advance(elapsed: Double, fps: Int) -> Int? {
        guard fps > 0, elapsed.isFinite, elapsed > 0,
              let steps = Int64(exactly: (elapsed * Double(fps)).rounded(.toNearestOrAwayFromZero)),
              steps > 0, steps <= Int64.max - tick else { return nil }
        tick += steps
        return Int(steps - 1)
    }
}

/// The first accepted frame defines tick zero. Skipping deliberately unscheduled
/// ticks is distinct from losing a scheduled frame under encoder back-pressure.
struct FrameCadence: Sendable {
    let sourceRate: Int
    let targetRate: Int
    func accepts(_ tick: Int64) -> Bool {
        guard tick >= 0, targetRate > 0, sourceRate >= targetRate,
              sourceRate % targetRate == 0 else { return false }
        return tick % Int64(sourceRate / targetRate) == 0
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
        if profile.quality == .eco && !profile.isUHD && (width != 1920 || height != 1080) { return nil }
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
        let w = Double(profile[self].resolution.width)
        let h = Double(profile[self].resolution.height)
        return self == .horizontal ? Size2(w, h) : Size2(h, w)
    }
}
