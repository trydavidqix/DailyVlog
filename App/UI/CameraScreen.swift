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
    @State private var qualityOpen = false
    private var state: CameraState { model.state }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height
            VStack(spacing: wide ? 4 : 7) {
                header
                if state.phase == .failed { unavailable }
                else if wide {
                    HStack(spacing: 14) {
                        VStack(spacing: 3) {
                            liveStage(wide: true)
                            toolStrip
                        }
                        dock(vertical: true)
                    }
                } else {
                    liveStage(wide: false)
                    toolStrip
                    dock(vertical: false)
                }
            }
            .padding(.horizontal, wide ? 10 : 16)
            .padding(.vertical, 8)
        }
        .background(Palette.base.ignoresSafeArea())
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .sheet(isPresented: $tuning) { CameraAdjustments(model: model, close: { tuning = false }) }
        .sheet(isPresented: $qualityOpen) { OutputSettings(model: model) }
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
        HStack(spacing: 6) {
            Button { model.infoOpen = true } label: { CameraMark().frame(width: 40, height: 44) }
                .disabled(state.phase.isBusy).accessibilityLabel("Daily Vlog, informações e licenças")
            Spacer(minLength: 0)
            Button { qualityOpen = true } label: {
                HStack(spacing: 9) {
                    ForEach(VideoSide.allCases) { side in
                        let output = state.profile[side]
                        HStack(spacing: 4) {
                            Text(side.id).foregroundStyle(side == .horizontal ? Palette.gold : Palette.mint)
                            Text(output.resolution.name)
                            if state.kind == .video { Text(String(output.fps)).foregroundStyle(.secondary) }
                        }
                    }
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.system(.caption, design: .rounded, weight: .bold)).monospacedDigit()
                .padding(.horizontal, 12).frame(height: 37)
                .background(Palette.panel, in: Capsule())
            }
            .disabled(state.phase != .ready)
            .accessibilityLabel("Configurar as saídas. \(state.profile.label)")
            Spacer(minLength: 0)
            Button { model.inset.toggle() } label: {
                Image(systemName: model.inset ? "rectangle.split.2x1" : "pip")
                    .font(.title3).frame(width: 40, height: 44)
            }.accessibilityLabel(model.inset ? "Ecrã dividido" : "Imagem sobre imagem")
            cameraMenu
        }
        .lineLimit(1).minimumScaleFactor(0.7)
    }

    private func lensTitle(_ lens: Lens) -> String {
        if lens == .front { return lens.name }
        return "\(lens.name) · \(state.capabilities.lensNames[lens] ?? lens.name)"
    }

    private var cameraMenu: some View {
        Menu {
            Section("Uma câmara · dois enquadramentos") {
                ForEach(state.capabilities.routes.filter { !$0.isMulti }) { route in
                    routeButton(route, label: lensTitle(route.primary))
                }
            }
            let pairs = state.capabilities.routes.filter { $0.isMulti }
            if !pairs.isEmpty {
                Section("Duas câmaras · H + V") {
                    ForEach(pairs) { route in
                        if let other = route.secondary {
                            routeButton(route, label: "\(lensTitle(route.primary)) + \(lensTitle(other))")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: state.route.isMulti ? "camera.on.rectangle.fill" : "camera.rotate")
                .font(.title3).frame(width: 40, height: 44).foregroundStyle(Palette.mint)
        }
        .disabled(state.phase != .ready)
        .accessibilityLabel("Selecionar câmara ou par de câmaras")
    }

    private func routeButton(_ route: CameraRoute, label: String) -> some View {
        Button { model.engine?.select(route: route) } label: {
            if state.route == route { Label(label, systemImage: "checkmark") }
            else { Text(label) }
        }
    }

    private var toolStrip: some View {
        HStack(spacing: 8) {
            if !state.route.isMulti && state.route.primary != .front {
                let lenses = state.capabilities.routes.filter { !$0.isMulti && $0.primary != .front }
                ForEach(lenses) { route in
                    lensButton(route, factor: 1, title: state.capabilities.lensNames[route.primary] ?? route.primary.name)
                    if route.primary == .main && state.capabilities.zoom.contains(2) && state.route == .rear {
                        lensButton(route, factor: 2, title: state.capabilities.native2x ? "2× S" : "2× D")
                    }
                }
            } else {
                Text(state.route.label).font(.caption.weight(.medium)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if state.profile.log { Text("LOG").font(.caption2.bold()).foregroundStyle(Palette.gold) }
            else if state.kind == .video && state.profile.quality != .standard {
                Text(state.profile.quality.title).font(.caption2.bold()).foregroundStyle(Palette.gold)
            }
            if state.capabilities.standard {
                Button { model.engine?.select(stabilize: !state.controls.stabilize) } label: {
                    Image(systemName: state.controls.stabilize ? "hand.raised.fill" : "hand.raised")
                        .foregroundStyle(state.conditions.stabilized ? Palette.mint : .white).frame(width: 36, height: 40)
                }.disabled(state.phase != .ready).accessibilityLabel("Estabilização padrão")
                    .accessibilityValue(state.conditions.stabilized ? "Ativa" : "Inativa")
            }
            if !state.route.isMulti && state.capabilities.routes.contains(CameraRoute(primary: .front)) {
                Button {
                    model.engine?.select(route: state.route.primary == .front ? .rear : CameraRoute(primary: .front))
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera.fill").frame(width: 38, height: 40)
                }.disabled(state.phase != .ready).accessibilityLabel("Alternar entre frontal e traseira")
            }
        }
        .frame(height: 40)
        .minimumScaleFactor(0.7)
    }

    private func lensButton(_ route: CameraRoute, factor: Double, title: String) -> some View {
        let active = state.route == route && abs(state.controls.zoom - factor) < 0.01
        return Button {
            if route == state.route { model.engine?.adjust(zoom: factor) }
            else { model.engine?.select(route: route) }
        } label: {
            Text(title).font(.system(.caption, design: .rounded, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 6).frame(minWidth: 39, minHeight: 34)
                .foregroundStyle(active ? Color.black : Color.white)
                .background(active ? Palette.mint : Palette.panel, in: Capsule())
        }
        .disabled(!state.phase.takesInput || (state.phase != .ready && route != state.route))
        .accessibilityLabel(factor == 2 ? (state.capabilities.native2x ? "2× recorte do sensor" : "2× zoom digital") : lensTitle(route.primary))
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
                    Text(state.sourceSize ?? state.route.label)
                        .font(.caption.monospacedDigit()).foregroundStyle(Palette.secondary)
                }
            }.lineLimit(1).minimumScaleFactor(0.8)
            GeometryReader { box in
                let w = box.size.width
                let h = box.size.height
                if model.inset {
                    let isLandscape = wide != model.swapInset
                    let main: VideoSide = isLandscape ? .horizontal : .vertical
                    let other: VideoSide = isLandscape ? .vertical : .horizontal
                    let ratio = isLandscape ? 16.0 / 9.0 : 9.0 / 16.0
                    let mainW = max(1, min(w, h * ratio))
                    let smallW = max(1, min(w * 0.44, h * 0.52 / ratio))
                    ZStack(alignment: .bottomTrailing) {
                        pane(main).frame(width: mainW, height: mainW / ratio)
                            .frame(width: w, height: h)
                        pane(other).frame(width: smallW, height: smallW * ratio)
                            .overlay { RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.7), lineWidth: 1) }
                            .shadow(color: .black.opacity(0.5), radius: 5)
                            .overlay(alignment: .bottomTrailing) {
                                Button { model.swapInset.toggle() } label: {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .frame(width: 36, height: 36).background(.black.opacity(0.65), in: Circle())
                                }.padding(5).accessibilityLabel("Trocar visores")
                            }
                            .padding(6)
                    }
                } else if wide {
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
            if wide || model.inset {
                HStack(spacing: 12) {
                    if state.kind == .video { Meter(state: state).frame(maxWidth: 90) }
                    Label(state.conditions.caption, systemImage: "thermometer.medium")
                    if let space = state.conditions.availableBytes {
                        Label(ByteCountFormatter.string(fromByteCount: space, countStyle: .file), systemImage: "internaldrive")
                    }
                    if state.phase.isBusy && state.kind == .video {
                        Text(String(format: "%.1f/%.1f", state.horizontalFPS, state.verticalFPS))
                    }
                }.lineLimit(1).font(.caption2.monospacedDigit()).foregroundStyle(Palette.secondary)
                    .minimumScaleFactor(0.65)
            }
            if state.losses > 0 && state.phase.isBusy {
                Text("\(state.losses) perdas · \(state.lossDetail ?? "")").font(.caption2.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(Palette.gold)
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
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 12))
        let dock = vertical ? AnyLayout(HStackLayout(spacing: 2)) : AnyLayout(VStackLayout(spacing: 1))
        let modes = vertical ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 20))
        return dock {
            modes {
                ForEach(CaptureKind.allCases) { kind in
                    Button { if state.kind != kind { model.engine?.select(kind: kind) } } label: {
                        Text(kind.rawValue.uppercased())
                            .font(.system(.caption, design: .rounded, weight: .bold))
                            .foregroundStyle(state.kind == kind ? Palette.gold : Palette.secondary)
                            .padding(.horizontal, 5).frame(minHeight: 32)
                    }.disabled(state.phase != .ready)
                }
            }
            layout {
            Button { tuning = false; model.openLibrary() } label: {
                dockIcon("rectangle.stack.fill", caption: "Biblioteca")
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
            .frame(width: vertical ? 80 : nil, height: vertical ? nil : 80)
        }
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
                        .fill(state.kind == .photo ? Color.white : Palette.recording)
                        .frame(width: stop ? 30 : 60, height: stop ? 30 : 60)
                }
            }
            .frame(width: 80, height: 80)
            .animation(.easeOut(duration: 0.16), value: stop)
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.55)
        .accessibilityIdentifier("record")
        .accessibilityLabel(stop ? "Parar gravação dupla" : (state.kind == .photo ? "Tirar duas fotos" : "Gravar dois vídeos"))
    }
}

