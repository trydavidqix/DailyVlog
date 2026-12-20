import Foundation

/// A run measures one fixed quality and duration. No rate or route fallback.
struct HDPlan: Equatable, Sendable {
    enum Cameras: String, CaseIterable, Sendable {
        case both = "Ambos os modos", rear = "Principal", pair = "Traseira + frontal"
    }
    enum Rate: String, CaseIterable, Sendable {
        case both = "30 e 60", thirty = "30", sixty = "60"
    }
    static let durations = [60, 300, 900, 1800, 3600]
    var cameras = Cameras.both
    var rate = Rate.both
    var seconds = 60
    var quality = EncodingQuality.high
    var layout = OutputLayout.hv
    var pause = false

    struct Step: Equatable, Sendable {
        let multi: Bool
        let profile: CaptureProfile
        let seconds: Int
        let pause: Bool
    }

    var steps: [Step] {
        guard Self.durations.contains(seconds), quality == .high || quality == .standard else { return [] }
        let rates = rate == .both ? [30, 60] : [rate == .thirty ? 30 : 60]
        let routes = cameras == .both ? [false, true] : [cameras == .pair]
        return rates.flatMap { fps in
            routes.map { multi in
                let profile = CaptureProfile(.hd, fps, .hd, fps, quality: quality)
                return Step(multi: multi, profile: profile.withLayout(multi ? layout : .hv),
                            seconds: seconds, pause: pause)
            }
        }
    }

    var requiredSpace: Int64? {
        steps.compactMap { StorageBudget(profile: $0.profile).trialBytes(seconds: $0.seconds) }.max()
    }
}

/// A passing run concerns the recorded files. Preview smoothness, composition
/// and perceptual lip sync need visual review, even with identical PCM.
struct HDMeasurement {
    var fpsA: Double
    var fpsB: Double
    var framesA: Int
    var framesB: Int
    var duration: Double
    var maxOffsetMS: Double
    var losses: Int
    var audioGaps: Int?
    var peak: Float?
    var load: LoadLevel
    var pauseCount: Int?
    var filesOK: Bool

    func problem(for step: HDPlan.Step) -> String? {
        let fps = Double(step.profile.fps)
        if load >= .serious { return "Temperatura ou pressão alta" }
        if losses != 0 { return "Perda de quadros" }
        if !(duration >= Double(step.seconds) - 0.1) { return "Duração incompleta" }
        if pauseCount != (step.pause ? 1 : 0) { return "Pausa ou retomada incompleta" }
        if framesA <= 0 || framesA != framesB || ![fpsA, fpsB].allSatisfy({ abs($0 / fps - 1) <= 0.005 }) {
            return "Cadência fora da meta"
        }
        if audioGaps != 0 || !(maxOffsetMS <= 1000 / fps) { return "Descontinuidade ou desvio de áudio e vídeo" }
        guard let peak, peak.isFinite else { return "Áudio diferente ou não verificado" }
        if peak <= 0 { return "Sem sinal de áudio" }
        if peak >= 1 { return "Risco de saturação do áudio" }
        return filesOK ? nil : "Revisar arquivos, formato ou intervalos"
    }
}

/// Compare independent attempts only in matching conditions. A failed
/// attempt breaks the streak. A second result from the same run never counts.
struct HDEvidence: Codable, Equatable {
    let run: UUID
    let scenario: String
    let passed: Bool

    static func confirmed(_ latest: Self, previous: [Self]) -> Bool {
        guard latest.passed else { return false }
        return previous.last { $0.scenario == latest.scenario && $0.run != latest.run }?.passed == true
    }
}

/// Hold just one presentation timestamp per frame from A until B is scanned.
/// Nothing from the timeline is written to the report except the maximum.
struct HDTimeline {
    private var reference = [Double]()
    private var cursor = 0
    private var maximum = 0.0

    mutating func add(_ time: Double, side: VideoSide) {
        if side == .horizontal {
            reference.append(time)
        } else {
            if reference.indices.contains(cursor) {
                maximum = max(maximum, abs(reference[cursor] - time) * 1000)
            }
            cursor += 1
        }
    }

    var maxDifferenceMS: Double? {
        cursor > 0 && cursor == reference.count && maximum.isFinite ? maximum : nil
    }
}
