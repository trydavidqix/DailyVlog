// Optional, explicitly started on-device validation. Only aggregate metrics are
// retained. The capture engine reuses its regular camera, GPU, audio and writers.
import AVFoundation
import SwiftUI
import UIKit

/// Compressed AVAssetReader outputs also carry empty edit markers (see
/// AVAssetReaderOutput.h). Only media samples have a presentation timestamp.
enum VideoSampleTimes {
    static func forEach(in buffer: CMSampleBuffer, _ visit: (Double) -> Void) throws {
        let count = CMSampleBufferGetNumSamples(buffer)
        guard count > 0 else { return }
        guard CMSampleBufferDataIsReady(buffer) else {
            throw RecordingError.storage("Amostra de vídeo indisponível.")
        }
        for index in 0..<count {
            var info = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
            guard CMSampleBufferGetSampleTimingInfo(buffer, at: index, timingInfoOut: &info) == noErr,
                  info.presentationTimeStamp.isNumeric, info.presentationTimeStamp.seconds.isFinite else {
                throw RecordingError.storage("Tempo de imagem inválido.")
            }
            visit(info.presentationTimeStamp.seconds)
        }
    }
}

struct TrialTrack: Codable, Sendable {
    let width: Int
    let height: Int
    let frames: Int
    let fps: Double
    let seconds: Double
    let startDeltaMs: Double
    let endDeltaMs: Double
    let maxFrameGapMs: Double
    let timestampsIncrease: Bool
    var codec: UInt32?
    var bytes: Int64?
    var logTag: Bool?
    var startMs: Double?
    var audioSampleRate: Int?
    var audioChannels: Int?
    var longIntervals: Int?
    var firstLongIntervalAt: Double?
}

struct TrialResult: Codable, Sendable {
    var profile: String
    var status: String
    var primary: TrialTrack?
    var secondary: TrialTrack?
    var sourceSize: String?
    var enlarged: String?
    var encoding: EncoderMetrics?
    var sensorDrops = 0
    var sensorIntervalsMissing = 0
    var writerDrops = 0
    var gpuDrops = 0
    var otherDrops = 0
    var issueCount = 0
    var thermal = 0
    var pressure = 0
    var filesRemoved = true
    var route: String?
    var secondsRequested: Int?
    var batteryStart: Int?
    var batteryEnd: Int?
    var charging: Bool?
    var peakThermal: Int?
    var peakPressure: Int?
    var stabilization: [String]?
    var availableStabilization: [String]?
    var hardwareCost: Float?
    var pressureCost: Float?
    var spaceAtStart: Int64?
    var pauseCount: Int?
    var otherAudioAtStart: Bool?
    var otherAudioDuring: Bool?
    var otherAudioAtEnd: Bool?
    var input: String?
    var outputBluetooth: String?
    var wind: Bool?
    var cropTest: Bool?
    var zoomAcknowledged: [String]?
    var timeGapsInAudio: Int?
    var subjectObserved: Bool?
    var movement: Int?
    var lightRange: [String]?
    var maxRoll: Double?
    var trackingPolls: Int?
    var visionPolls: Int?
    var maxPairSkewMS: Double?
    var matchedPCMPeak: Float?
    var verifiedProfile: Bool?
    var enlargedChannels: [String]?
    var calibrationIssue: String?

    // A minor timing irregularity or a thermal stop is not a hardware limit.
    var sustainedOverload: Bool {
        guard status == "review", filesRemoved, issueCount == 0,
              thermal < LoadLevel.serious.rawValue, pressure < LoadLevel.serious.rawValue,
              let primary, let secondary, min(primary.seconds, secondary.seconds) >= 3.5 else { return false }
        let refused = writerDrops + gpuDrops
        return refused > 0 && Double(refused) / Double(max(1, primary.frames + refused)) > 0.05
    }
}

struct TrialReport: Codable {
    var state = "ready"
    var requested: String?
    var sequence: Int?
    var note: String?
    var elapsedSeconds: Int?
    var drops: Int?
    var thermal: Int?
    var pressure: Int?
    var results: [TrialResult] = []
    var platform = "physical"
    var build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    var logSensorFormats = [UInt32]()
    var supportedRoutes = [String]()
    var availableProfiles = [String]()
    var logAvailable = false
    var native2x = false
    var otherAudioBeforeCapture: Bool?
    var trackerRequested: Bool?

    static var url: URL { URL.cachesDirectory.appendingPathComponent("AppCam-Check.json") }
    static var suiteURL: URL { URL.cachesDirectory.appendingPathComponent("DailyVlog-Suite.json") }
    static var proURL: URL { URL.cachesDirectory.appendingPathComponent("AppCam-Pro-Check.json") }

