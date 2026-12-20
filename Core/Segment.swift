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

/// Snapshot the exact sides covered by the user's decision before any Photos request.
struct OriginalExport: Equatable, Sendable {
    let id: SegmentKey
    let requestedSide: VideoSide?
    let sides: [VideoSide]
    let uncertain: [VideoSide]

    init(_ segment: Segment, side: VideoSide? = nil) {
        id = segment.id
        requestedSide = side
        sides = VideoSide.allCases.filter {
            (side == nil || side == $0) && segment.playable.contains($0) &&
            segment.exported[$0] != .saved && segment.exported[$0] != .pending
        }
        uncertain = sides.filter { segment.exported[$0] == .uncertain }
    }

    @MainActor
    func deliver(confirmUncertain: Bool,
                 update: (VideoSide, PhotoState) async throws -> Void,
                 copy: (VideoSide) async throws -> Void) async -> [VideoSide: PhotoState] {
        guard uncertain.isEmpty || confirmUncertain else { return [:] }
        var results: [VideoSide: PhotoState] = [:]
        for side in sides {
            var copied = false
            var pending = false
            do {
                try await update(side, .pending)
                pending = true
                try await copy(side)
                copied = true
                try await update(side, .saved)
                results[side] = .saved
            } catch {
                let state: PhotoState = copied || uncertain.contains(side) ? .uncertain : .local
                if pending { try? await update(side, state) }
                results[side] = state
            }
        }
        return results
    }
}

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
    var cameraLabels: [VideoSide: String]?

    func outputTitle(_ side: VideoSide) -> String {
        let orientation = profile?.layout[side] ?? side
        if let source = cameraLabels?[side] { return "\(source) · \(orientation.ratio)" }
        if let profile, profile.layout != .hv {
            return "\(side == .horizontal ? "A" : "B") · \(orientation.ratio)"
        }
        return orientation.ratio
    }
    var droppedByGPU: Int?
    var droppedByEncoder: Int?
    var sourceGaps: Int?
    var encoding: EncoderMetrics?
    var pressureHistory: PressureHistory?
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
    /// Timelapse speed. Absent from receipts of normal recordings.
    var timelapse: Int?

    /// A playable side is not evidence that the other original reached Photos.
    var originalsSaved: Bool {
        !playable.isEmpty && VideoSide.allCases.allSatisfy { exported[$0] == .saved }
    }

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

/// Freeze the destructive scope and warning shown in either confirmation dialog.
struct TakeDeletion: Equatable, Sendable {
    let takes: Set<UUID>
    let parts: Set<SegmentKey>
    let needsWarning: Bool

    init?(takes: Set<UUID>, segments: [Segment]) {
        let selected = segments.filter { takes.contains($0.id.take) }
        guard !takes.isEmpty, Set(selected.map(\.id.take)) == takes else { return nil }
        self.takes = takes
        parts = Set(selected.map(\.id))
        needsWarning = selected.contains { !$0.originalsSaved }
    }
}

/// Project → scene → numbered takes. A pure value persisted as one JSON file
/// beside the receipts. It never names or moves a recording on disk.
struct ProjectBook: Codable, Equatable, Sendable {
    struct Trim: Codable, Equatable, Sendable {
        var start: Double
        var end: Double
        /// Nil means the range is empty or invalid for that duration.
        func clamped(to duration: Double) -> Trim? {
            guard start.isFinite, end.isFinite, duration.isFinite, duration > 0 else { return nil }
            let lo = min(max(0, start), duration), hi = min(max(0, end), duration)
            guard hi - lo >= 0.1 else { return nil }
            return Trim(start: lo, end: hi)
        }
        func isFull(_ duration: Double) -> Bool { start <= 0.01 && end >= duration - 0.01 }
    }

