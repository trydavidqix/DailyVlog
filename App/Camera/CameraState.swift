import Foundation

enum CameraPhase: Equatable {
    case offline, configuring, ready, arming, recording, closing, adapting, checking, failed

    var takesInput: Bool { self == .ready || self == .recording }
    var canStop: Bool { self == .arming || self == .recording || self == .adapting }
    var isBusy: Bool { [.arming, .recording, .closing, .adapting, .checking].contains(self) }

    var caption: String {
        switch self {
        case .offline: return "Câmara desligada"
        case .configuring: return "A preparar a câmara"
        case .ready: return "Pronto"
        case .arming: return "A sincronizar"
        case .recording: return "A gravar"
        case .closing: return "A fechar os vídeos"
        case .adapting: return "A reduzir a qualidade"
        case .checking: return "A verificar os vídeos"
        case .failed: return "Câmara indisponível"
        }
    }
}

struct CameraState {
    var phase: CameraPhase = .offline
    var profile: CaptureProfile = .hd30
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
    var videoReady = false
    var audioReady = false
    var audioLevel: Float = 0

    var canStart: Bool {
        guard phase == .ready, videoReady, audioReady, conditions.load < .critical else { return false }
        return StorageBudget(profile: profile).canStart(available: conditions.availableBytes)
    }

    var readiness: String? {
        guard phase == .ready else { return nil }
        if conditions.load == .critical { return "Temperatura ou pressão crítica. Aguarda antes de gravar." }
        guard let bytes = conditions.availableBytes else { return "Espaço disponível por confirmar." }
        if !StorageBudget(profile: profile).canStart(available: bytes) { return "Liberta espaço para os dois vídeos." }
        if !videoReady { return "À espera de imagem…" }
        if !audioReady { return "À espera de áudio…" }
        return nil
    }
}