    /// Reuse only results for the same encoder paths and primary rear camera.
    /// A new check starts with an empty report so it can remeasure all profiles.
    static func restrictedModes() -> Set<String> {
        let limits = EncoderSurvey.load()?.overloaded ?? []
        var all = limits
        for location in [url, proURL] {
            guard let data = try? Data(contentsOf: location),
                  let report = try? JSONDecoder().decode(Self.self, from: data),
                  report.state == "done", let build = report.build,
                  let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  EncoderSurvey.accepts(build: build, current: current, pro: location == proURL) else { continue }
            all.formUnion(report.results.filter(\.sustainedOverload).map(\.profile))
        }
        return all
    }
}

final class TrialSession: @unchecked Sendable {
    private let durationLock = NSLock()
    private var duration = 10
    private var cancelled = false
    let calibration: Bool
    var interrupted: Bool {
        durationLock.lock()
        defer { durationLock.unlock() }
        return cancelled
    }
    func interrupt() {
        durationLock.lock()
        cancelled = true
        durationLock.unlock()
    }
    var seconds: Int {
        get { durationLock.lock(); defer { durationLock.unlock() }; return duration }
        set { durationLock.lock(); duration = newValue; durationLock.unlock() }
    }
    var allowsAnalysis: Bool { true }
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("AppCam-Check", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let completed: @MainActor (TrialResult) -> Void

    init(seconds: Int = 10, calibration: Bool = false, completed: @escaping @MainActor (TrialResult) -> Void) {
        self.calibration = calibration
        self.duration = seconds
        self.completed = completed
    }

    static func removeInterruptedChecks() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AppCam-Check", isDirectory: true)
        let fm = FileManager.default
        for item in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            if UUID(uuidString: item.lastPathComponent) != nil { try? fm.removeItem(at: item) }
        }
    }

    func prepare() throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        return folder
    }

    private func track(_ url: URL, fps: Int, side: VideoSide, timeline: inout HDTimeline) async throws -> TrialTrack {
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard video.count == 1, audio.count == 1 else { throw RecordingError.audio("Pistas em falta.") }
        let v = video[0]
        let videoTime = try await v.load(.timeRange)
        let audioTime = try await audio[0].load(.timeRange)
        let size = try await v.load(.naturalSize)
        let descriptions = try await v.load(.formatDescriptions)
        guard let format = descriptions.first else { throw RecordingError.storage("Vídeo sem formato.") }
        let codec = CMFormatDescriptionGetMediaSubType(format)
        var logTag: Bool?
        if #available(iOS 17.2, *) {
            logTag = descriptions.contains { desc in
                guard let label = CMFormatDescriptionGetExtension(desc,
                    extensionKey: kCMFormatDescriptionExtension_LogTransferFunction) else { return false }
                return CFEqual(label, kCVImageBufferLogTransferFunction_AppleLog)
            }
        }
        let fileBytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map { Int64($0) }
        let audioDescriptions = try await audio[0].load(.formatDescriptions)
        guard let pcm = audioDescriptions.first(where: { CMFormatDescriptionGetMediaSubType($0) == kAudioFormatLinearPCM }),
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(pcm)?.pointee,
              stream.mSampleRate.isFinite, stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else {
            throw RecordingError.audio("Pista PCM em falta.")
        }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: v, outputSettings: nil)
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { throw RecordingError.capacity("Pista não suportada.") }
        reader.add(out)
        guard reader.startReading() else { throw RecordingError.capacity("Falha de leitura.") }
        var frames = 0
        var last: Double?
        var maximum = 0.0
        var longIntervals = 0
        var firstLongIntervalAt: Double?
        var ordered = true
        var reading = true
        while reading {
            if interrupted { throw CancellationError() }
            try autoreleasepool {
                guard let sample = out.copyNextSampleBuffer() else { reading = false; return }
                try VideoSampleTimes.forEach(in: sample) { time in
                    if let last {
                        maximum = max(maximum, time - last)
                        if time - last >= 1.5 / Double(fps) {
                            longIntervals += 1
                            if firstLongIntervalAt == nil { firstLongIntervalAt = last - videoTime.start.seconds }
                        }
                        if time <= last { ordered = false }
                    }
                    if calibration { timeline.add(time, side: side) }
                    last = time
                    frames += 1
                }
            }
        }
        let seconds = videoTime.duration.seconds
        guard reader.status == .completed, seconds.isFinite, seconds > 0, frames > 0,
              audioTime.duration.isNumeric, audioTime.duration > .zero else {
            throw RecordingError.capacity("Pistas incompletas.")
        }
        return TrialTrack(width: Int(size.width), height: Int(size.height), frames: frames,
            fps: Double(frames) / seconds, seconds: seconds,
            startDeltaMs: 1000 * CMTimeSubtract(audioTime.start, videoTime.start).seconds,
            endDeltaMs: 1000 * CMTimeSubtract(audioTime.end, videoTime.end).seconds,
            maxFrameGapMs: 1000 * maximum, timestampsIncrease: ordered, codec: codec,
            bytes: fileBytes, logTag: logTag, startMs: videoTime.start.seconds * 1000,
            audioSampleRate: Int(stream.mSampleRate), audioChannels: Int(stream.mChannelsPerFrame),
            longIntervals: longIntervals, firstLongIntervalAt: firstLongIntervalAt)
    }

    func inspect(_ original: Segment?, profile: CaptureProfile, conditions: Conditions, issue: Bool) async -> TrialResult {
        var result = TrialResult(profile: profile.label, status: "incomplete")
        result.secondsRequested = seconds
        result.thermal = conditions.system.rawValue
        result.stabilization = conditions.stabilization
        result.hardwareCost = conditions.hardwareCost
        result.pressureCost = conditions.pressureCost
        result.otherAudioAtEnd = conditions.otherAudio
        result.wind = conditions.windActive
        result.input = conditions.audioInput?.rawValue
        result.outputBluetooth = conditions.bluetoothHQ ? "HQ" :
            (conditions.bluetoothStereo ? "A2DP" : (conditions.headsetOutput ? "HFP" : nil))
        result.pressure = conditions.camera.rawValue
        if let original {
            result.encoding = original.encoding
            result.pauseCount = original.pauses ?? 0
            result.timeGapsInAudio = original.audioGaps
            result.sensorDrops = original.cameraLosses
            result.sensorIntervalsMissing = original.sourceGaps ?? 0
            result.writerDrops = original.droppedByEncoder ?? 0
            result.gpuDrops = original.droppedByGPU ?? 0
            result.otherDrops = max(0, original.rejectedPairs - result.writerDrops - result.gpuDrops)
            result.issueCount = original.issues.count
            result.enlarged = original.scaledSide?.rawValue
            if calibration {
                result.verifiedProfile = original.profile == profile
                result.enlargedChannels = original.enlargedOutputs?.map(\.rawValue)
            }
            result.sourceSize = original.actualSource
            var timeline = HDTimeline()
            result.primary = try? await track(folder.appendingPathComponent(original.id.videoName(.horizontal)),
                                              fps: profile.horizontal.fps, side: .horizontal, timeline: &timeline)
            result.secondary = try? await track(folder.appendingPathComponent(original.id.videoName(.vertical)),
                                                fps: profile.vertical.fps, side: .vertical, timeline: &timeline)
            result.maxPairSkewMS = timeline.maxDifferenceMS
            if calibration, !interrupted, original.written.count == 2, result.primary != nil, result.secondary != nil {
                let a = folder.appendingPathComponent(original.id.videoName(.horizontal))
                let b = folder.appendingPathComponent(original.id.videoName(.vertical))
                result.matchedPCMPeak = try? await VerifiedAudioExport.calibrationPeak(a, b) { self.interrupted }
            }
            if let h = result.primary, let v = result.secondary, original.written.count == 2, !issue {
                let minimum = seconds == 10 ? 8.0 : Double(seconds) - 0.1
                let aligned = [(h, profile.horizontal), (v, profile.vertical)].allSatisfy { track, mode in
                    let tolerance = 1000 / Double(mode.fps) + 2
                    return track.timestampsIncrease && track.longIntervals == 0 && track.seconds >= minimum &&
                        track.maxFrameGapMs <= tolerance * 1.5 && abs(track.startDeltaMs) <= tolerance &&
                        abs(track.endDeltaMs) <= tolerance && (track.bytes ?? 0) > 0
                }
                let rate = abs(h.fps / Double(profile.horizontal.fps) - 1) <= 0.02 &&
                    abs(v.fps / Double(profile.vertical.fps) - 1) <= 0.02
                let dimensions = Size2(Double(h.width), Double(h.height)) == VideoSide.horizontal.size(for: profile) &&
                    Size2(Double(v.width), Double(v.height)) == VideoSide.vertical.size(for: profile)
                let codecs = profile != .mixedPro ||
                    (h.codec == kCMVideoCodecType_HEVC && v.codec == kCMVideoCodecType_AppleProRes422LT)
                let logVerified = !profile.log || (h.logTag == true && v.logTag == true &&
                    h.codec == kCMVideoCodecType_HEVC && v.codec == kCMVideoCodecType_HEVC)
                let pairTolerance = 1000 / Double(profile.minimumFPS) + 2
                let hStart = h.startMs ?? 0, vStart = v.startMs ?? 0
                let hEnd = hStart + 1000 * h.seconds, vEnd = vStart + 1000 * v.seconds
                let pairAligned = abs(hStart - vStart) <= pairTolerance && abs(hEnd - vEnd) <= pairTolerance &&
                    h.audioSampleRate == v.audioSampleRate && h.audioChannels == v.audioChannels &&
                    abs((hStart + h.startDeltaMs) - (vStart + v.startDeltaMs)) <= pairTolerance &&
                    abs((hEnd + h.endDeltaMs) - (vEnd + v.endDeltaMs)) <= pairTolerance
                result.status = aligned && pairAligned && rate && dimensions && codecs && logVerified &&
                    original.issues.isEmpty && original.lossCount == 0 &&
                    result.sensorIntervalsMissing == 0 ? "passed" : "review"
            }
        }
        if FileManager.default.fileExists(atPath: folder.path) { try? FileManager.default.removeItem(at: folder) }
        result.filesRemoved = !FileManager.default.fileExists(atPath: folder.path)
        return result
    }
}

