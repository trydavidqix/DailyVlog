// Adapted from DualCam-Studio ThermalMonitor and StorageMonitor · MIT · bcea728349.
import AVFoundation

struct Conditions {
    var system: LoadLevel = .normal
    var camera: LoadLevel = .normal
    var availableBytes: Int64?
    var stabilized = false
    var rotation: SensorRotation = .right
    var secondaryRotation: SensorRotation?
    var hardwareCost: Float?
    var pressureCost: Float?
    var audioInput: MicrophoneChoice?
    var externalMic = false
    var bluetoothMic = false
    var bluetoothHQ = false
    var otherAudio = false
    var bluetoothStereo = false
    var headsetOutput = false
    var windActive = false
    var sensorZoom = 1.0
    var boost = false
    var stabilization = [String]()
    var iso: Float = 0
    var shutter: Double = 0
    var kelvin: Float = 0
    var tint: Float = 0
    var torch = false
    var load: LoadLevel { max(system, camera) }

    var caption: String {
        switch load {
        case .normal: return "Normal"
        case .elevated: return "Moderada"
        case .serious: return "Elevada"
        case .critical: return "Crítica"
        }
    }

    static func systemLoad() -> LoadLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .normal
        case .fair: return .elevated
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .serious
        }
    }

    static func cameraLoad(_ device: AVCaptureDevice) -> LoadLevel {
        switch device.systemPressureState.level {
        case .nominal: return .normal
        case .fair: return .elevated
        case .serious: return .serious
        case .critical, .shutdown: return .critical
        default: return .serious
        }
    }

    static func freeSpace() -> Int64? {
        let url = URL.documentsDirectory
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    func estimatedMinutes(_ profile: CaptureProfile) -> Int? {
        StorageBudget(profile: profile).estimatedMinutes(available: availableBytes)
    }
}
