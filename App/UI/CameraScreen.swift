import SwiftUI
import UIKit

enum Palette {
    static let base = Color.black
    static let panel = Color(red: 0.035, green: 0.14, blue: 0.15)
    static let blue = Color(red: 0.54, green: 0.96, blue: 0.82)
    static let lilac = Color(red: 0.62, green: 0.89, blue: 0.96)
    static let recording = Color(red: 1, green: 0.19, blue: 0.10)
    static let secondary = Color(white: 0.73)
}

/// One lightweight surface per control. Heat and accessibility take precedence.
private struct CameraGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let lowPower: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if opaque || lowPower {
            content.background(Palette.panel, in: Capsule())
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.interactive(), in: Capsule())
            } else {
                fallback(content)
            }
            #else
            fallback(content)
            #endif
        }
    }

    private func fallback(_ content: Content) -> some View {
        content.background(.ultraThinMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.65), .white.opacity(0.12),
                    .white.opacity(0.36)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
    }
}

struct CameraMark: View {
    var body: some View {
        Image("DailyVlogMark")
            .resizable()
            .scaledToFit()
            .frame(width: 42, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
    @State private var confirmUpscale: UpscaleConsent?
    @ObservedObject private var projects = ProjectStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tuning = false
    @State private var qualityOpen = false
    private var state: CameraState { model.state }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height
            let menuOnDivider = !wide && !floating && state.route.isMulti && !state.phase.isBusy
            if state.phase == .failed {
                unavailable
            } else {
                ZStack {
                    liveStage(topInset: proxy.safeAreaInsets.top)
                        .ignoresSafeArea()
                    LinearGradient(colors: [.black.opacity(0.34), .clear, .clear, .black.opacity(0.47)],
                                   startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea().allowsHitTesting(false)
                    VStack(spacing: 8) {
                        header(wideControls: wide)
                        warnings
                        Spacer(minLength: 0)
                        if wide {
                            HStack {
                                controls(showMenu: true)
                                Spacer()
                            }
                        } else {
                            controls(showMenu: !menuOnDivider)
                            dock(vertical: false)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    if menuOnDivider {
                        lensControls.offset(y: (proxy.safeAreaInsets.bottom - proxy.safeAreaInsets.top) / 2)
                    }
                    if wide {
                        HStack {
                            Spacer()
                            dock(vertical: true).frame(maxHeight: 264)
                        }.padding(.trailing, 10)
                    }
                }
            }
        }
        .background(Palette.base.ignoresSafeArea())
        .onChange(of: state.route) { _, _ in model.swapInset = false }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .confirmationDialog("Ampliar para 4K?",
                            isPresented: Binding(get: { confirmUpscale != nil }, set: { if !$0 { confirmUpscale = nil } }),
                            titleVisibility: .visible, presenting: confirmUpscale) { consent in
            let aligned = CaptureProfile.alignedProRes(state.conditions.rotation, quality: state.profile.quality)
            if state.profile.dualProRes && state.profile != aligned && state.capabilities.profiles.contains(aligned) {
                Button(aligned.vertical.resolution == .uhd ? "Usar 4K vertical" : "Usar 4K horizontal") {
                    model.engine?.select(profile: aligned)
                }
            }
            let hd = CaptureProfile.hd30.withLayout(state.profile.layout)
            if state.capabilities.profiles.contains(hd) {
                Button("Usar 1080p30") { model.engine?.select(profile: hd) }
            }
            Button("Gravar com ampliação") {
                if state.phase == .ready && state.kind == .video { model.toggleRecording(consent: consent) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { consent in
            let names = VideoSide.allCases.filter { consent.sides.contains($0) }
                .map { state.route.outputName($0, profile: consent.profile) }.joined(separator: " e ")
            Text("\(names) em 4K com ampliação. A imagem pode perder nitidez.")
        }
        .sheet(isPresented: $tuning) { CameraAdjustments(model: model, close: { tuning = false }) }
        .sheet(isPresented: $qualityOpen, onDismiss: model.outputsDismissed) { OutputSettings(model: model) }
        .fullScreenCover(isPresented: $model.calibrationOpen, onDismiss: model.libraryDismissed) {
            CalibrationScreen().preferredColorScheme(.dark)
        }
        .onAppear { if scenePhase == .active { model.resume() } }
        .onChange(of: tuning || qualityOpen) { _, open in model.otherSheetOpen = open }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.resume()
            case .background: model.enterBackground()
            default: break
            }
        }
        .sheet(isPresented: $model.libraryOpen, onDismiss: model.libraryDismissed) { LibraryScreen() }
        .sheet(item: $model.review, onDismiss: model.libraryDismissed) { target in TakeReviewSheet(take: target.id) }
    }

    /// "Projeto / Sessão · Take 004" while recording, otherwise the next take.
    private var takeTitle: String {
        if projects.warning != nil { return "Verifica os projetos" }
        let book = projects.book
        if let take = state.take, let entry = book.entry(take) {
            return "\(book.activeTitle) · \(ProjectBook.takeLabel(entry.number))"
        }
        let next = book.scene(book.activeScene)?.nextTake ?? 1
        return "\(book.activeTitle) · \(ProjectBook.takeLabel(next))"
    }

    private var motion: Animation? {
        reduceMotion || state.conditions.load >= .serious ? nil : .snappy(duration: 0.26)
    }

    private var glass: CameraGlass { CameraGlass(lowPower: state.conditions.load >= .serious) }
    private var floating: Bool { model.inset }

    private func glassIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 18, weight: .semibold))
            .frame(width: 44, height: 44).contentShape(Circle()).modifier(glass)
    }

    private var formatTitle: String {
        if state.profileBlocked { return "Rever ProRes" }
        if let speed = state.timelapse { return "\(speed)×" }
        if state.kind == .photo { return "Foto" }
        let p = state.profile
        let rates = p.fps == p.minimumFPS ? "\(p.fps)" : "\(p.horizontal.fps)/\(p.vertical.fps)"
        let size = p.isUHD ? (p.vertical.resolution == p.horizontal.resolution ? "4K" : "4K+HD") : "HD"
        let signal = p.log ? " Log" : (p.hdr ? " HDR" : (p.quality.proRes ? (p.quality == .proResLT ? " LT" : " HQ") : ""))
        return "\(size)  \(rates)\(signal)"
    }

    private func header(wideControls: Bool) -> some View {
        HStack(spacing: 9) {
            if state.capabilities.torch {
                Button { model.engine?.adjust(torch: !state.controls.torch) } label: {
                    glassIcon(state.controls.torch ? "bolt.fill" : "bolt.slash.fill")
                        .foregroundStyle(state.controls.torch ? Palette.blue : .white)
                }.disabled(!state.phase.takesInput).accessibilityLabel("Lanterna")
            }
            if state.phase.isBusy {
                HStack(spacing: 6) {
                    if state.phase == .paused { Image(systemName: "pause.fill") }
                    else { Circle().fill(Palette.recording).frame(width: 8, height: 8) }
                    Text(state.phase.canStop ? state.elapsed.clockText : state.phase.caption)
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                    if state.part > 1 { Text("· \(state.part)") }
                }.padding(.horizontal, 12).frame(height: 40).modifier(glass)
            }
            Spacer(minLength: 0)
            if !state.phase.isBusy {
                Button { qualityOpen = true } label: {
                    Text(formatTitle).font(.subheadline.bold()).monospacedDigit()
                        .padding(.horizontal, 14).frame(height: 44).modifier(glass)
                }.disabled(state.phase != .ready).accessibilityIdentifier("outputs")
                    .accessibilityLabel("Saídas e calibração. \(state.profile.label). \(takeTitle)")
            }
            Button {
                withAnimation(motion) { model.cycleLayout() }
            } label: {
                glassIcon(floating ? "rectangle.split.1x2" : "rectangle.inset.topright.filled")
            }
            .accessibilityIdentifier("previewLayout")
            .accessibilityLabel(floating ? "Usar tela dividida" :
                (state.route.frontAndBack ? "Usar câmera flutuante" : "Sobrepor enquadramentos"))
            Button { tuning = true } label: { glassIcon("slider.horizontal.3") }
                .disabled(!state.phase.takesInput).accessibilityLabel("Ajustes, foto e orientações")
        }
        .padding(.trailing, wideControls ? 76 : 0)
        .lineLimit(1).minimumScaleFactor(0.64)
    }

    private func mode(_ title: String, paired: Bool) -> some View {
        let active = state.route.isMulti == paired
        return Button {
            guard !active else { return }
            if paired, let route = frontBackRoute { model.engine?.select(route: route) }
            else { model.engine?.select(route: .rear) }
        } label: {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                .foregroundStyle(active ? Color.black : Color.white)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(active ? Palette.blue : .clear, in: Capsule()).contentShape(Capsule())
        }
        .disabled(state.phase != .ready || (paired && frontBackRoute == nil && !active))
        .accessibilityIdentifier(paired ? "frontAndBack" : "singleCamera")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func controls(showMenu: Bool) -> some View {
        VStack(spacing: 8) {
            if !state.phase.isBusy {
                if showMenu { lensControls }
                if state.kind == .video {
                    HStack(spacing: 0) {
                        mode("Duplo", paired: false)
                        mode(state.route.isMulti && !state.route.frontAndBack ? "Duas lentes" : "Frente + atrás",
                             paired: true)
                    }
                    .padding(4).frame(maxWidth: 294).modifier(glass)
                    .animation(motion, value: state.route)
                } else {
                    Button("Voltar ao vídeo") { model.engine?.select(kind: .video) }
                        .font(.subheadline.bold()).padding(.horizontal, 16).frame(height: 44).modifier(glass)
                        .disabled(state.phase != .ready)
                }
            } else if state.phase.canStop && state.timelapse == nil {
                Meter(state: state).frame(width: 104, height: 24).padding(.horizontal, 10).modifier(glass)
            }
        }
    }

    private func lensTitle(_ lens: Lens) -> String {
        if lens == .front { return lens.name }
        return "\(lens.name) · \(state.capabilities.lensNames[lens] ?? lens.name)"
    }

    private var frontBackRoute: CameraRoute? {
        let routes = state.capabilities.routes
        if state.route.primary == .ultra,
           let wide = routes.first(where: { $0.primary == .ultra && $0.secondary == .front }) { return wide }
        return routes.first { $0.primary == .main && $0.secondary == .front }
            ?? routes.first { $0.frontAndBack && $0.primary != .front }
    }

    private var lensControls: some View {
        HStack(spacing: 8) {
            if state.route.frontAndBack {
                let lenses = [Lens.ultra, .main].filter {
                    state.capabilities.routes.contains(state.route.replacingRear(with: $0))
                }
                HStack(spacing: 0) {
                    ForEach(lenses) { lens in
                        let selected = state.route == state.route.replacingRear(with: lens)
                        Button { model.selectRearLens(lens) } label: {
                            Text(lens == .ultra ? "0,5×" : "1×")
                                .font(.subheadline.bold()).monospacedDigit()
                                .foregroundStyle(selected ? Color.black : Color.white)
                                .frame(width: 50, height: 44)
                                .background(selected ? Palette.blue : Color.clear, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .disabled(state.phase != .ready)
                        .accessibilityLabel(lens == .ultra ? "Traseira 0,5×" : "Traseira 1×")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(2).modifier(glass)
            }
            cameraMenu
        }
    }

    private var cameraMenu: some View {
        Menu {
            Section("Captura") {
                Button(state.kind == .video ? "Foto dupla" : "Gravar vídeo") {
                    model.engine?.select(kind: state.kind == .video ? .photo : .video)
                }
                if state.route == .rear && state.capabilities.zoom.contains(2) {
                    Button(state.capabilities.native2x ? "2× · sensor" : "2× · digital") {
                        model.engine?.adjust(zoom: 2)
                    }
                }
            }
            Section("Uma câmera") {
                ForEach(state.capabilities.routes.filter { !$0.isMulti }) { route in
                    Button(lensTitle(route.primary)) {
                        if state.route == route { model.engine?.adjust(zoom: 1) }
                        else { model.engine?.select(route: route) }
                    }
                }
            }
            let pairs = state.capabilities.routes.filter { $0.isMulti }
            if !pairs.isEmpty {
                Section("Duas câmeras") {
                    ForEach(pairs) { route in
                        Button(route.label) { model.engine?.select(route: route) }
                    }
                }
            }
            if state.kind == .video && state.route.isMulti {
                Section("Orientação de cada arquivo") {
                    ForEach(VideoSide.allCases) { channel in
                        let p = state.profile
                        let next: VideoSide = p.layout[channel] == .horizontal ? .vertical : .horizontal
                        Button("\(state.route.cameraName(channel)) → \(next.ratio)") {
                            model.engine?.select(profile: p.withLayout(p.layout.changing(channel, to: next)))
                        }
                    }
                }
            }
        } label: {
            Text(lensDisplay).font(.subheadline.weight(.semibold)).monospacedDigit()
                .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 44).modifier(glass)
        }
        .disabled(state.phase != .ready)
        .accessibilityLabel("Lentes, orientação e foto. \(lensDisplay)")
    }

    private var lensDisplay: String {
        if state.route.isMulti {
            let layout = state.profile.layout
            return "\(layout[.horizontal].ratio)  /  \(layout[.vertical].ratio)"
        }
        if state.route.primary == .front { return "Frontal" }
        if state.controls.zoom > 1.01 {
            return String(format: "%.1f×", state.controls.zoom)
        }
        return state.capabilities.lensNames[state.route.primary] ?? "1×"
    }

    private var unavailable: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "camera.fill").font(.system(size: 42)).foregroundStyle(Palette.blue)
            Text("Câmara indisponível").font(.title2.bold())
            Text(state.message ?? "Confere o acesso à câmara e ao microfone.")
                .multilineTextAlignment(.center).foregroundStyle(Palette.secondary)
            Button(model.permissionDenied ? "Abrir Definições" : "Tentar novamente") {
                if model.permissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                } else { model.resume() }
            }
            .buttonStyle(.borderedProminent).tint(Palette.blue).foregroundStyle(.black)
            Button("Abrir vídeos locais") { model.openLibrary() }
                .padding(8)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    private func liveStage(topInset: CGFloat) -> some View {
        GeometryReader { proxy in
            let layout = PreviewLayout(size: proxy.size, layout: state.profile.layout, multi: state.route.isMulti,
                                       frontFirst: state.route.primary == .front, floating: floating,
                                       swapped: state.route.isMulti && model.swapInset, topInset: topInset)
            ZStack(alignment: .topLeading) {
                ForEach(VideoSide.allCases) { side in
                    let frame = layout.rect(for: side)
                    let over = floating && side != layout.main
                    let shape = RoundedRectangle(cornerRadius: over ? (state.route.isMulti ? 25 : 6) : 0,
                                                 style: .continuous)
                    let fill = PreviewLayout.fillsBounds(frontBack: state.route.frontAndBack,
                                                         inset: over, showWhole: model.fullFrames)
                    Viewfinder(model: model, side: side, fill: fill)
                        .frame(width: frame.width, height: frame.height)
                        .clipShape(shape)
                        .overlay {
                            if over {
                                shape.strokeBorder(.white.opacity(0.94), lineWidth: 1.8)
                                    .shadow(color: .black.opacity(0.35), radius: 2)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay(alignment: .topLeading) {
                            if over && !state.route.isMulti {
                                Text(state.profile.layout[side].ratio)
                                    .font(.caption.bold()).shadow(color: .black, radius: 3)
                                    .padding(9).allowsHitTesting(false)
                            }
                        }
                        .position(x: frame.midX, y: frame.midY)
                        .zIndex(side == layout.main ? 0 : 1)
                }
            }
            .background(Color.white.opacity(0.7))
            .clipped()
        }
    }

    @ViewBuilder private var warnings: some View {
        if state.phase == .ready && state.blackPreview && state.videoReady && state.conditions.load < .serious {
            Button { model.engine?.restartBlackPreview() } label: {
                Label("Imagem preta. Confira a lente e a luz. Toque para reiniciar a câmera.",
                      systemImage: "arrow.clockwise")
                    .font(.footnote.weight(.medium)).padding(10)
                    .background(Palette.panel.opacity(0.93), in: RoundedRectangle(cornerRadius: 16))
            }
            .accessibilityIdentifier("restartBlackPreview")
        } else if let message = state.recoveryMessage ?? state.message ?? state.readiness {
            Button { model.engine?.dismissMessage() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                    Text(message).multilineTextAlignment(.leading).lineLimit(3).minimumScaleFactor(0.76)
                    if state.message != nil && state.recoveryMessage == nil { Image(systemName: "xmark") }
                }
                .font(.footnote.weight(.medium)).padding(10)
                .background(Palette.panel.opacity(0.93), in: RoundedRectangle(cornerRadius: 16))
            }.disabled(state.message == nil || state.recoveryMessage != nil)
        }
        if state.losses > 0 && state.phase.isBusy {
            Text("\(state.losses) perdas · \(state.lossDetail ?? "")").font(.caption2.monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.65).padding(8).background(.black.opacity(0.72), in: Capsule())
        }
    }

    private func dock(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            Spacer(minLength: 0)
            if state.phase.canStop {
                let paused = state.phase == .paused
                Button { model.engine?.togglePause() } label: {
                    glassIcon(paused ? "play.fill" : "pause.fill")
                }.disabled((state.phase != .recording && !paused) || state.timelapse != nil)
                    .accessibilityIdentifier("pauseResume")
                    .accessibilityLabel(paused ? "Retomar os dois vídeos" : "Pausar os dois vídeos")
            } else {
                Button { model.openLibrary() } label: {
                    CameraMark().overlay(alignment: .bottomTrailing) {
                        Image(systemName: "photo.on.rectangle").font(.caption2.bold())
                            .padding(4).background(.black.opacity(0.65), in: Circle()).offset(x: 4, y: 4)
                    }.frame(width: 44, height: 44)
                }.disabled(state.phase.isBusy || state.phase == .configuring)
                    .accessibilityIdentifier("library").accessibilityLabel("Biblioteca")
            }
            Spacer(minLength: 0)
            RecordButton(state: state, motion: motion) {
                tuning = false
                let preview = UpscaleConsent(profile: state.profile, enlarged: state.enlargedOutputs)
                if state.phase == .ready && state.kind == .video && !preview.sides.isEmpty {
                    confirmUpscale = preview
                } else { model.toggleRecording() }
            }
            Spacer(minLength: 0)
            if state.route.isMulti {
                Button {
                    withAnimation(motion) { model.swapInset.toggle() }
                } label: { glassIcon("arrow.triangle.2.circlepath") }
                    .accessibilityLabel("Inverter posição dos visores")
            } else if state.phase.canStop {
                Button { model.zebra.toggle() } label: {
                    glassIcon("circle.lefthalf.filled").foregroundStyle(model.zebra ? Palette.blue : .white)
                }.disabled(state.conditions.load >= .serious).accessibilityLabel("Zebra de exposição")
            } else {
                let target = state.route.primary == .front ? CameraRoute.rear : CameraRoute(primary: .front)
                Button { model.engine?.select(route: target) } label: { glassIcon("arrow.triangle.2.circlepath") }
                    .disabled(state.phase != .ready || !state.capabilities.routes.contains(target))
                    .accessibilityLabel("Alternar entre frontal e traseira")
            }
            Spacer(minLength: 0)
        }
        .frame(width: vertical ? 80 : nil, height: vertical ? nil : 80)
    }
}

private struct RecordButton: View {
    let state: CameraState
    let motion: Animation?
    let action: () -> Void
    var body: some View {
        let stop = state.phase.canStop
        let enabled = stop || state.canStart
        Button(action: action) {
            ZStack {
                Circle().fill(.black.opacity(0.15)).frame(width: 72, height: 72)
                Circle().stroke(state.phase == .paused ? Palette.lilac : Color.white, lineWidth: 3)
                    .frame(width: 72, height: 72)
                if !stop && state.phase.isBusy {
                    ProgressView().tint(.white)
                } else {
                    RoundedRectangle(cornerRadius: stop ? 7 : 31, style: .continuous)
                        .fill(state.kind == .photo ? Color.white : Palette.recording)
                        .frame(width: stop ? 30 : 60, height: stop ? 30 : 60)
                }
            }
            .frame(width: 80, height: 80)
            .animation(motion, value: state.phase)
            .animation(motion, value: state.kind)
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
        _draft = State(initialValue: model.state.recoveryMessage == nil ? model.state.profile : model.state.requestedVideo)
    }

    private var video: Bool { model.state.kind == .video }
    private var unchanged: Bool {
        draft == model.state.profile || (model.state.recoveryMessage != nil && draft == model.state.requestedVideo)
    }
    private var choices: [CaptureProfile] {
        let caps = model.state.capabilities
        return caps.profiles + caps.alternateColorProfiles
    }

    private var matching: [CaptureProfile] {
        choices.filter { $0.log == draft.log && $0.hdr == draft.hdr && $0.quality == draft.quality }
    }
    /// The fixed ProRes profiles hide the per-framing pickers.
    private var fixed: Bool { draft.quality.proRes }
    private var safeDefault: CaptureProfile? {
        let hd = CaptureProfile.hd30.withLayout(model.state.profile.layout)
        return choices.contains(hd) ? hd : choices.first(where: { !$0.tenBit && $0.quality == .standard })
    }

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
            Text(model.state.route.isMulti ? model.state.route.outputName(side, profile: draft) : "\(side.label)  ·  \(side.ratio)").foregroundStyle(side == .horizontal ? Palette.lilac : Palette.blue)
        }
    }

    private let lastChoice = VideoPreference.read()

    private var quickProfiles: some View {
        let options = VideoPreference.shortcuts(available: choices, layout: model.state.profile.layout,
                                                rotation: model.state.conditions.rotation)
        return Section("Gravação rápida") {
            ForEach(options) { profile in
                let axis: VideoSide = profile.horizontal.resolution == .uhd ? .horizontal : .vertical
                let title = profile.isUHD
                    ? "4K \(model.state.route.outputName(axis, profile: profile)) + 1080p · 30 fps"
                    : (profile.fps == 30 ? "1080p · 30 fps  (padrão)" : "1080p · 60 fps")
                Button { draft = profile } label: {
                    HStack {
                        Text(title)
                        Spacer()
                        if draft == profile { Image(systemName: "checkmark") }
                    }.contentShape(Rectangle())
                }.accessibilityAddTraits(draft == profile ? .isSelected : [])
            }
            if !model.state.route.isMulti && choices.contains(lastChoice) && !options.contains(lastChoice) {
                Button("Última seleção · " + lastChoice.label) { draft = lastChoice }
            }
        }
    }

    private var palSwitch: CaptureProfile? {
        let rate = draft.isPAL ? 30 : 25
        let other = matching.filter { $0.isPAL != draft.isPAL && $0.horizontal.resolution == draft.horizontal.resolution &&
            $0.vertical.resolution == draft.vertical.resolution && $0.horizontal.fps == $0.vertical.fps }
        return other.first(where: { $0.fps == rate }) ?? other.first
    }

    private var dualProResSection: some View {
        let options = choices.filter { $0.dualProRes }
        let rotation = model.state.conditions.rotation
        let formats: [EncodingQuality] = [.proResLT, .proResHQ]
        return Section {
            Toggle("ProRes 422 · 4K + 1080p · 30 FPS", isOn: Binding(get: { draft.dualProRes }, set: { enabled in
                if enabled {
                    let aligned = CaptureProfile.alignedProRes(rotation, quality: .proResLT)
                    if let first = options.first { draft = options.contains(aligned) ? aligned : first }
                } else if let safe = safeDefault { draft = safe }
            }))
            if draft.dualProRes {
                Picker("Compressão", selection: Binding(get: { draft.quality }, set: { quality in
                    var candidate = draft
                    candidate.quality = quality
                    if options.contains(candidate) { draft = candidate }
                })) {
                    ForEach(formats.filter { q in
                        options.contains { $0.quality == q && $0.horizontal == draft.horizontal }
                    }) { q in Text(q == .proResLT ? "LT · duração" : "HQ · detalhe").tag(q) }
                }.pickerStyle(.segmented)
                Picker("Saída em 4K", selection: $draft) {
                    ForEach(options.filter { $0.quality == draft.quality }) { option in
                        Text(option.horizontal.resolution == .uhd ? "Horizontal" : "Vertical").tag(option)
                    }
                }.pickerStyle(.segmented)
                Text(model.state.capabilities.sensorSummary)
                if draft != CaptureProfile.alignedProRes(rotation, quality: draft.quality) {
                    Text("Para evitar ampliação, gira o iPhone ou troca a saída 4K. Usa recorte 1×.").foregroundStyle(Palette.lilac)
                }
            }
        } footer: {
            Text("LT usa cerca de 3,8 GB/min e HQ cerca de 8,3 GB/min para o par. A cópia para Fotos pode duplicar o espaço. Fonte SDR de 8 bits.")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if video {
                    quickProfiles
                    Section {
                        Button {
                            model.calibrationRequested = true
                            dismiss()
                        } label: {
                            Label("Calibrar 1080p · 30 e 60 FPS", systemImage: "gauge.with.dots.needle.67percent")
                        }.disabled(model.state.phase != .ready || !unchanged)
                    } footer: {
                        Text(unchanged ? "Principal ou traseira + frontal. Consulte os resultados deste iPhone." : "Aplique ou descarte as alterações antes de calibrar.")
                    }
                }
                if video && choices.contains(.mixedPro) {
                    Section {
                        Toggle("60 FPS · vertical ProRes LT", isOn: Binding(get: { draft == .mixedPro }, set: { enabled in
                            if enabled { draft = .mixedPro } else if let safe = safeDefault { draft = safe }
                        }))
                    } footer: {
                        Text("Horizontal 4K HEVC e vertical 1080p ProRes 422 LT. Cerca de 2 GB/min para o par na app. A cópia para Fotos pode duplicar o espaço. A fonte SDR mantém o detalhe de 8 bits.")
                    }
                }
                if video && choices.contains(where: { $0.dualProRes }) {
                    dualProResSection
                }
                if !fixed {
                    field(.horizontal)
                    field(.vertical)
                }
                if video && fixed {
                    Section("Perfil de grande volume") {
                        Text("Toca em Aplicar para confirmar o perfil antes de gravar.")
                        LabeledContent("Horizontal", value: "\(draft.horizontal.resolution.width) × \(draft.horizontal.resolution.height) · \(draft.horizontal.fps) FPS")
                        LabeledContent("Vertical", value: "\(draft.vertical.resolution.height) × \(draft.vertical.resolution.width) · \(draft.vertical.fps) FPS")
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
                                guard !q.proRes else { return false }
                                var p = draft
                                p.quality = q
                                return choices.contains(p)
                            }) { q in Text(q.title).tag(q) }
                        }.pickerStyle(.segmented)
                        if model.state.capabilities.log {
                            var other: CaptureProfile {
                                var copy = draft
                                copy.log.toggle()
                                copy.hdr = false
                                return copy
                            }
                            Toggle("Apple Log · HEVC 10 bits", isOn: Binding(get: { draft.log }, set: { _ in
                                if choices.contains(other) { draft = other }
                            })).disabled(!choices.contains(other))
                        }
                        if model.state.capabilities.hdr {
                            var other: CaptureProfile {
                                var copy = draft
                                copy.hdr.toggle()
                                copy.log = false
                                return copy
                            }
                            Toggle("Vídeo HDR · HLG 10 bits", isOn: Binding(get: { draft.hdr }, set: { _ in
                                if choices.contains(other) { draft = other }
                            })).disabled(!choices.contains(other))
                        }
                        LabeledContent("Débito total de vídeo", value: String(format: "≈ %.1f Mb/s", Double(draft.totalBitRate) / 1e6))
                    } footer: {
                        Text("Cada saída usa fotogramas reais. A outra cadência ajusta-se se não for um divisor exato. Eco reduz o débito e a atualização do visor. Alta aumenta o débito em 35%. Vídeo HDR grava HLG em HEVC 10 bits, só com uma câmara.")
                    }
                    Section {
                        Text("Os perfis dependem das câmaras e da pressão do sistema. Em caso de sobrecarga, a gravação continua noutro par de ficheiros, com uma pausa possível.")
                        if !draft.tenBit && !model.state.capabilities.unstableProfiles.isEmpty {
                            Text("Desempenho insuficiente nas medições deste iPhone. Perfis SDR retirados")
                            ForEach(model.state.capabilities.unstableProfiles, id: \.self) { name in
                                Text(name).font(.footnote).foregroundStyle(Palette.lilac)
                            }
                        }
                        if draft.horizontal.resolution == .uhd && draft.vertical.resolution == .uhd {
                            Text("Duas saídas 4K exigem mais do iPhone. Experimenta 4K + 1080p para 50 ou 60 FPS.")
                                .foregroundStyle(Palette.lilac)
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
                        if draft != model.state.profile || (video && draft != model.state.requestedVideo) {
                            model.engine?.select(profile: draft)
                        }
                        dismiss()
                    }.disabled(!choices.contains(draft) || model.state.phase != .ready)
                }
            }
        }.tint(Palette.blue)
        .interactiveDismissDisabled(draft != model.state.profile)
    }
}
