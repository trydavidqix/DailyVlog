import Foundation

struct SegmentKey: Codable, Hashable, Sendable {
    let take: UUID
    let number: Int

    // Absent from 0.1/0.2 receipts. Never rename an existing recording.
    private enum Naming: String, Codable, Sendable { case dailyVlog }
    private let naming: Naming?
    var name: String { "\(naming == .dailyVlog ? "DailyVlog" : "AppCam")_\(take.uuidString)_\(number)" }

    init(take: UUID = UUID(), number: Int = 1) {
        self.init(take: take, number: number, naming: .dailyVlog)
    }

    private init(take: UUID, number: Int, naming: Naming?) {
        self.take = take
        self.number = number
        self.naming = naming
    }

    init?(name: String) {
        let parts = name.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 3, ["AppCam", "DailyVlog"].contains(parts[0]),
              let id = UUID(uuidString: String(parts[1])),
              let n = Int(parts[2]), n > 0 else { return nil }
        self.init(take: id, number: n, naming: parts[0] == "DailyVlog" ? .dailyVlog : nil)
        guard self.name == name else { return nil }
    }

    func videoName(_ side: VideoSide) -> String { "\(name)_\(side.rawValue).mov" }
    var next: SegmentKey { SegmentKey(take: take, number: number + 1, naming: naming) }
}

/// Aggregate counters only. A missing entry means a pre-0.2.0 receipt.
struct EncoderMetrics: Codable, Sendable {
    var direct = false
    var hardwareConfirmed = false
    var speedHint = false
    var peakHint: Bool?
    var strategy: String?
    var bufferLimitH = 0
    var bufferLimitV = 0
    var pendingLimit = 0
    var peakPending = 0
    var writerWaits = 0
    var compressionErrors = 0
    var rotation = 0
}

enum PhotoState: String, Codable, Sendable { case local, pending, saved, uncertain }

/// Persistent receipt. A writable MOV is only a candidate until it has been
/// reopened and its video and audio tracks have been checked individually.
struct Segment: Codable, Identifiable, Sendable {
    let id: SegmentKey
    let created: Date
    let profile: CaptureProfile?
    var written: [VideoSide] = []
    var playable: [VideoSide] = []
    var duration = 0.0
    var pairs = 0
    var horizontalFrames: Int?
    var verticalFrames: Int?
    var cameraMode: String?
    var droppedByGPU: Int?
    var droppedByEncoder: Int?
    var sourceGaps: Int?
    var encoding: EncoderMetrics?
    var effectiveVerticalFPS: Double { duration > 0 ? Double(verticalFrames ?? pairs) / duration : 0 }
    var effectiveHorizontalFPS: Double { duration > 0 ? Double(horizontalFrames ?? pairs) / duration : 0 }
    var cameraLosses = 0
    var rejectedPairs = 0
    var discontinuity = false
    var soundPackets = 0
    var scaledSide: VideoSide?
    var enlargedOutputs: [VideoSide]?
    var pauses: Int?
    var audioGaps: Int?
    var actualSource: String?
    var reason: String?
    var issues: [String] = []
    var exported: [VideoSide: PhotoState] = [:]
    var inspected = false

    var isComplete: Bool {
        inspected && pairs > 0 && soundPackets > 0 && issues.isEmpty &&
        VideoSide.allCases.allSatisfy { written.contains($0) && playable.contains($0) }
    }
    // A delegate drop and a gap in input timestamps can describe the same frame.
    var sensorLosses: Int { max(cameraLosses, sourceGaps ?? 0) }
    var lossCount: Int { sensorLosses + rejectedPairs }
    var effectiveFPS: Double { duration > 0 ? Double(pairs) / duration : 0 }

    mutating func note(_ problem: String) {
        if !issues.contains(problem) { issues.append(problem) }
    }
}
