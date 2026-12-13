import SwiftUI
import UIKit

enum Palette {
    static let base = Color(red: 0.036, green: 0.045, blue: 0.058)
    static let panel = Color(red: 0.085, green: 0.102, blue: 0.119)
    static let mint = Color(red: 0.40, green: 0.95, blue: 0.81)
    static let gold = Color(red: 1, green: 0.78, blue: 0.41)
    static let recording = Color(red: 1, green: 0.28, blue: 0.29)
    static let secondary = Color(white: 0.73)
}

struct CameraMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).stroke(Palette.gold, lineWidth: 2)
                .frame(width: 28, height: 16)
            RoundedRectangle(cornerRadius: 4).stroke(Palette.mint, lineWidth: 2)
                .frame(width: 16, height: 28)
            Circle().fill(.white).frame(width: 5, height: 5)
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }
}

extension TimeInterval {
    var clockText: String {
        let n = Int(max(0, isFinite ? self : 0))
        return String(format: "%02d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
    }
}

@MainActor
struct CameraScreen: View {
    @StateObject private var model = CameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var tuning = false
    private var state: CameraState { model.state }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height
            VStack(spacing: 10) {
                header
                if state.phase == .failed { unavailable }
                else if wide {
                    HStack(spacing: 14) {
                        liveStage(wide: true)
                        dock(vertical: true)
                    }
                } else {
                    liveStage(wide: false)
                    dock(vertical: false)
                }
            }
            .padding(.horizontal, wide ? 10 : 16)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                if tuning, state.phase.takesInput {
                    CameraAdjustments(model: model, close: { tuning = false })
                        .padding(.horizontal, 12)
                        .padding(.bottom, wide ? 12 : 102)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .background(Palette.base.ignoresSafeArea())
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.18), value: tuning)
        .onAppear { if scenePhase == .active { model.resume() } }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.resume()
            case .background: model.enterBackground()
            default: break
            }
        }
        .sheet(isPresented: $model.libraryOpen, onDismiss: model.libraryDismissed) { LibraryScreen() }
        .sheet(isPresented: $model.infoOpen) { CameraDetails(model: model) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { model.infoOpen = true } label: {
                HStack(spacing: 7) {
                    CameraMark()
                    Text("AppCam").font(.system(.headline, design: .rounded, weight: .bold))
                }.frame(minHeight: 44)
            }
            .disabled(state.phase.isBusy)
            .accessibilityLabel("AppCam, informações e licenças")
            Spacer(minLength: 4)
            Menu {
                Section("Resolução e fotogramas por segundo") {
                    ForEach(CaptureProfile.selectable) { profile in
                        Button {
                            model.engine?.select(profile: profile)
                        } label: {
                            if profile == state.profile { Label(profile.label, systemImage: "checkmark") }
                            else { Text(profile.label) }
                        }
                        .disabled(!state.capabilities.profiles.contains(profile))
                    }
                }
                if state.capabilities.profiles.contains(.economy) {
                    Button("1080p · 30 Eco") { model.engine?.select(profile: .economy) }
                }
                Text("A gravação reduz a qualidade em caso de sobrecarga.")
            } label: {
                HStack(spacing: 6) {
                    Text(state.profile.label).monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.mint)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Palette.mint.opacity(0.10), in: Capsule())
            }
            .disabled(state.phase != .ready)
            .accessibilityLabel("Qualidade, \(state.profile.label) FPS")
            Button { model.engine?.select(stabilize: !state.controls.stabilize) } label: {
                Image(systemName: state.controls.stabilize ? "hand.raised.fill" : "hand.raised")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(state.conditions.stabilized ? Palette.mint : .white)
                    .frame(width: 44, height: 44)
                    .background(Palette.panel, in: Circle())
            }
            .disabled(state.phase != .ready || !state.capabilities.standard)
            .opacity(state.capabilities.standard ? 1 : 0.45)
            .accessibilityLabel("Estabilização")
            .accessibilityValue(state.conditions.stabilized ? "Ativa" : "Inativa")
        }
        .lineLimit(1)
        .minimumScaleFactor(0.78)
    }

    private var unavailable: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "camera.fill").font(.system(size: 42)).foregroundStyle(Palette.mint)
            Text("Câmara indisponível").font(.title2.bold())
            Text(state.message ?? "Confere o acesso à câmara e ao microfone.")
                .multilineTextAlignment(.center).foregroundStyle(Palette.secondary)
            Button(model.permissionDenied ? "Abrir Definições" : "Tentar novamente") {
                if model.permissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                } else { model.resume() }
            }
            .buttonStyle(.borderedProminent).tint(Palette.mint).foregroundStyle(.black)
            Button("Abrir vídeos locais") { model.openLibrary() }
                .padding(8)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func liveStage(wide: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(state.phase.caption).font(.caption.weight(.semibold))
                if state.part > 1 && state.phase.isBusy { Text("· Parte \(state.part)").font(.caption) }
                Spacer(minLength: 0)
                if state.phase.isBusy || wide {
                    Text(state.elapsed.clockText)
                        .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                        .monospacedDigit()
                }
                if !state.phase.isBusy && !wide {
                    Text(state.sourceSize.map { "Sensor · \($0)" } ?? "Uma câmara")
                        .font(.caption.monospacedDigit()).foregroundStyle(Palette.secondary)
                }
            }.lineLimit(1).minimumScaleFactor(0.8)
            GeometryReader { box in
                let w = box.size.width
                let h = box.size.height
                if wide {
                    let height = max(1, min(h, (w - 12) / (16 / 9.0 + 9 / 16.0)))
                    HStack(spacing: 12) {
                        pane(.horizontal).frame(width: height * 16 / 9, height: height)
                        pane(.vertical).frame(width: height * 9 / 16, height: height)
                    }.frame(width: w, height: h)
                } else {
                    let top = max(1, min(w * 9 / 16, (h - 12) * 0.44))
                    let bottom = max(1, min(h - 12 - top, w * 0.57 * 16 / 9))
                    VStack(spacing: 12) {
                        pane(.horizontal).frame(width: top * 16 / 9, height: top)
                        HStack(spacing: 12) {
                            pane(.vertical).frame(width: bottom * 9 / 16, height: bottom)
                            MonitorPanel(model: model)
                                .frame(maxWidth: .infinity)
                                .frame(height: bottom)
                        }
                    }.frame(width: w, height: h)
                }
            }
            if let message = state.message ?? state.readiness {
                Button { model.engine?.dismissMessage() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle").foregroundStyle(Palette.gold)
                        Text(message)
                            .font(.footnote.weight(.medium))
                            .multilineTextAlignment(.leading)
                            .lineLimit(3).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        if state.message != nil { Image(systemName: "xmark").font(.caption) }
                    }
                    .padding(10)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 14))
                }
            } else if wide, let scaled = state.scaledSide {
                Text("\(scaled.label) ampliado · \(state.profile.label) FPS")
                    .font(.caption).foregroundStyle(Palette.gold)
            }
        }
    }

    private var statusColor: Color {
        switch state.phase {
        case .recording: return Palette.recording
        case .ready: return state.canStart ? Palette.mint : Palette.gold
        default: return Palette.gold
        }
    }

    private func pane(_ side: VideoSide) -> some View {
        Viewfinder(model: model, side: side)
    }

    private func dock(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button { tuning = false; model.openLibrary() } label: {
                dockIcon("rectangle.stack.fill", caption: "Vídeos")
            }
            .disabled(state.phase.isBusy).opacity(state.phase.isBusy ? 0.4 : 1)
            .accessibilityIdentifier("library")
            Spacer(minLength: 0)
            RecordButton(state: state) {
                tuning = false
                model.toggleRecording()
            }
            Spacer(minLength: 0)
            Button { tuning.toggle() } label: {
                dockIcon("slider.horizontal.3", caption: "Ajustar")
            }
            .disabled(!state.phase.takesInput)
            .accessibilityIdentifier("controls")
        }
        .frame(width: vertical ? 84 : nil, height: vertical ? nil : 84)
    }

    private func dockIcon(_ symbol: String, caption: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 21, weight: .medium))
            Text(caption).font(.caption2.weight(.medium)).foregroundStyle(Palette.secondary)
        }
        .frame(width: 70, height: 60)
        .contentShape(Rectangle())
    }
}

private struct RecordButton: View {
    let state: CameraState
    let action: () -> Void
    var body: some View {
        let stop = state.phase.canStop
        let enabled = stop || state.canStart
        Button(action: action) {
            ZStack {
                Circle().stroke(Color.white, lineWidth: 3).frame(width: 72, height: 72)
                if !stop && state.phase.isBusy {
                    ProgressView().tint(.white)
                } else {
                    RoundedRectangle(cornerRadius: stop ? 7 : 31, style: .continuous)
                        .fill(Palette.recording)
                        .frame(width: stop ? 30 : 60, height: stop ? 30 : 60)
                }
            }
            .frame(width: 80, height: 80)
            .animation(.easeOut(duration: 0.16), value: stop)
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.55)
        .accessibilityIdentifier("record")
        .accessibilityLabel(stop ? "Parar gravação dupla" : "Gravar dois vídeos")
    }
}