    struct Scene: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        var name: String
        let created: Date
        /// Numbers are never reused after a delete. Exported names stay unique.
        var nextTake: Int
    }

    struct Project: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        var name: String
        let created: Date
        var scenes: [Scene]
    }

    struct Entry: Codable, Equatable, Sendable {
        let scene: UUID
        let number: Int
        var favorite: Bool
        /// Non-destructive, per part number. Originals are never rewritten.
        var trims: [Int: Trim]
    }

    static let defaultProject = "O meu projeto"
    static let defaultScene = "Sem título"

    private(set) var projects: [Project]
    private(set) var activeScene: UUID
    private(set) var takes: [String: Entry]

    init(now: Date = Date()) {
        let scene = Scene(id: UUID(), name: Self.defaultScene, created: now, nextTake: 1)
        projects = [Project(id: UUID(), name: Self.defaultProject, created: now, scenes: [scene])]
        activeScene = scene.id
        takes = [:]
    }

    static func takeLabel(_ number: Int) -> String { String(format: "Take %03d", number) }

    func project(of scene: UUID) -> Project? {
        projects.first { $0.scenes.contains { $0.id == scene } }
    }

    func scene(_ id: UUID) -> Scene? {
        for project in projects {
            if let match = project.scenes.first(where: { $0.id == id }) { return match }
        }
        return nil
    }

    var activeProject: Project? { project(of: activeScene) }

    var activeTitle: String {
        guard let project = activeProject, let scene = scene(activeScene) else { return Self.defaultProject }
        return "\(project.name) / \(scene.name)"
    }

    func entry(_ take: UUID) -> Entry? { takes[take.uuidString] }

    /// Active scene first, then the rest by recording time. Older takes have no entry.
    func visibleTakes(in segments: [Segment], favoritesOnly: Bool) -> [UUID] {
        var seen = Set<UUID>()
        let ids = segments.sorted { $0.created > $1.created }
            .compactMap { seen.insert($0.id.take).inserted ? $0.id.take : nil }
            .filter { !favoritesOnly || entry($0)?.favorite == true }
        let active = ids.filter { entry($0)?.scene == activeScene }
            .sorted { (entry($0)?.number ?? 0) > (entry($1)?.number ?? 0) }
        return active + ids.filter { entry($0)?.scene != activeScene }
    }

    func title(of take: UUID) -> String? {
        guard let entry = entry(take), let scene = scene(entry.scene), let project = project(of: entry.scene) else {
            return nil
        }
        return "\(project.name) / \(scene.name) / \(Self.takeLabel(entry.number))"
    }

    /// Takes of one scene in recording order.
    func takes(in scene: UUID) -> [(take: UUID, entry: Entry)] {
        var result: [(take: UUID, entry: Entry)] = []
        for (key, entry) in takes where entry.scene == scene {
            if let id = UUID(uuidString: key) { result.append((take: id, entry: entry)) }
        }
        return result.sorted { $0.entry.number < $1.entry.number }
    }

    /// Idempotent. A take keeps its first number across every part.
    @discardableResult
    mutating func begin(take: UUID) -> Entry {
        if let existing = entry(take) { return existing }
        normalize()
        let (p, s) = index(of: activeScene) ?? (0, 0)
        let number = projects[p].scenes[s].nextTake
        projects[p].scenes[s].nextTake = number + 1
        let entry = Entry(scene: projects[p].scenes[s].id, number: number, favorite: false, trims: [:])
        takes[take.uuidString] = entry
        return entry
    }

    @discardableResult
    mutating func addProject(named name: String, now: Date = Date()) -> UUID {
        let scene = Scene(id: UUID(), name: Self.defaultScene, created: now, nextTake: 1)
        projects.append(Project(id: UUID(), name: Self.clean(name, fallback: Self.defaultProject),
                                created: now, scenes: [scene]))
        activeScene = scene.id
        return scene.id
    }

    @discardableResult
    mutating func addScene(named name: String, to project: UUID, now: Date = Date()) -> UUID? {
        guard let p = projects.firstIndex(where: { $0.id == project }) else { return nil }
        let scene = Scene(id: UUID(), name: Self.clean(name, fallback: Self.defaultScene), created: now, nextTake: 1)
        projects[p].scenes.append(scene)
        activeScene = scene.id
        return scene.id
    }

    mutating func activate(scene: UUID) {
        if index(of: scene) != nil { activeScene = scene }
    }

    mutating func renameProject(_ id: UUID, to name: String) {
        guard let p = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[p].name = Self.clean(name, fallback: projects[p].name)
    }

    mutating func renameScene(_ id: UUID, to name: String) {
        guard let found = index(of: id) else { return }
        let (p, s) = found
        projects[p].scenes[s].name = Self.clean(name, fallback: projects[p].scenes[s].name)
    }

    /// Only an empty scene can go. The last scene of the book is kept.
    @discardableResult
    mutating func removeScene(_ id: UUID) -> Bool {
        guard let found = index(of: id), takes.values.allSatisfy({ $0.scene != id }),
              projects.reduce(0, { $0 + $1.scenes.count }) > 1 else { return false }
        let (p, s) = found
        projects[p].scenes.remove(at: s)
        if projects[p].scenes.isEmpty { projects.remove(at: p) }
        normalize()
        return true
    }

    mutating func setFavorite(_ take: UUID, _ value: Bool) {
        takes[take.uuidString]?.favorite = value
    }

    mutating func setTrim(_ take: UUID, part: Int, _ trim: Trim?) {
        takes[take.uuidString]?.trims[part] = trim
    }

    mutating func remove(take: UUID) {
        takes[take.uuidString] = nil
    }

    /// Repair a hand-edited or partially written file without losing takes.
    mutating func normalize(now: Date = Date()) {
        projects.removeAll { $0.scenes.isEmpty }
        if projects.isEmpty {
            let fresh = ProjectBook(now: now)
            projects = fresh.projects
            activeScene = fresh.activeScene
        }
        if index(of: activeScene) == nil, let first = projects.first?.scenes.first { activeScene = first.id }
        for (p, project) in projects.enumerated() {
            for (s, scene) in project.scenes.enumerated() {
                let highest = takes.values.filter { $0.scene == scene.id }.map(\.number).max() ?? 0
                if scene.nextTake <= highest { projects[p].scenes[s].nextTake = highest + 1 }
            }
        }
    }

    private func index(of scene: UUID) -> (Int, Int)? {
        for (p, project) in projects.enumerated() {
            if let s = project.scenes.firstIndex(where: { $0.id == scene }) { return (p, s) }
        }
        return nil
    }

    private static func clean(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(60))
    }
}