struct TrialStep {
    var profile: CaptureProfile
    var route: CameraRoute = .rear
    var seconds = 10
    var exerciseCrop = false
    var pause = false

    static func calibration(_ plan: HDPlan) -> [TrialStep] {
        plan.steps.map {
            TrialStep(profile: $0.profile, route: $0.multi ? CameraRoute(primary: .main, secondary: .front) : .rear,
                      seconds: $0.seconds, pause: $0.pause)
        }
    }

    static func steps(for mode: String) -> [TrialStep] {
        let fifty = CaptureProfile(.uhd, 50, .hd, 50)
        let regular = [CaptureProfile.mixed30, fifty, .mixedPro]
        let one = regular.map { TrialStep(profile: $0, seconds: 60) }
        let long = [300, 900, 1800].map { TrialStep(profile: .mixedPro, seconds: $0) }
        switch mode {
        case "checks":
            return [
                TrialStep(profile: .hd30, exerciseCrop: true, pause: true),
                TrialStep(profile: .hd60),
                TrialStep(profile: .hd30, route: CameraRoute(primary: .front), exerciseCrop: true),
                TrialStep(profile: .hd30, route: CameraRoute(primary: .main, secondary: .front), exerciseCrop: true),
                TrialStep(profile: .hd30, route: CameraRoute(primary: .main, secondary: .ultra), exerciseCrop: true),
                TrialStep(profile: CaptureProfile(.uhd, 30, .hd, 30, log: true)),
                TrialStep(profile: .uhd30)
            ]
        case "one": return one
        case "long": return long
        case "five": return [long[0]]
        case "fifteen": return [long[1]]
        case "thirty": return [long[2]]
        case "endurance": return one + long
        case "full": return steps(for: "checks") + one + long
        case "pro": return [TrialStep(profile: .mixedPro)]
        case "fast": return [TrialStep(profile: CaptureProfile(.uhd, 60, .hd, 60)), TrialStep(profile: .uhd60)]
        case "standard": return [TrialStep(profile: .mixed30), TrialStep(profile: fifty)] + steps(for: "fast")
        default: return []
        }
    }
}

