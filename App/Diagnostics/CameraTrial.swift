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
    var results: [TrialResult] = []
    var platform = "physical"
    var build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    var logSensorFormats = [UInt32]()
    var supportedRoutes = [String]()
    var availableProfiles = [String]()
    var logAvailable = false
    var native2x = false

    static var url: URL { URL.cachesDirectory.appendingPathComponent("AppCam-Check.json") }
    static var proURL: URL { URL.cachesDirectory.appendingPathComponent("AppCam-Pro-Check.json") }

    /// The report applies only to the same build and primary rear camera.
    /// A new check starts with an empty report so it can remeasure all profiles.
    static func restrictedModes() -> Set<String> {
        let limits = EncoderSurvey.load()?.overloaded ?? []
        var all = limits
        for location in [url, proURL] {
            guard let data = try? Data(contentsOf: location),
                  let report = try? JSONDecoder().decode(Self.self, from: data),
                  report.state == "done", let build = report.build,
                  let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  build == current || (current == "7" && build == "6" && location == url) else { continue }
            all.formUnion(report.results.filter(\.sustainedOverload).map(\.profile))
        }
        return all
    }
}

final class TrialSession: @unchecked Sendable {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("AppCam-Check", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let completed: @MainActor (TrialResult) -> Void

    init(completed: @escaping @MainActor (TrialResult) -> Void) { self.completed = completed }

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

    private func track(_ url: URL) async throws -> TrialTrack {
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
        let audioDescriptions = try await audio[0].load(.formatDescriptions)
        guard audioDescriptions.contains(where: { CMFormatDescriptionGetMediaSubType($0) == kAudioFormatMPEG4AAC }) else {
            throw RecordingError.audio("Pista AAC em falta.")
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
        var ordered = true
        while let sample = out.copyNextSampleBuffer() {
            try VideoSampleTimes.forEach(in: sample) { time in
                if let last {
                    maximum = max(maximum, time - last)
                    if time <= last { ordered = false }
                }
                last = time
                frames += 1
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
            maxFrameGapMs: 1000 * maximum, timestampsIncrease: ordered, codec: codec)
    }

    func inspect(_ original: Segment?, profile: CaptureProfile, conditions: Conditions, issue: Bool) async -> TrialResult {
        var result = TrialResult(profile: profile.label, status: "incomplete")
        result.thermal = conditions.system.rawValue
        result.pressure = conditions.camera.rawValue
        if let original {
            result.encoding = original.encoding
            result.sensorDrops = original.cameraLosses
            result.sensorIntervalsMissing = original.sourceGaps ?? 0
            result.writerDrops = original.droppedByEncoder ?? 0
            result.gpuDrops = original.droppedByGPU ?? 0
            result.otherDrops = max(0, original.rejectedPairs - result.writerDrops - result.gpuDrops)
            result.issueCount = original.issues.count
            result.enlarged = original.scaledSide?.rawValue
            result.sourceSize = original.actualSource
            result.primary = try? await track(folder.appendingPathComponent(original.id.videoName(.horizontal)))
            result.secondary = try? await track(folder.appendingPathComponent(original.id.videoName(.vertical)))
            if let h = result.primary, let v = result.secondary, original.written.count == 2, !issue {
                let tolerance = 1000 / Double(profile.minimumFPS) + 2
                let aligned = [h, v].allSatisfy {
                    $0.timestampsIncrease && $0.seconds >= 8 && $0.maxFrameGapMs <= tolerance * 1.5 &&
                        abs($0.startDeltaMs) <= tolerance &&
                        abs($0.endDeltaMs) <= tolerance
                }
                let rate = abs(h.fps / Double(profile.horizontal.fps) - 1) <= 0.02 &&
                    abs(v.fps / Double(profile.vertical.fps) - 1) <= 0.02
                let dimensions = Size2(Double(h.width), Double(h.height)) == VideoSide.horizontal.size(for: profile) &&
                    Size2(Double(v.width), Double(v.height)) == VideoSide.vertical.size(for: profile)
                let codecs = profile != .mixedPro ||
                    (h.codec == kCMVideoCodecType_HEVC && v.codec == kCMVideoCodecType_AppleProRes422LT)
                result.status = aligned && rate && dimensions && codecs && original.issues.isEmpty && original.lossCount == 0 &&
                    result.sensorIntervalsMissing == 0 ? "passed" : "review"
            }
        }
        if FileManager.default.fileExists(atPath: folder.path) { try? FileManager.default.removeItem(at: folder) }
        result.filesRemoved = !FileManager.default.fileExists(atPath: folder.path)
        return result
    }
}

@MainActor
private final class TrialCoordinator: ObservableObject {
    @Published private(set) var report = TrialReport()
    @Published private(set) var camera = CameraState()
    let renderer = ImageRenderer()
    let feed = PreviewFeed()
    let profiles: [CaptureProfile] = {
        if ProcessInfo.processInfo.arguments.contains("-AppCamProVideo") { return [.mixedPro] }
        let fast = [CaptureProfile(.uhd, 60, .hd, 60), CaptureProfile.uhd60]
        if ProcessInfo.processInfo.arguments.contains("-AppCamFastOnly") { return fast }
        return [.mixed30, CaptureProfile(.uhd, 50, .hd, 50)] + fast
    }()
    private var engine: CaptureEngine?
    private var index = 0
    private var waitingForProfile = false
    private var attempted = false
    private var recording = false
    private var stopping = false
    private var timeout: Task<Void, Never>?
    private var readySince: ContinuousClock.Instant?

    var running: Bool { engine != nil }
    var finished: Bool { report.state == "done" || report.state == "cancelled" || report.state == "error" }

    func present() {
        if !running && !finished { write() }
    }

    func start() {
        guard !running, !finished else { return }
        guard let renderer, AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            finish("error")
            return
        }
        UIApplication.shared.isIdleTimerDisabled = true
        report.state = "preparing"
        write()
        let trial = TrialSession { [weak self] result in self?.advance(result) }
        engine = CaptureEngine(renderer: renderer, feed: feed, trial: trial) { [weak self] value in
            self?.receive(value)
        }
        deadline()
        engine?.activate()
    }

    private func deadline() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(32))
            guard !Task.isCancelled else { return }
            self?.cancel()
        }
    }

    private func write() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = profiles == [.mixedPro] ? TrialReport.proURL : TrialReport.url
        try? encoder.encode(report).write(to: url, options: [.atomic, .completeFileProtection])
    }

    private func receive(_ state: CameraState) {
        guard running, !finished else { return }
        camera = state
        if state.phase == .failed && !recording { finish("error"); return }
        guard !stopping, !recording, index < profiles.count else { return }
        if state.phase == .configuring {
            waitingForProfile = false
            readySince = nil
        }
        guard state.phase == .ready, state.videoReady, state.audioReady, !waitingForProfile else { return }
        let profile = profiles[index]
        if index == 0 {
            report.supportedRoutes = state.capabilities.routes.map(\.id)
            report.availableProfiles = state.capabilities.profiles.filter {
                $0.quality == .standard && $0.horizontal.fps == $0.vertical.fps
            }.map(\.label)
            report.logAvailable = state.capabilities.log
            report.logSensorFormats = state.capabilities.logSensorFormats
            report.native2x = state.capabilities.native2x
        }
        guard state.conditions.load < .serious && state.canStart else { finish("cancelled"); return }
        guard state.capabilities.profiles.contains(profile) else {
            advance(TrialResult(profile: profile.label, status: "unsupported"))
            return
        }
        if profile != state.profile {
            if attempted {
                advance(TrialResult(profile: profile.label, status: "unavailable"))
                return
            }
            attempted = true
            waitingForProfile = true
            engine?.select(profile: profile)
            return
        }
        // Allow orientation and exposure to settle in preview before opening files.
        guard let readySince else { self.readySince = .now; return }
        guard readySince.duration(to: .now) >= .milliseconds(650) else { return }
        recording = true
        report.state = "capture-\(index + 1)"
        write()
        deadline()
        engine?.record()
    }

    private func advance(_ result: TrialResult) {
        guard running else { return }
        recording = false
        readySince = nil
        attempted = false
        report.results.append(result)
        index += 1
        if stopping || !result.filesRemoved { finish("cancelled"); return }
        if index == profiles.count { finish("done"); return }
        report.state = "preparing"
        write()
        deadline()
    }

    func cancel() {
        guard running else { return }
        stopping = true
        if recording {
            engine?.stopRecording()
            engine?.suspend()
        } else { finish("cancelled") }
    }

    private func finish(_ state: String) {
        timeout?.cancel()
        engine?.suspend()
        engine = nil
        UIApplication.shared.isIdleTimerDisabled = false
        report.state = state
        write()
    }
}

