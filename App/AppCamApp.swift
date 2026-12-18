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
                    .tint(Palette.mint)
            }
        }
    }
}

@MainActor
final class CameraModel: ObservableObject {
    @Published private(set) var state = CameraState()
    @Published private(set) var permissionDenied = false
    @Published var libraryOpen = false
    @Published var infoOpen = false
    @Published var grid = true
    @Published var reticle = true
    @Published var zebra = false
    @Published var inset = false
    @Published var swapInset = false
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

    private func receive(_ value: CameraState) {
        state = value
        UIApplication.shared.isIdleTimerDisabled = active && !libraryOpen && value.phase.isBusy
        if value.phase.isBusy { requestBackgroundTime() }
        else { endBackgroundTask() }
    }

    func resume() {
        active = true
        guard engine != nil, !requesting, !libraryOpen else { return }
        requesting = true
        Task {
            defer { requesting = false }
            let camera = await Self.permission(.video)
            let microphone = camera ? await Self.permission(.audio) : false
            guard active, !libraryOpen else { return }
            permissionDenied = !camera
            guard !permissionDenied else {
                state.phase = .failed
                state.message = "Ativa a câmara e o microfone nas Definições para gravar os dois vídeos com som."
                return
            }
            await PhotoDelivery.requestOnce()
            guard active, !libraryOpen else { return }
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

    func openLibrary() {
        guard !state.phase.isBusy, state.phase != .configuring else { return }
        guard let engine else { libraryOpen = true; return }
        engine.suspend { [weak self] in
            guard let self, self.active else { return }
            self.libraryOpen = true
        }
    }

    func libraryDismissed() {
        if active { resume() }
    }

    func toggleRecording() {
        if state.phase.canStop { engine?.stopRecording() }
        else if state.canStart {
            if state.kind == .photo { engine?.photograph() } else { engine?.record() }
        }
    }
}