@MainActor
final class TrialCoordinator: ObservableObject {
    let calibration: HDPlan?
    let runID = UUID()
    @Published private(set) var releasing = false
    @Published private(set) var saved: [HDRecord] = []
    private var startPower: Bool?
    private var powerChanged = false
    private var plugged: Bool? {
        switch UIDevice.current.batteryState {
        case .unplugged: return false
        case .charging, .full: return true
        default: return nil
        }
    }
    @Published private(set) var report = TrialReport()
    @Published private(set) var camera = CameraState()
    let renderer = ImageRenderer()
    let feed = PreviewFeed()
    let mode: String
    let steps: [TrialStep]
    let suite: Bool
    private var engine: CaptureEngine?
    private var session: TrialSession?
    private var index = 0
    private var waitingForProfile = false
    private var attempted = false
    private var recording = false
    private var stopping = false
    private var timeout: Task<Void, Never>?
    private var readySince: ContinuousClock.Instant?
    private var batteryWasEnabled = false
    private var batteryAtStart: Int?
    private var freeAtStart: Int64?
    private var startedWithMusic = false
    private var musicDuring = false
    private var subjectObserved = false
    @Published var tryTracking = false
    private var assistanceApplied = false
    private var lights = Set<String>()
    private var maxRoll = 0.0
    private var trackingSamples = 0
    private var observationSamples = 0
    private var peakHeat = 0
    private var peakPressure = 0
    private var paused = false
    private var resumed = false
    private var cropped = false
    private var restored = false
    private var wideTargets = [VideoSide: Double]()
    private var restoreWide = false
    private var zoomConfirmed = Set<String>()
    private var progressMark = 0

