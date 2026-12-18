import Foundation

enum CaptureKind: String, CaseIterable, Identifiable {
    case photo = "Foto", video = "Vídeo"
    var id: String { rawValue }
}

enum Lens: String, CaseIterable, Hashable, Identifiable, Sendable {
    case ultra, main, tele, front
    var id: String { rawValue }
    var name: String {
        switch self {
        case .ultra: return "Ultra grande angular"
        case .main: return "Principal"
        case .tele: return "Teleobjetiva"
        case .front: return "Frontal"
        }
    }
}

struct CameraRoute: Hashable, Identifiable, Sendable {
    var primary: Lens
    var secondary: Lens?
    var isMulti: Bool { secondary != nil }
    var id: String { primary.rawValue + "-" + (secondary?.rawValue ?? "single") }
    static let rear = Self(primary: .main)
    var label: String {
        if let secondary { return primary.name + " + " + secondary.name }
        return primary.name
    }
}

enum CameraPhase: Equatable {
    case offline, configuring, ready, snapshot, arming, recording, pausing, paused, resuming, closing, adapting, checking, failed

    var takesInput: Bool { self == .ready || self == .recording || self == .paused }
    var canStop: Bool { [.arming, .recording, .pausing, .paused, .resuming, .adapting].contains(self) }
    var isBusy: Bool { [.snapshot, .arming, .recording, .pausing, .paused, .resuming, .closing, .adapting, .checking].contains(self) }

    var caption: String {
        switch self {
        case .offline: return "Câmara desligada"
        case .configuring: return "A preparar a câmara"
        case .snapshot: return "A guardar as fotos"
        case .ready: return "Pronto"
        case .arming: return "A sincronizar"
        case .recording: return "A gravar"
        case .pausing: return "A sincronizar a pausa"
        case .paused: return "Em pausa"
        case .resuming: return "A retomar"
        case .closing: return "A fechar os vídeos"
        case .adapting: return "A reduzir a qualidade"
        case .checking: return "A verificar os vídeos"
        case .failed: return "Câmara indisponível"
        }
    }
}

struct CameraState {
    var phase: CameraPhase = .offline
    var profile: CaptureProfile = .mixed30
    var route: CameraRoute = .rear
    var kind: CaptureKind = .video
    var horizontalFPS: Double = 0
    var verticalFPS: Double = 0
    var lossDetail: String?
    var previewRate: Int {
        if conditions.load >= .serious || profile.quality == .eco { return 12 }
        if phase.isBusy && (profile.isUHD || route.isMulti) { return profile.fps >= 50 ? 15 : 20 }
        return 30
    }
    var capabilities = CameraCapabilities()
    var controls = Controls()
    var conditions = Conditions()
    var elapsed: Double = 0
    var losses = 0
    var actualFPS: Double = 0
    var part = 1
    var message: String?
    var sourceSize: String?
    var scaledSide: VideoSide?
    var enlargedOutputs = Set<VideoSide>()
    var framing = FrameAdjustments()
    var minimumCrop = [VideoSide: Double]()
    var correctHorizon = false
    var guideEnabled = false
    var levelAngle: Double?
    var motionAvailable = false
    var movement: MotionIntensity?
    var activeTargets = [VideoSide: SubjectBox]()
    var followEnabled = false
    var showHistogram = true
    var histogram: [Double] = []
    var scene = SceneLight.balanced
    var subjects = [VideoSide: [SubjectBox]]()
    var tracking = [VideoSide: FollowState]()
    var videoReady = false
    var audioReady = false
    var audioLevel: Float = 0
    var audioClipped = false
    /// The take being recorded. Stable across profile parts.
    var take: UUID?
    /// Set once a take is checked and on disk, for the review sheet.
    var finishedTake: UUID?
    /// Timelapse speed for the next take, or nil for real time.
    var timelapse: Int?

    var canStart: Bool {
        guard phase == .ready, videoReady, conditions.load < .critical else { return false }
        if kind == .photo { return (conditions.availableBytes ?? 0) > 80_000_000 }
        guard audioReady else { return false }
        return StorageBudget(profile: profile).canStart(available: conditions.availableBytes)
    }

    var readiness: String? {
        guard phase == .ready else { return nil }
        if conditions.load == .critical { return "Temperatura ou pressão crítica. Aguarda antes de gravar." }
        guard let bytes = conditions.availableBytes else { return "Espaço disponível por confirmar." }
        if kind == .photo {
            if bytes <= 80_000_000 { return "Liberta espaço para as duas fotos." }
            return videoReady ? nil : "À espera de imagem…"
        }
        if !StorageBudget(profile: profile).canStart(available: bytes) { return "Liberta espaço para os dois vídeos." }
        if !videoReady { return "À espera de imagem…" }
        if !audioReady { return "À espera de áudio…" }
        return nil
    }
}
