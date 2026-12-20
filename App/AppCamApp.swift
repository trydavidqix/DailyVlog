import SwiftUI
import AVFoundation
import UIKit
import Combine

@main
struct AppCamApp: App {
    init() { TrialSession.removeInterruptedChecks() }
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
                ProcessInfo.processInfo.arguments.contains("-AppCamTesting") {
                Color.black
            } else if ProcessInfo.processInfo.arguments.contains("-AppCamCompressionCheck") ||
                        ProcessInfo.processInfo.arguments.contains("-AppCamProCheck") ||
                        ProcessInfo.processInfo.arguments.contains("-DailyVlogCapacity") {
                CompressionScreen().preferredColorScheme(.dark)
            } else if ProcessInfo.processInfo.arguments.contains("-AppCamCameraCheck") ||
                        ProcessInfo.processInfo.arguments.contains("-DailyVlogSuite") {
                TrialScreen().preferredColorScheme(.dark)
            } else {
                CameraScreen()
                    .preferredColorScheme(.dark)
                    .tint(Palette.blue)
            }
        }
    }
}

@MainActor
final class CameraModel: ObservableObject {
    @Published private(set) var state = CameraState()
    @Published private(set) var permissionDenied = false
    @Published var libraryOpen = false
    @Published var calibrationOpen = false
    var calibrationRequested = false
    private var startingCalibration = false
    @Published var infoOpen = false
    @Published var grid = false
    @Published var reticle = false
    @Published var zebra = false
    @Published private var singleInset = true
    @Published private var pairedInset = UserDefaults.standard.object(forKey: "frontBackFloating") as? Bool ?? true
    var inset: Bool {
        get { state.route.frontAndBack ? pairedInset : singleInset }
        set {
            if state.route.frontAndBack {
                pairedInset = newValue
                UserDefaults.standard.set(newValue, forKey: "frontBackFloating")
            } else { singleInset = newValue }
        }
    }
    @Published var fullFrames = false
    @Published var swapInset = false
    @Published var review: ReviewTarget?
    @Published var reviewAfterTake = UserDefaults.standard.object(forKey: "reviewAfterTake") as? Bool ?? true {
        didSet { UserDefaults.standard.set(reviewAfterTake, forKey: "reviewAfterTake") }
    }
    struct ReviewTarget: Identifiable { let id: UUID }
    /// Settings sheets on the camera screen. SwiftUI shows one sheet at a time,
    /// so a review is skipped rather than left pending with the camera stopped.
    var otherSheetOpen = false
    /// Away from the camera: the session is suspended while a sheet plays files.
    private var away: Bool { libraryOpen || review != nil || startingCalibration || calibrationOpen }
    let renderer = ImageRenderer()
    let feed = PreviewFeed()
    private(set) var engine: CaptureEngine?
    private var requesting = false
    private var active = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        guard let renderer else {
            state.phase = .failed
            state.message = "O processamento Metal não está disponível."
            return
        }
        engine = CaptureEngine(renderer: renderer, feed: feed) { [weak self] value in
            self?.receive(value)
        }
    }

    private var checkWidePair = ProcessInfo.processInfo.arguments.contains("-AppCamPreviewProbe")
        && ProcessInfo.processInfo.arguments.contains("-AppCamWidePair")

    private func receive(_ value: CameraState) {
        if let take = value.take, take != state.take { ProjectStore.shared.begin(take: take) }
        let previous = state.finishedTake
        state = value
        if checkWidePair && value.phase == .ready && value.videoReady {
            checkWidePair = false
            let route = CameraRoute(primary: .ultra, secondary: .front)
            if value.capabilities.routes.contains(route) && active && !away { engine?.select(route: route) }
        }
        if let finished = value.finishedTake, finished != previous, reviewAfterTake, active { openReview(finished) }
        UIApplication.shared.isIdleTimerDisabled = active && !away && value.phase.isBusy
        if value.phase.isBusy { requestBackgroundTime() }
        else { endBackgroundTask() }
    }

    func resume() {
        active = true
        guard engine != nil, !requesting, !away else { return }
        requesting = true
        Task {
            defer { requesting = false }
            let camera = await Self.permission(.video)
            let microphone = camera ? await Self.permission(.audio) : false
            guard active, !away else { return }
            permissionDenied = !camera
            guard !permissionDenied else {
                state.phase = .failed
                state.message = "Ativa a câmara e o microfone nas Definições para gravar os dois vídeos com som."
                return
            }
            await PhotoDelivery.requestOnce()
            guard active, !away else { return }
            if !microphone { state.message = "Ativa o microfone nas Definições para usar o modo Vídeo." }
            engine?.activate()
        }
    }

    private static func permission(_ media: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: media)
        default: return false
        }
    }

    func enterBackground() {
        active = false
        UIApplication.shared.isIdleTimerDisabled = false
        if state.phase.isBusy { requestBackgroundTime() }
        engine?.suspend()
    }

    private func requestBackgroundTime() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Fechar Daily Vlog") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func outputsDismissed() {
        guard calibrationRequested else { return }
        calibrationRequested = false
        guard active, !away, state.phase == .ready, state.kind == .video, let engine else { return }
        startingCalibration = true
        engine.suspend { [weak self] in
            guard let self else { return }
            self.startingCalibration = false
            if self.active { self.calibrationOpen = true }
        }
    }

    func openLibrary() {
        guard !state.phase.isBusy, state.phase != .configuring else { return }
        guard let engine else { libraryOpen = true; return }
        engine.suspend { [weak self] in
            guard let self, self.active else { return }
            self.libraryOpen = true
        }
    }

    func openReview(_ take: UUID) {
        guard !state.phase.isBusy, state.phase != .configuring, !away, !otherSheetOpen, !infoOpen,
              let engine else { return }
        engine.suspend { [weak self] in
            guard let self else { return }
            guard self.active, !self.libraryOpen, !self.otherSheetOpen, !self.infoOpen else {
                if self.active { self.resume() }
                return
            }
            self.review = ReviewTarget(id: take)
        }
    }

    func libraryDismissed() {
        if active { resume() }
    }

    /// Display only. Never reconfigure the camera session or change file orientation.
    func cycleLayout() { inset.toggle() }

    func selectRearLens(_ lens: Lens) {
        guard state.route.frontAndBack, state.phase == .ready else { return }
        let route = state.route.replacingRear(with: lens)
        guard state.capabilities.routes.contains(route) else { return }
        if route == state.route {
            engine?.reframe(route.rearChannel, zoom: 1)
            if route.primary != .front { engine?.adjust(zoom: 1) }
        } else {
            engine?.select(route: route)
        }
    }

    func widenRear(_ side: VideoSide) {
        guard state.phase == .ready, state.route.frontAndBack,
              side == state.route.rearChannel else { return }
        let current = side == .horizontal ? state.route.primary : state.route.secondary
        if side == .horizontal && state.controls.zoom > 1.01 {
            engine?.adjust(zoom: 1)
        } else if current == .tele {
            selectRearLens(.main)
        } else if current == .main {
            selectRearLens(.ultra)
        }
    }

    func toggleRecording(consent: UpscaleConsent? = nil) {
        if state.phase.canStop { engine?.stopRecording() }
        else if state.canStart {
            if state.kind == .photo { engine?.photograph() } else { engine?.record(consent: consent) }
        }
    }
}