    init(calibration: HDPlan? = nil) {
        self.calibration = calibration
        if let calibration {
            suite = false
            mode = "hd"
            steps = TrialStep.calibration(calibration)
            report.requested = mode
            return
        }
        let args = ProcessInfo.processInfo.arguments
        suite = args.contains("-DailyVlogSuite")
        if suite, let pos = args.firstIndex(of: "-DailyVlogSuite"), args.indices.contains(pos + 1) {
            mode = args[pos + 1]
        } else if suite { mode = "checks" }
        else if args.contains("-AppCamProVideo") { mode = "pro" }
        else if args.contains("-AppCamFastOnly") { mode = "fast" }
        else { mode = "standard" }
        steps = TrialStep.steps(for: mode)
        report.requested = mode
    }

    var running: Bool { engine != nil }
    var finished: Bool { ["done", "cancelled", "error"].contains(report.state) }
    var current: TrialStep? { steps.indices.contains(index) ? steps[index] : nil }
    var detail: String {
        let duration = steps.reduce(0) { $0 + $1.seconds }
        let longest = steps.map(\.seconds).max() ?? 0
        let peakBytes = steps.compactMap { StorageBudget(profile: $0.profile).trialBytes(seconds: $0.seconds) }.max() ?? 0
        let space = ByteCountFormatter.string(fromByteCount: peakBytes, countStyle: .decimal)
        let cameras = steps.contains { $0.route.primary == .front || $0.route.secondary == .front }
            ? "câmaras traseiras e frontal" : "câmara traseira"
        return "\(steps.count) pares temporários, \(cameras) e microfone. Duração total prevista \(Double(duration).clockText). Maior tomada \(Double(longest).clockText). Espaço livre recomendado \(space). A app apaga cada par após a leitura, sem o guardar em Fotos. Só ficam métricas."
    }

    private var battery: Int? {
        let level = UIDevice.current.batteryLevel
        return level >= 0 ? Int((level * 100).rounded()) : nil
    }

    func present() {
        if !running && !finished && suite { write() }
    }