@MainActor
private struct OutputSettings: View {
    @ObservedObject var model: CameraModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: CaptureProfile

    init(model: CameraModel) {
        self.model = model
        _draft = State(initialValue: model.state.profile)
    }

    private var video: Bool { model.state.kind == .video }
    private var choices: [CaptureProfile] {
        let caps = model.state.capabilities
        return caps.profiles + caps.alternateColorProfiles
    }

    private var matching: [CaptureProfile] { choices.filter { $0.log == draft.log && $0.quality == draft.quality } }

    private func field(_ side: VideoSide) -> some View {
        let peer: VideoSide = side == .horizontal ? .vertical : .horizontal
        let rates = CaptureProfile.rates.filter { rate in
            matching.contains { $0[side].fps == rate && $0[side].resolution == draft[side].resolution &&
                $0[peer].resolution == draft[peer].resolution && $0.isPAL == draft.isPAL }
        }
        return Section {
            Picker("Resolução", selection: Binding(get: { draft[side].resolution }, set: { value in
                var next = draft
                next[side].resolution = value
                if choices.contains(next) { draft = next }
            })) {
                ForEach(Resolution.allCases.filter { res in
                    var next = draft
                    next[side].resolution = res
                    return choices.contains(next)
                }) { resolution in Text(resolution.name).tag(resolution) }
            }.pickerStyle(.segmented)
            if video {
                Picker("FPS", selection: Binding(get: { draft[side].fps }, set: { value in
                    var next = draft
                    next[side].fps = value
                    if !choices.contains(next) { next[peer].fps = value }
                    if choices.contains(next) { draft = next }
                })) {
                    ForEach(rates, id: \.self) { rate in Text("\(rate) FPS").tag(rate) }
                }.pickerStyle(.segmented)
            }
        } header: {
            Text("\(side.label)  ·  \(side.ratio)").foregroundStyle(side == .horizontal ? Palette.gold : Palette.mint)
        }
    }

