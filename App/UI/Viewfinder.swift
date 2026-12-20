import SwiftUI
import CoreMotion
import Combine

@MainActor
struct Viewfinder: View {
    @ObservedObject var model: CameraModel
    let side: VideoSide
    var fill = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var marker: Point2?
    @State private var lastTap = 0

    private var probeKey: String? {
        let state = model.state
        let route = state.route.id + "-" + side.rawValue
        if state.phase == .recording, let take = state.take {
            return "take-\(take.uuidString)-\(state.part)-" + route
        }
        return state.phase == .ready && ProcessInfo.processInfo.arguments.contains("-AppCamPreviewProbe") ? "idle-" + route : nil
    }

    private var focusMotion: Animation? {
        reduceMotion || model.state.conditions.load >= .serious ? nil : .easeOut(duration: 0.21)
    }

    var body: some View {
        let state = model.state
        let orientation = state.profile.layout[side]
        ZStack {
            Color.black
            if let renderer = model.renderer {
                MetalPreview(feed: model.feed, renderer: renderer, side: side,
                             refreshRate: state.previewRate,
                             previewScale: CGFloat(state.previewScale),
                             zebra: model.zebra && state.conditions.load < .serious,
                             fill: fill,
                             showContext: state.route.frontAndBack && !model.fullFrames,
                             probeKey: probeKey,
                             zoom: { model.state.framing[side].zoom },
                             tap: { point, device in
                                 let second = state.route.isMulti && side == .vertical
                                 guard state.phase.takesInput else { return }
                                 if state.followEnabled {
                                     model.engine?.follow(at: point, side: side)
                                     return
                                 }
                                 guard second ? state.capabilities.tapSecondary : state.capabilities.tapFocus else { return }
                                 withAnimation(focusMotion) {
                                     lastTap += 1
                                     marker = point
                                 }
                                 model.engine?.adjust(autofocus: true, point: device, secondary: second)
                             },
                             pinch: { zoom, _ in
                                 model.engine?.reframe(side, zoom: zoom)
                             },
                             widen: { model.widenRear(side) })
                    .accessibilityLabel("Pré-visualização \(state.route.outputName(side, profile: state.profile)), \(orientation.ratio)")
            }
            if !state.videoReady {
                ProgressView().tint(.white).allowsHitTesting(false)
            }
            GeometryReader { proxy in
                let pixels = side.size(for: state.profile)
                let rect = PreviewLayout.imageRect(image: CGSize(width: pixels.width, height: pixels.height),
                                                   in: proxy.size, fill: fill)
                ZStack {
                    if state.route.frontAndBack && !fill &&
                        (rect.width < proxy.size.width - 1 || rect.height < proxy.size.height - 1) {
                        Rectangle().strokeBorder(.white.opacity(0.7), lineWidth: 1)
                    }
                    if model.grid || model.reticle || state.guideEnabled {
                        Guides(grid: model.grid, reticle: model.reticle,
                               angle: state.guideEnabled ? state.levelAngle : nil)
                    }
                    if state.followEnabled {
                        TrackingOverlay(model: model, side: side)
                    }
                    if let marker {
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(Palette.blue, lineWidth: 1.8)
                            .frame(width: 48, height: 48).shadow(radius: 3)
                            .id(lastTap)
                            .transition(.asymmetric(insertion: .scale(scale: 1.32).combined(with: .opacity),
                                                    removal: .opacity))
                            .position(x: marker.x * rect.width, y: marker.y * rect.height)
                    }
                }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .clipped()
        .task(id: lastTap) {
            guard marker != nil else { return }
            try? await Task.sleep(for: .milliseconds(1300))
            guard !Task.isCancelled else { return }
            withAnimation(focusMotion) { marker = nil }
        }
    }
}

@MainActor
private struct CropMenu: View {
    @ObservedObject var model: CameraModel
    let side: VideoSide
    let minimum: Double
    private var factor: Double { model.state.framing[side].zoom }

    var body: some View {
        Menu {
            Section("Recorte \(model.state.profile.layout[side].ratio)") {
                Button("Preencher · 1×") { model.engine?.reframe(side, zoom: 1) }
                    .disabled(abs(factor - 1) < 0.001)
                if factor > minimum + 0.001 {
                    Button("Afastar") { model.engine?.reframe(side, zoom: factor / 1.25) }
                } else {
                    Text("Limite do sensor neste visor")
                }
                Button("Aproximar") { model.engine?.reframe(side, zoom: factor * 1.25) }
                    .disabled(factor >= 4)
            }
            if model.state.phase == .ready {
                let route = model.state.route
                let routes = model.state.capabilities.routes
                let one = CameraRoute(primary: .ultra)
                let two = side == .vertical ? CameraRoute(primary: route.primary, secondary: .ultra)
                    : CameraRoute(primary: .ultra, secondary: route.secondary ?? route.primary)
                if !route.isMulti && route != one && route.primary != .front && routes.contains(one) {
                    Section("Campo de visão mais amplo") {
                        Button("0,5× nos dois visores") { model.engine?.select(route: one) }
                    }
                }
                if route != two && routes.contains(two) {
                    Section("Duas câmaras · pode reduzir FPS ou resolução") {
                        Button("0,5× apenas no visor \(model.state.profile.layout[side].ratio)") { model.engine?.select(route: two) }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "viewfinder")
                Text(String(format: "%.2f×", factor))
            }
            .font(.system(.caption2, design: .rounded, weight: .bold)).monospacedDigit()
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.black.opacity(0.7), in: Capsule())
            .frame(minHeight: 40).contentShape(Rectangle())
        }
        .padding(.leading, 7)
        .accessibilityLabel("Recorte \(model.state.route.outputName(side, profile: model.state.profile)), independente da lente")
        .accessibilityValue(String(format: "%.2f×", factor))
    }
}

@MainActor
private struct TrackingOverlay: View {
    @ObservedObject var model: CameraModel
    let side: VideoSide
    var body: some View {
        let state = model.state
        let key: VideoSide = state.route.isMulti ? side : .horizontal
        GeometryReader { proxy in
            if let plan = model.feed.snapshot()?.geometry(side)[side] {
                let boxes = state.subjects[key] ?? []
                ForEach(Array(boxes.enumerated()), id: \.offset) { _, box in
                    if let rect = box.rect(in: plan) {
                        let chosen = state.activeTargets[key] == box && state.tracking[key] == .selected
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(chosen ? Palette.lilac : Color.white.opacity(0.82), lineWidth: chosen ? 2 : 1)
                            .frame(width: rect.size.width * proxy.size.width,
                                   height: rect.size.height * proxy.size.height)
                            .position(x: (rect.origin.x + rect.size.width / 2) * proxy.size.width,
                                      y: (rect.origin.y + rect.size.height / 2) * proxy.size.height)
                    }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if state.tracking[key] == .searching || state.tracking[key] == .lost {
                Text(state.tracking[key] == .searching ? "À procura" : "Seleciona")
                    .font(.caption2.bold()).padding(5).background(.black.opacity(0.7), in: Capsule()).padding(6)
            }
        }
    }
}

struct SoundColumn: View {
    let state: CameraState

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: state.audioReady ? "mic.fill" : "mic.slash").font(.body)
            GeometryReader { proxy in
                let h = max(1, (proxy.size.height - 22) / 12)
                VStack(spacing: 2) {
                    ForEach((0..<12).reversed(), id: \.self) { i in
                        let color = i >= 10 ? Palette.recording : (i >= 8 ? Palette.lilac : Palette.blue)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(color.opacity(state.audioReady && state.audioLevel * 12 > Float(i) ? 1 : 0.16))
                            .frame(height: h)
                    }
                }
            }
            .frame(width: 22, alignment: .center)
            Text(state.audioClipped ? "SAT" : (state.audioReady ? "\(Int(state.audioLevel * 60) - 60) dB" : "—"))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(state.audioClipped ? Palette.recording : Color.white)
        }
        .font(.caption2.weight(.semibold))
        .padding(.vertical, 14).frame(maxWidth: 64, maxHeight: 198)
        .background(Palette.panel.opacity(0.6), in: RoundedRectangle(cornerRadius: 17))
        .overlay {
            RoundedRectangle(cornerRadius: 17)
                .stroke(state.audioClipped ? Palette.recording : .white.opacity(0.14), lineWidth: state.audioClipped ? 2 : 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Pico do microfone")
        .accessibilityValue(state.audioClipped ? "Saturação" :
            (state.audioReady ? "\(Int(state.audioLevel * 60) - 60) dBFS" : "Sem áudio"))
    }
}

struct SceneColumn: View {
    let state: CameraState
    var body: some View {
        VStack(spacing: 10) {
            if state.showHistogram, !state.histogram.isEmpty {
                Canvas { context, extent in
                    let step = extent.width / CGFloat(state.histogram.count)
                    for (i, sample) in state.histogram.enumerated() {
                        let bar = CGFloat(sample) * extent.height
                        let rect = CGRect(x: CGFloat(i) * step, y: extent.height - bar,
                                          width: max(1, step), height: bar)
                        context.fill(Path(rect), with: .color(i > 44 ? Palette.lilac : Palette.blue))
                    }
                }
                .frame(height: 38)
                .accessibilityLabel("Histograma de luminância da câmara principal")
            }
            Image(systemName: state.scene == .low ? "moon.stars" : "sun.max")
                .font(.body).foregroundStyle(Palette.lilac)
            Text(state.scene.rawValue)
            Text(String(format: "%+.1f EV", state.controls.exposure)).monospacedDigit()
            if state.conditions.stabilized { Image(systemName: "hand.raised.fill").foregroundStyle(Palette.blue) }
        }
        .font(.caption2.weight(.medium)).minimumScaleFactor(0.68).lineLimit(1)
        .padding(.vertical, 12).padding(.horizontal, 6)
        .frame(maxWidth: 68)
        .background(Palette.panel.opacity(0.6), in: RoundedRectangle(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.14)) }
    }
}

struct Meter: View {
    let state: CameraState
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: state.audioReady ? "mic.fill" : "mic.slash")
                .font(.caption).foregroundStyle(state.audioClipped ? Palette.recording :
                    (state.audioReady ? Palette.blue : Palette.lilac))
            GeometryReader { proxy in
                Capsule().fill(.white.opacity(0.13))
                Capsule().fill(state.audioClipped || state.audioLevel > 0.94 ? Palette.recording : Palette.blue)
                    .frame(width: proxy.size.width * CGFloat(state.audioReady ? state.audioLevel : 0))
            }.frame(height: 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pico do microfone")
        .accessibilityValue(state.audioClipped ? "Saturação" :
            (state.audioReady ? "\(Int(state.audioLevel * 60) - 60) dBFS" : "Sem áudio"))
    }
}

private struct Guides: View {
    let grid: Bool
    let reticle: Bool
    let angle: Double?