    func start() {
        guard !running, !finished else { return }
        guard !steps.isEmpty, let renderer, AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            report.note = "Confere as permissões e o perfil solicitado."
            finish("error")
            return
        }
        UIApplication.shared.isIdleTimerDisabled = true
        batteryWasEnabled = UIDevice.current.isBatteryMonitoringEnabled
        UIDevice.current.isBatteryMonitoringEnabled = true
        report.state = "preparing"
        report.otherAudioBeforeCapture = AVAudioSession.sharedInstance().isOtherAudioPlaying
        report.trackerRequested = tryTracking
        write()
        let trial = TrialSession(calibration: calibration != nil) { [weak self] result in self?.advance(result) }
        session = trial
        engine = CaptureEngine(renderer: renderer, feed: feed, trial: trial) { [weak self] value in
            self?.receive(value)
        }
        deadline()
        engine?.activate()
    }

    func follow(_ point: Point2, side: VideoSide) {
        guard camera.followEnabled, camera.phase.takesInput else { return }
        engine?.follow(at: point, side: side)
    }

    private func deadline(_ seconds: Int = 40) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.report.note = "Tempo máximo do teste atingido."
            self?.cancel()
        }
    }

    private func write() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = calibration != nil ? URL.cachesDirectory.appendingPathComponent("DailyVlog-HD-current.json") :
            (suite ? TrialReport.suiteURL : (mode == "pro" ? TrialReport.proURL : TrialReport.url))
        do {
            try encoder.encode(report).write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            report.note = "Não foi possível guardar as métricas locais. Confere o espaço livre."
        }
    }

    private func receive(_ state: CameraState) {
        guard running, !finished, let step = current else { return }
        camera = state
        if stopping && !recording && state.phase == .offline {
            finish("cancelled")
            return
        }
        if state.phase == .failed && !recording {
            report.note = state.message ?? "Câmera indisponível."
            finish("error")
            return
        }
        guard !stopping else { return }
        if recording {
            if plugged != startPower { powerChanged = true }
            guard state.phase != .checking && state.phase != .closing else {
                let progress = state.phase == .checking ? "checking" : "closing"
                if report.state != progress {
                    report.state = progress
                    report.elapsedSeconds = max(report.elapsedSeconds ?? 0, Int(state.elapsed))
                    report.drops = state.losses
                    write()
                    deadline(max(60, step.seconds / 2))
                }
                return
            }
            peakHeat = max(peakHeat, state.conditions.system.rawValue)
            peakPressure = max(peakPressure, state.conditions.camera.rawValue)
            if !state.histogram.isEmpty { lights.insert(state.scene.rawValue) }
            if let angle = state.levelAngle { maxRoll = max(maxRoll, abs(angle)) }
            if state.followEnabled && state.subjects.values.contains(where: { !$0.isEmpty }) {
                subjectObserved = true
                observationSamples += 1
            }
            if state.tracking.values.contains(.selected) { trackingSamples += 1 }
            if state.phase == .recording {
                musicDuring = musicDuring || state.conditions.otherAudio
                exercise(step, state: state)
                let mark = Int(state.elapsed) / 15
                if mark > progressMark {
                    progressMark = mark
                    report.elapsedSeconds = Int(state.elapsed)
                    report.drops = state.losses
                    report.thermal = peakHeat
                    report.pressure = peakPressure
                    write()
                }
            } else if state.phase == .paused && paused && !resumed {
                resumed = true
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, self.running, !self.stopping, self.camera.phase == .paused else { return }
                    self.engine?.togglePause()
                    try? await Task.sleep(for: .seconds(4))
                    if self.running && !self.stopping && self.camera.phase == .paused {
                        self.report.note = "Não foi possível retomar com câmera e microfone ativos."
                        self.cancel()
                    }
                }
            }
            return
        }
        if state.phase == .configuring {
            waitingForProfile = false
            readySince = nil
        }
        guard state.phase == .ready, state.videoReady, state.audioReady, !waitingForProfile else { return }
        let profile = step.profile
        if index == 0 {
            report.supportedRoutes = state.capabilities.routes.map(\.id)
            report.availableProfiles = state.capabilities.profiles.filter {
                $0.quality == .standard && $0.horizontal.fps == $0.vertical.fps
            }.map(\.label)
            report.logAvailable = state.capabilities.log
            report.logSensorFormats = state.capabilities.logSensorFormats
            report.native2x = state.capabilities.native2x
        }
        guard state.conditions.load < .serious else {
            report.note = "Pressão ou temperatura elevada."
            finish("cancelled")
            return
        }
        guard state.capabilities.routes.contains(step.route) else {
            advance(TrialResult(profile: profile.label, status: "unsupported"))
            return
        }
        let choices = state.capabilities.profiles + state.capabilities.alternateColorProfiles
        if state.route == step.route && state.profile.layout == profile.layout && !choices.contains(profile) {
            advance(TrialResult(profile: profile.label, status: "unsupported"))
            return
        }
        if state.route != step.route || profile != state.profile {
            if attempted {
                advance(TrialResult(profile: profile.label, status: "unavailable"))
                return
            }
            attempted = true
            waitingForProfile = true
            engine?.select(profile: profile, route: step.route)
            return
        }
        if !assistanceApplied {
            assistanceApplied = true
            let detect = step.exerciseCrop && tryTracking
            engine?.assist(follow: detect, horizon: step.exerciseCrop, level: step.exerciseCrop)
            self.readySince = .now
            return
        }
        guard let readySince else { self.readySince = .now; return }
        guard readySince.duration(to: .now) >= .milliseconds(700) else { return }
        let free = Conditions.freeSpace()
        guard state.canStart, let budget = StorageBudget(profile: profile).trialBytes(seconds: step.seconds),
              let free, free > budget else {
            report.note = "Espaço insuficiente para gravar com margem."
            finish("cancelled")
            return
        }
        let batteryState = UIDevice.current.batteryState
        if let battery, batteryState == .unplugged && battery < (step.seconds >= 900 ? 35 : 15) {
            report.note = "Bateria abaixo do limite de segurança."
            finish("cancelled")
            return
        }
        session?.seconds = step.seconds
        startPower = plugged
        powerChanged = false
        freeAtStart = free
        batteryAtStart = battery
        startedWithMusic = state.conditions.otherAudio
        musicDuring = false
        subjectObserved = false
        observationSamples = 0
        trackingSamples = 0
        maxRoll = 0
        lights.removeAll()
        peakHeat = state.conditions.system.rawValue
        peakPressure = state.conditions.camera.rawValue
        paused = false
        resumed = false
        cropped = false
        restored = false
        wideTargets = [:]
        restoreWide = false
        zoomConfirmed = []
        progressMark = 0
        recording = true
        report.sequence = index + 1
        report.elapsedSeconds = 0
        report.drops = 0
        report.state = "capture-\(index + 1)"
        write()
        deadline(step.seconds + 25)
        engine?.record(expected: step)
    }

    private func exercise(_ step: TrialStep, state: CameraState) {
        if step.exerciseCrop {
            if !cropped, state.elapsed >= 1 {
                cropped = true
                engine?.reframe(.horizontal, zoom: 1.15)
                engine?.reframe(.vertical, zoom: 1.35)
            }
            if cropped && !restored {
                if abs(state.framing.vertical.zoom - 1.35) < 0.001 { zoomConfirmed.insert("V") }
                if abs(state.framing.horizontal.zoom - 1.15) < 0.001 { zoomConfirmed.insert("H") }
            }
            if !restored && state.elapsed >= 5 {
                restored = true
                engine?.reframe(.vertical, zoom: 1)
                engine?.reframe(.horizontal, zoom: 1)
            }
            if restored && state.framing.vertical.zoom == 1 && state.framing.horizontal.zoom == 1 {
                zoomConfirmed.insert(restoreWide ? "fill" : "reset")
            }
            // Only the side that crops away real sensor detail can widen below 1.
            // Check the actual minimum for this camera, orientation and output.
            if restored && !restoreWide && state.elapsed >= 6.5 {
                for side in VideoSide.allCases {
                    guard let minimum = state.minimumCrop[side], minimum < 0.988 else { continue }
                    if wideTargets[side] == nil {
                        wideTargets[side] = minimum
                        engine?.reframe(side, zoom: minimum)
                    } else if abs(state.framing[side].zoom - minimum) < 0.001 {
                        zoomConfirmed.insert("wide-" + side.rawValue)
                    }
                }
                if state.elapsed >= 8.5 {
                    restoreWide = true
                    for side in wideTargets.keys { engine?.reframe(side, zoom: 1) }
                }
            }
        }
        let pauseAt = calibration == nil ? 3.0 : Double(step.seconds) / 2
        if step.pause, !paused, state.elapsed >= pauseAt {
            paused = true
            engine?.togglePause()
        }
    }

    private func advance(_ result: TrialResult) {
        guard running, let step = current else { return }
        var measured = result
        measured.route = step.route.id
        measured.secondsRequested = step.seconds
        if recording {
            measured.batteryStart = batteryAtStart
            measured.batteryEnd = battery
            measured.charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
            measured.spaceAtStart = freeAtStart
            measured.peakThermal = peakHeat
            measured.peakPressure = peakPressure
            measured.availableStabilization = camera.capabilities.stabilizationModes
            measured.otherAudioAtStart = startedWithMusic
            measured.otherAudioDuring = musicDuring
            measured.lightRange = lights.sorted()
            measured.movement = camera.movement?.rawValue
            if camera.levelAngle != nil { measured.maxRoll = maxRoll }
            if step.exerciseCrop && tryTracking {
                measured.subjectObserved = subjectObserved
                measured.visionPolls = observationSamples
                measured.trackingPolls = trackingSamples
            }
            if step.exerciseCrop {
                measured.cropTest = true
                measured.zoomAcknowledged = zoomConfirmed.sorted()
            }
            if measured.status == "passed" {
                let targets: Set<String> = ["H", "V", "reset", "fill"]
                let wideOK = !wideTargets.isEmpty && wideTargets.keys.allSatisfy {
                    zoomConfirmed.contains("wide-" + $0.rawValue)
                }
                if (step.pause && measured.pauseCount != 1) ||
                    (step.exerciseCrop && (!targets.isSubset(of: zoomConfirmed) || !wideOK)) {
                    measured.status = "review"
                }
            }
        }
        if let calibration {
            let item = HDRecord(run: runID, step: calibration.steps[index], measured: measured,
                                cancelled: stopping, power: powerChanged || plugged != startPower ? nil : startPower)
            measured = item.result
            saved.append(item)
            do { try HDRecord.append(item) }
            catch { report.note = "Não foi possível salvar o histórico local." }
        }
        recording = false
        readySince = nil
        attempted = false
        assistanceApplied = false
        if let track = measured.primary {
            report.drops = max(measured.sensorDrops, measured.sensorIntervalsMissing) +
                measured.writerDrops + measured.gpuDrops + measured.otherDrops
            report.elapsedSeconds = Int(track.seconds)
        }
        report.results.append(measured)
        index += 1
        if stopping || !result.filesRemoved { finish("cancelled"); return }
        if camera.phase == .failed {
            report.note = camera.message ?? "Sessão interrompida."
            finish("error")
            return
        }
        if calibration != nil && measured.maxLoad >= LoadLevel.serious.rawValue {
            report.note = "Temperatura ou pressão alta. Deixe o iPhone esfriar antes de repetir."
            finish("cancelled")
            return
        }
        if index == steps.count { finish("done"); return }
        if step.seconds >= 60 && step.profile == .mixedPro && measured.status != "passed" {
            report.note = "Perfil de 60 FPS sem margem para prolongar."
            finish("cancelled")
            return
        }
        report.state = "preparing"
        write()
        deadline()
    }

    func cancel() {
        guard running, !stopping else { return }
        stopping = true
        session?.interrupt()
        // Wait for either the completed recording or the offline event. A
        // pending configuration can finish after the initial stop request.
        if recording { engine?.stopRecording() }
        engine?.suspend()
    }

    private func finish(_ state: String) {
        timeout?.cancel()
        if running { UIDevice.current.isBatteryMonitoringEnabled = batteryWasEnabled }
        if let engine {
            releasing = true
            engine.suspend { [weak self] in self?.releasing = false }
        }
        engine = nil
        session = nil
        UIApplication.shared.isIdleTimerDisabled = false
        report.state = state
        write()
    }
}