/// A launch argument opens this confirmation screen. It cannot itself start
/// recording. A single tap on the unlocked phone starts the four bounded tests.
struct TrialScreen: View {
    @StateObject private var model = TrialCoordinator()
    @Environment(\.scenePhase) private var phase
    @State private var leave = false

    var body: some View {
        if leave {
            CameraScreen().tint(Palette.mint)
        } else {
            VStack(spacing: 16) {
                CameraMark()
                Text("AppCam · Teste 4K").font(.title2.bold())
                Text("Compilação \(model.report.build ?? "–")").font(.caption).foregroundStyle(Palette.secondary)
                if model.running {
                    Text(model.camera.profile.label).monospacedDigit()
                    if let renderer = model.renderer {
                        HStack(spacing: 8) {
                            ForEach(VideoSide.allCases) { side in
                                MetalPreview(feed: model.feed, renderer: renderer, side: side, refreshRate: model.camera.previewRate)
                                    .aspectRatio(side == .horizontal ? 16.0 / 9 : 9.0 / 16, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                    Text("\(model.camera.phase.caption) · \(model.camera.elapsed.clockText)")
                        .foregroundStyle(model.camera.phase == .recording ? Palette.recording : Palette.mint)
                    Text(String(format: "H %.1f · V %.1f FPS · %d perdas", model.camera.horizontalFPS,
                                model.camera.verticalFPS, model.camera.losses)).font(.caption.monospacedDigit())
                    Button("Parar o teste", role: .destructive) { model.cancel() }.buttonStyle(.bordered)
                } else if model.finished {
                    ScrollView {
                        Text(model.report.state == "done" ? "Teste concluído" : "Teste interrompido")
                        ForEach(model.report.results, id: \.profile) { item in
                            VStack(alignment: .leading) {
                                Text(item.profile).font(.headline)
                                if let h = item.primary, let v = item.secondary {
                                    Text(String(format: "H %.2f · V %.2f FPS", h.fps, v.fps))
                                    Text("\(max(item.sensorDrops, item.sensorIntervalsMissing) + item.writerDrops + item.gpuDrops + item.otherDrops) perdas")
                                } else { Text("Sem dois vídeos válidos") }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        }
                    }
                    Button("Abrir AppCam") { leave = true }.buttonStyle(.borderedProminent)
                } else {
                    Text("Posiciona o iPhone na horizontal, com a câmara traseira virada para uma cena sem dados pessoais.")
                    Text(model.profiles == [.mixedPro]
                         ? "Um par de vídeos de até 10 segundos com câmara e microfone. Horizontal HEVC e vertical ProRes LT. O AppCam apaga os dois vídeos temporários. Só ficam as métricas."
                         : "Ao iniciar, a câmara e o microfone captam até \(model.profiles.count) pares de vídeos de 10 segundos. Os ficheiros temporários são apagados após a medição. Só ficam as métricas. Nada é enviado para Fotos.")
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                    Button("Iniciar teste local") { model.start() }.buttonStyle(.borderedProminent).tint(Palette.mint)
                        .foregroundStyle(.black)
                    Button("Saltar e abrir AppCam") { leave = true }
                }
            }
            .padding(20).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.base.ignoresSafeArea())
            .onAppear { model.present() }
            .onChange(of: phase) { _, value in if value == .background { model.cancel() } }
        }
    }
}