    var body: some View {
        GeometryReader { box in
            let size = box.size
            ZStack {
                if grid {
                    Path { p in
                        for fraction in [CGFloat(1.0 / 3), CGFloat(2.0 / 3)] {
                            p.move(to: CGPoint(x: size.width * fraction, y: 0))
                            p.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                            p.move(to: CGPoint(x: 0, y: size.height * fraction))
                            p.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                        }
                    }.stroke(.white.opacity(0.55), lineWidth: 0.7)
                }
                if reticle {
                    Circle().stroke(.white, lineWidth: 1).frame(width: 19, height: 19)
                    Rectangle().fill(.white).frame(width: 31, height: 1)
                    Rectangle().fill(.white).frame(width: 1, height: 31)
                }
                if let angle {
                    Capsule().fill(.white.opacity(0.6)).frame(width: size.width * 0.45, height: 1)
                    Capsule().fill(abs(angle) < 0.02 ? Palette.blue : Palette.lilac)
                        .frame(width: size.width * 0.35, height: 2)
                        .rotationEffect(.radians(angle))
                }
            }.frame(width: size.width, height: size.height).shadow(radius: 1)
        }

    }
}

@MainActor
struct CameraAdjustments: View {
    @ObservedObject var model: CameraModel
    let close: () -> Void
    private var controls: Controls { model.state.controls }
    private var caps: CameraCapabilities { model.state.capabilities }
    private var data: Conditions { model.state.conditions }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Captura", selection: Binding(get: { model.state.kind }, set: {
                        model.engine?.select(kind: $0)
                    })) {
                        ForEach(CaptureKind.allCases) { kind in Text(kind.rawValue).tag(kind) }
                    }.pickerStyle(.segmented).disabled(model.state.phase != .ready)
                    if model.state.kind == .video && model.state.route.isMulti {
                        ForEach(VideoSide.allCases) { side in
                            Picker(model.state.route.cameraName(side), selection: Binding(
                                get: { model.state.profile.layout[side] },
                                set: { orientation in
                                    let p = model.state.profile
                                    model.engine?.select(profile: p.withLayout(p.layout.changing(side, to: orientation)))
                                })) {
                                ForEach(VideoSide.allCases) { value in Text(value.ratio).tag(value) }
                            }.disabled(model.state.phase != .ready)
                        }
                    }
                } header: { Text("Captura") }
                Section("Visores") {
                    Toggle("Grelha de terços", isOn: $model.grid)
                    Toggle("Mira central", isOn: $model.reticle)
                    Toggle("Zebra · altas luzes", isOn: $model.zebra)
                    Toggle("Histograma de luminância", isOn: Binding(get: { model.state.showHistogram },
                        set: { model.engine?.assist(histogram: $0) }))
                    if model.state.motionAvailable {
                        Toggle("Nível de horizonte", isOn: Binding(get: { model.state.guideEnabled },
                            set: { model.engine?.assist(level: $0) }))
                    }
                    Toggle("Tela dividida", isOn: Binding(get: { !model.inset },
                        set: { model.inset = !$0 }))
                    Toggle(model.state.route.frontAndBack ? "Ocultar área fora dos vídeos" : "Mostrar quadros inteiros", isOn: $model.fullFrames)
                    Text("Preencher a tela pode cortar as bordas da prévia. Os dois arquivos mantêm o enquadramento escolhido.")
                        .font(.footnote).foregroundStyle(Palette.secondary)
                    Toggle("Rever o take ao terminar", isOn: $model.reviewAfterTake)
                    if model.state.route.primary == .front || model.state.route.secondary == .front {
                        Toggle("Espelhar câmara frontal", isOn: Binding(get: { controls.mirrorFront },
                            set: { model.engine?.assist(mirror: $0) }))
                            .disabled(model.state.phase != .ready)
                    }
                }
                Section {
                    Toggle("Timelapse", isOn: Binding(get: { model.state.timelapse != nil },
                        set: { model.engine?.timelapse($0 ? 30 : nil) }))
                    if let speed = model.state.timelapse {
                        Picker("Velocidade", selection: Binding(get: { speed },
                            set: { model.engine?.timelapse($0) })) {
                            ForEach(TimelapseClock.speeds, id: \.self) { Text("\($0)x").tag($0) }
                        }
                    }
                } header: { Text("Timelapse") } footer: {
                    Text("Comprime gravações longas em clipes curtos. Guarda 1 em cada N imagens nos dois vídeos, sem som e sem pausa. O contador mostra a duração do clipe final.")
                }
                .disabled(model.state.phase != .ready)
                Section {
                    Toggle("Seguir pessoa", isOn: Binding(get: { model.state.followEnabled },
                        set: { model.engine?.assist(follow: $0) }))
                    if caps.standard {
                        Toggle("Estabilização automática", isOn: Binding(get: { controls.stabilize },
                            set: { model.engine?.select(stabilize: $0) }))
                            .disabled(model.state.phase != .ready)
                        LabeledContent("Modo ativo", value: data.stabilization.joined(separator: " + "))
                        if caps.adaptiveStabilization && controls.stabilize, let motion = model.state.movement {
                            let intensity = motion == .strong ? "Forte" : (motion == .moving ? "Moderado" : "Suave")
                            LabeledContent(model.state.phase.isBusy ? "Movimento ao iniciar" : "Movimento", value: intensity)
                        }
                    }
                    if model.state.motionAvailable {
                        Toggle("Corrigir inclinação", isOn: Binding(get: { model.state.correctHorizon },
                            set: { model.engine?.assist(horizon: $0) }))
                    }
                } header: { Text("Movimento") } footer: {
                    Text("Toca num rosto ou corpo para seguir. Toca fora para soltar. O horizonte corrige pequenas inclinações com algum recorte, apenas no modo sem barras.")
                }
                if model.state.kind == .video && caps.microphone {
                    Section {
                        Picker("Microfone", selection: Binding(get: { controls.audioPreference },
                            set: { model.engine?.select(audio: $0) })) {
                            ForEach(MicrophoneChoice.allCases.filter {
                                if controls.audioPreference == $0 { return true }
                                switch $0 {
                                case .external: return data.externalMic
                                case .bluetooth: return data.bluetoothStereo || data.headsetOutput || data.bluetoothMic
                                default: return true
                                }
                            }) { choice in
                                Text(choice.rawValue).tag(choice)
                            }
                        }
                        LabeledContent("Entrada ativa", value: data.audioInput?.rawValue ?? "A verificar")
                        if data.bluetoothStereo { Text("Saída estéreo Bluetooth · A2DP") }
                        if data.bluetoothHQ {
                            Text("Microfone Bluetooth em alta qualidade").foregroundStyle(Palette.blue)
                        } else if data.headsetOutput {
                            Text("Bluetooth em modo de chamadas · HFP").foregroundStyle(Palette.lilac)
                        }
                        if caps.windAvailable {
                            Toggle("Redução de vento", isOn: Binding(get: { controls.windReduction },
                                set: { model.engine?.select(wind: $0) }))
                        }
                        Toggle("Realçar voz e nivelar ganho", isOn: Binding(get: { controls.voiceEnhancement },
                            set: { model.engine?.select(voice: $0) }))
                    } header: { Text("Som") } footer: {
                        Text("A música pode continuar a tocar. Só se grava o microfone. O microfone Bluetooth pode baixar a qualidade da reprodução. Desliga o realce para manter a dinâmica original.")
                    }
                    .disabled(model.state.phase != .ready)
                }
                Section {
                    ForEach(VideoSide.allCases) { side in
                        if let minimum = model.state.minimumCrop[side] {
                            HStack {
                                Text(model.state.route.outputName(side, profile: model.state.profile))
                                Spacer()
                                CropMenu(model: model, side: side, minimum: minimum)
                            }
                            Slider(value: Binding(get: { model.state.framing[side].zoom },
                                set: { model.engine?.reframe(side, zoom: $0) }), in: minimum...4)
                                .accessibilityLabel("Recorte \(model.state.route.outputName(side, profile: model.state.profile))")
                        }
                    }
                    Button("Repor os dois recortes") {
                        for side in VideoSide.allCases { model.engine?.reframe(side, zoom: 1) }
                    }
                } header: { Text("Enquadramentos independentes") } footer: {
                    Text("1× preenche o arquivo sem faixas. Para mostrar mais da cena, afaste o iPhone ou escolha a lente 0,5× quando disponível.")
                }
                Section {
                    DisclosureGroup("Ajustes avançados da objetiva") {
                        Text(model.state.route.isMulti ? "Apenas na câmara horizontal" : "Aplicados aos dois visores")
                            .font(.footnote).foregroundStyle(Palette.secondary)
                    if caps.zoom.lowerBound < caps.zoom.upperBound {
                        adjustment("Zoom do sensor", String(format: "%.1f×", controls.zoom))
                        Slider(value: Binding(get: { controls.zoom }, set: { model.engine?.adjust(zoom: $0) }),
                               in: caps.zoom).accessibilityLabel("Zoom")
                    }
                    if caps.manualFocus {
                        adjustment("Foco", controls.focus.map { String(format: "%.2f", $0) } ?? "Auto")
                        Slider(value: Binding(get: { controls.focus ?? 0.5 }, set: { model.engine?.adjust(focus: $0) }),
                               in: Float(0)...Float(1)).accessibilityLabel("Foco manual")
                        Button("Foco automático") { model.engine?.adjust(autofocus: true) }
                    }
                    }
                }
                DisclosureGroup("Exposição manual") {
                    if caps.ev.lowerBound < caps.ev.upperBound && controls.iso == nil {
                        adjustment("Compensação", String(format: "%+.1f EV", controls.exposure))
                        Slider(value: Binding(get: { controls.exposure }, set: { model.engine?.adjust(exposure: $0) }),
                               in: caps.ev, step: 0.1).accessibilityLabel("Compensação de exposição")
                    }
                    if let iso = caps.iso, let shutter = caps.shutter {
                        let currentISO = min(iso.upperBound, max(iso.lowerBound, controls.iso ?? data.iso))
                        let seconds = min(shutter.upperBound, max(shutter.lowerBound, controls.shutter ?? data.shutter))
                        Toggle("Exposição manual", isOn: Binding(get: { controls.iso != nil }, set: { enabled in
                            if enabled { model.engine?.adjust(iso: currentISO, shutter: seconds) }
                            else { model.engine?.adjust(autoExposure: true) }
                        }))
                        adjustment("ISO", String(format: "%.0f", currentISO))
                        Slider(value: Binding(get: { log2(currentISO) }, set: { model.engine?.adjust(iso: exp2($0)) }),
                               in: log2(iso.lowerBound)...log2(iso.upperBound))
                            .disabled(controls.iso == nil).accessibilityLabel("ISO")
                        adjustment("Obturador", String(format: "1/%.0f s", 1 / seconds))
                        Slider(value: Binding(get: { log2(seconds) }, set: { model.engine?.adjust(shutter: exp2($0)) }),
                               in: log2(shutter.lowerBound)...log2(shutter.upperBound))
                            .disabled(controls.shutter == nil).accessibilityLabel("Tempo de exposição")
                    }
                }
                if caps.manualWhiteBalance {
                    DisclosureGroup("Balanço de brancos") {
                        let k = min(9000, max(2500, controls.kelvin ?? (data.kelvin > 0 ? data.kelvin : 5500)))
                        adjustment("Temperatura", String(format: "%.0f K", k))
                        Slider(value: Binding(get: { k }, set: { model.engine?.adjust(kelvin: $0) }),
                               in: Float(2500)...Float(9000), step: 50).accessibilityLabel("Temperatura de cor")
                        let tint = min(150, max(-150, controls.tint ?? data.tint))
                        adjustment("Tint", String(format: "%+.0f", tint))
                        Slider(value: Binding(get: { tint }, set: { model.engine?.adjust(tint: $0) }),
                               in: Float(-150)...Float(150), step: 1).accessibilityLabel("Tint verde-magenta")
                        let automatic = controls.kelvin == nil && controls.tint == nil
                        Button(automatic ? "Automático ✓" : "Repor automático") {
                            model.engine?.adjust(autoWhite: true)
                        }.disabled(automatic)
                    }
                }
                Section("Estado") {
                    HStack {
                        if model.state.kind == .video { SoundColumn(state: model.state) }
                        Spacer()
                        SceneColumn(state: model.state)
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(model.state.phase.caption)
                            Text(String(format: "%.1f / %.1f FPS", model.state.horizontalFPS, model.state.verticalFPS))
                            Text("\(model.state.losses) perdas")
                        }.font(.caption.monospacedDigit())
                    }
                    ForEach(VideoSide.allCases) { side in
                        if model.state.enlargedOutputs.contains(side) {
                            LabeledContent(model.state.route.outputName(side, profile: model.state.profile),
                                           value: model.state.cropDetail[side] ?? "Ampliado")
                        }
                    }
                    LabeledContent("Sensor", value: model.state.sourceSize ?? "—")
                    LabeledContent("Objetiva", value: model.state.route.primary.name)
                    let zoom = data.sensorZoom
                    let zoomType = abs(zoom - 1) < 0.01 ? "Objetiva física" :
                        (caps.native2x && abs(zoom - 2) < 0.01 ? "Recorte nativo" :
                        (zoom > caps.nativeZoomLimit ? "Digital ampliado" : "Recorte digital"))
                    adjustment(zoomType, String(format: "%.2f×", zoom))
                    LabeledContent("Carga", value: data.caption)
                    if data.boost { Text("Reforço de pouca luz ativo") }
                    if let space = data.availableBytes {
                        LabeledContent("Espaço", value: ByteCountFormatter.string(fromByteCount: space, countStyle: .file))
                    }
                    if let minutes = data.estimatedMinutes(model.state.profile) {
                        LabeledContent("Gravação estimada", value: "≈ \(minutes) min")
                    }
                }
                Button("Informações e licenças") { model.infoOpen = true }
                Button("Redefinir tudo") {
                    model.engine?.adjust(zoom: 1, exposure: 0, autofocus: true, point: Point2(0.5, 0.5),
                                         torch: false, autoExposure: true, autoWhite: true)
                    for side in VideoSide.allCases { model.engine?.reframe(side, zoom: 1) }
                }
            }
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK", action: close) } }
        }
        .sheet(isPresented: $model.infoOpen) { CameraDetails(model: model) }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .tint(Palette.blue)
    }

    private func adjustment(_ name: String, _ reading: String) -> some View {
        LabeledContent(name) { Text(reading).monospacedDigit().foregroundStyle(Palette.blue) }
    }
}