/// A launch argument opens this confirmation screen. It cannot itself start
/// recording. The owner sees the cameras and total duration before starting.
struct TrialScreen: View {
    @StateObject private var model = TrialCoordinator()
    @Environment(\.scenePhase) private var phase
    @State private var leave = false
    @Environment(\.verticalSizeClass) private var verticalSize
    private var compact: Bool { verticalSize == .compact }

    var body: some View {
        if leave {
            CameraScreen().tint(Palette.blue)
        } else {
            VStack(spacing: compact ? 6 : 14) {
                if !compact { CameraMark() }
                HStack(spacing: 8) {
                    Text("Daily Vlog · Teste local").font(compact ? .headline : .title2.bold())
                    Text("#\(model.report.build ?? "–")").font(.caption).foregroundStyle(Palette.secondary)
                }
                if model.running {
                    Text("\(model.report.results.count + 1)/\(model.steps.count) · \(model.camera.profile.label)").monospacedDigit()
                    if let renderer = model.renderer {
                        HStack(spacing: 8) {
                            ForEach(VideoSide.allCases) { side in
                                MetalPreview(feed: model.feed, renderer: renderer, side: side,
                                             refreshRate: model.camera.previewRate,
                                             previewScale: CGFloat(model.camera.previewScale),
                                             tap: { point, _ in model.follow(point, side: side) })
                                    .aspectRatio(side == .horizontal ? 16.0 / 9 : 9.0 / 16, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                    if model.camera.followEnabled {
                        Text(model.camera.tracking.values.contains(.selected) ? "A seguir" :
                             "Toca numa pessoa para testar o seguimento")
                            .font(.caption).foregroundStyle(Palette.blue)
                    }
                    Text("\(model.camera.phase.caption) · \(model.camera.elapsed.clockText)")
                        .foregroundStyle(model.camera.phase == .recording ? Palette.recording : Palette.blue)
                    if model.report.state == "checking" {
                        Text("A conferir os dois ficheiros. Mantém a aplicação aberta.").font(.caption)
                    }
                    Text(String(format: "H %.1f · V %.1f FPS · %d perdas", model.camera.horizontalFPS,
                                model.camera.verticalFPS, model.camera.losses)).font(.caption.monospacedDigit())
                    Button("Parar o teste", role: .destructive) { model.cancel() }.buttonStyle(.bordered)
                } else if model.finished {
                    ScrollView {
                        Text(model.report.state == "done" ? "Teste concluído" : "Teste interrompido")
                        if let note = model.report.note { Text(note).foregroundStyle(Palette.lilac) }
                        ForEach(Array(model.report.results.enumerated()), id: \.offset) { _, item in
                            VStack(alignment: .leading) {
                                Text(item.profile + " · " + (item.route ?? "")).font(.headline)
                                Text(item.status == "passed" ? "Verificado" : (item.status == "review" ? "Rever" : "Indisponível"))
                                if let h = item.primary, let v = item.secondary {
                                    Text(String(format: "H %.2f · V %.2f FPS", h.fps, v.fps))
                                    Text("\(max(item.sensorDrops, item.sensorIntervalsMissing) + item.writerDrops + item.gpuDrops + item.otherDrops) perdas")
                                    if let hGaps = h.longIntervals, let vGaps = v.longIntervals {
                                        Text("Intervalos longos nos ficheiros · H \(hGaps) · V \(vGaps)")
                                            .font(.caption).foregroundStyle(Palette.secondary)
                                    }
                                } else { Text("Sem dois vídeos válidos") }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        }
                    }
                    Button("Abrir Daily Vlog") { leave = true }.buttonStyle(.borderedProminent).disabled(model.releasing)
                } else {
                    ScrollView {
                        Text("Coloca o iPhone de lado. Evita cenas e conversas privadas nas câmaras usadas.")
                        Text(model.detail).font(.subheadline).foregroundStyle(Palette.secondary)
                    }.frame(maxHeight: compact ? 120 : 180)
                    if model.steps.contains(where: { $0.exerciseCrop }) {
                        Toggle("Testar deteção local de pessoas", isOn: $model.tryTracking)
                            .font(.footnote).tint(Palette.blue).frame(maxWidth: 350)
                    }
                    Button("Iniciar teste local") { model.start() }.buttonStyle(.borderedProminent).tint(Palette.blue)
                        .foregroundStyle(.black)
                    Button("Saltar e abrir Daily Vlog") { leave = true }
                }
            }
            .padding(compact ? 9 : 20).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.base.ignoresSafeArea())
            .onAppear { model.present() }
            .onChange(of: phase) { _, value in if value == .background { model.cancel() } }
        }
    }
}