    private var presets: [CaptureProfile] {
        [30, 50, 60].map { CaptureProfile(.uhd, $0, .hd, $0, quality: draft.quality, log: draft.log) }
            .filter { choices.contains($0) }
    }

    private var palSwitch: CaptureProfile? {
        let rate = draft.isPAL ? 30 : 25
        let other = matching.filter { $0.isPAL != draft.isPAL && $0.horizontal.resolution == draft.horizontal.resolution &&
            $0.vertical.resolution == draft.vertical.resolution && $0.horizontal.fps == $0.vertical.fps }
        return other.first(where: { $0.fps == rate }) ?? other.first
    }

    var body: some View {
        NavigationStack {
            Form {
                if video && choices.contains(.mixedPro) {
                    Section {
                        Toggle("60 FPS · vertical ProRes LT", isOn: Binding(get: { draft == .mixedPro }, set: { enabled in
                            if enabled { draft = .mixedPro }
                            else if choices.contains(.mixed30) { draft = .mixed30 }
                            else if let safe = choices.first(where: { !$0.log && $0.quality == .standard }) { draft = safe }
                        }))
                    } footer: {
                        Text("Horizontal 4K HEVC e vertical 1080p ProRes 422 LT. Cerca de 2 GB/min para o par na app. A cópia para Fotos pode duplicar o espaço. A fonte SDR mantém o detalhe de 8 bits.")
                    }
                }
                if video && !presets.isEmpty && draft != .mixedPro {
                    Section("Atalhos · 4K horizontal + 1080p vertical") {
                        HStack(spacing: 10) {
                            ForEach(presets) { p in
                                Button("\(p.fps) FPS") { draft = p }
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .foregroundStyle(draft == p ? Color.black : Color.white)
                                    .background(draft == p ? Palette.mint : Color.white.opacity(0.09), in: Capsule())
                            }
                        }.buttonStyle(.plain)
                    }
                }
                if draft != .mixedPro {
                    field(.horizontal)
                    field(.vertical)
                }
                if video && draft == .mixedPro {
                    Section("Perfil de grande volume") {
                        LabeledContent("Horizontal", value: "3840 × 2160 · 60 FPS")
                        LabeledContent("Vertical", value: "1080 × 1920 · 60 FPS")
                        Text("A gravação continua num perfil mais leve se a pressão ou as perdas aumentarem.")
                            .font(.footnote)
                    }
                } else if video {
                    Section {
                        if palSwitch != nil {
                            Toggle("PAL · 25 / 50 FPS", isOn: Binding(get: { draft.isPAL }, set: { _ in
                                if let target = palSwitch { draft = target }
                            }))
                        }
                        Picker("Qualidade", selection: Binding(get: { draft.quality }, set: { q in
                            var p = draft
                            p.quality = q
                            if choices.contains(p) { draft = p }
                        })) {
                            ForEach(EncodingQuality.allCases.filter { q in
                                guard q != .proResLT else { return false }
                                var p = draft
                                p.quality = q
                                return choices.contains(p)
                            }) { q in Text(q.title).tag(q) }
                        }.pickerStyle(.segmented)
                        if model.state.capabilities.log {
                            var other: CaptureProfile {
                                var copy = draft
                                copy.log.toggle()
                                return copy
                            }
                            Toggle("Apple Log · HEVC 10 bits", isOn: Binding(get: { draft.log }, set: { _ in
                                if choices.contains(other) { draft = other }
                            })).disabled(!choices.contains(other))
                        }
                        LabeledContent("Débito total de vídeo", value: String(format: "≈ %.1f Mb/s", Double(draft.totalBitRate) / 1e6))
                    } footer: {
                        Text("Cada saída usa fotogramas reais. A outra cadência ajusta-se se não for um divisor exato. Eco reduz o débito e a atualização do visor. Alta aumenta o débito em 35%.")
                    }
                    Section {
                        Text("Os perfis dependem das câmaras e da pressão do sistema. Em caso de sobrecarga, a gravação continua noutro par de ficheiros, com uma pausa possível.")
                        if !draft.log && !model.state.capabilities.unstableProfiles.isEmpty {
                            Text("Desempenho insuficiente nas medições deste iPhone. Perfis SDR retirados")
                            ForEach(model.state.capabilities.unstableProfiles, id: \.self) { name in
                                Text(name).font(.footnote).foregroundStyle(Palette.gold)
                            }
                        }
                        if draft.horizontal.resolution == .uhd && draft.vertical.resolution == .uhd {
                            Text("Duas saídas 4K exigem mais do iPhone. Experimenta 4K + 1080p para 50 ou 60 FPS.")
                                .foregroundStyle(Palette.gold)
                        }
                    }.font(.footnote)
                } else {
                    Text("Duas fotos JPEG do mesmo instante, obtidas da sessão de câmara. A resolução indicada é a de saída. O visor identifica o recorte ampliado.")
                        .font(.footnote)
                }
            }
            .navigationTitle(video ? "Saídas de vídeo" : "Saídas de foto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Aplicar") {
                        if draft != model.state.profile { model.engine?.select(profile: draft) }
                        dismiss()
                    }.disabled(!choices.contains(draft) || model.state.phase != .ready)
                }
            }
        }.tint(Palette.mint)
    }
}
