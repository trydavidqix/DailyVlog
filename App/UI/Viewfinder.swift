import SwiftUI
import CoreMotion
import Combine

@MainActor
struct Viewfinder: View {
    @ObservedObject var model: CameraModel
    let side: VideoSide
    @State private var marker: Point2?
    @State private var lastTap = 0

    var body: some View {
        let state = model.state
        let color = side == .horizontal ? Palette.gold : Palette.mint
        ZStack {
            Color.black
            if let renderer = model.renderer {
                MetalPreview(feed: model.feed, renderer: renderer, side: side,
                             refreshRate: state.previewRate,
                             zoom: { model.state.controls.zoom },
                             tap: { point, device in
                                 let second = state.route.isMulti && side == .vertical
                                 guard state.phase.takesInput, state.capabilities.tapFocus || second else { return }
                                 lastTap += 1
                                 marker = point
                                 model.engine?.adjust(autofocus: true, point: device, secondary: second)
                             },
                             pinch: { zoom, _ in
                                 guard !state.route.isMulti || side == .horizontal else { return }
                                 model.engine?.adjust(zoom: zoom)
                             })
                    .accessibilityLabel("Pré-visualização \(side.label), \(side.ratio)")
            }
            if model.grid || model.reticle || model.showLevel {
                Guides(grid: model.grid, reticle: model.reticle, level: model.showLevel)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if !state.videoReady {
                ProgressView().tint(.white).allowsHitTesting(false)
            }
            if let marker {
                GeometryReader { proxy in
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(Palette.gold, lineWidth: 1.8)
                        .frame(width: 48, height: 48)
                        .shadow(radius: 3)
                        .position(x: marker.x * proxy.size.width, y: marker.y * proxy.size.height)
                }
                .allowsHitTesting(false)
            }
        }
        .task(id: lastTap) {
            guard marker != nil else { return }
            try? await Task.sleep(for: .milliseconds(1300))
            guard !Task.isCancelled else { return }
            withAnimation { marker = nil }
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(side.ratio)
                if state.route.isMulti {
                    let lens = side == .horizontal ? state.route.primary : (state.route.secondary ?? state.route.primary)
                    Text(state.capabilities.lensNames[lens] ?? lens.name)
                }
                if state.scaledSide == side { Image(systemName: "arrow.up.right.and.arrow.down.left") }
            }
            .font(.system(.caption2, design: .monospaced, weight: .semibold))
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(.black.opacity(0.65), in: Capsule())
            .padding(9)
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(color.opacity(state.phase == .recording ? 0.68 : 0.22), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

@MainActor
struct MonitorPanel: View {
    @ObservedObject var model: CameraModel
    private var state: CameraState { model.state }

    var body: some View {
        ViewThatFits(in: .vertical) {
            rows(compact: false)
            rows(compact: true)
            ScrollView { rows(compact: true) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func rows(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 13) {
            Group {
                Text(state.route.primary.name.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(0.7)
                    .foregroundStyle(Palette.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(state.controls.zoom == 1 ? state.capabilities.lensNames[state.route.primary] ?? "1×" : String(format: "×%.1f", state.controls.zoom))
                        .font(.system(size: compact ? 21 : 29, weight: .semibold, design: .rounded))
                        .foregroundStyle(Palette.mint)
                    Spacer(minLength: 0)
                    Text(String(format: "%+.1f EV", state.controls.exposure))
                        .font(.caption2.weight(.medium))
                }
            }
            if !compact {
                Text(state.route.isMulti ? "H · \(state.route.primary.name)\nV · \(state.route.secondary?.name ?? "")" :
                    (state.controls.zoom == 1 ? "Objetiva física" : (state.capabilities.native2x && state.controls.zoom == 2 ? "Recorte do sensor" : "Zoom digital")))
                    .font(.caption2.weight(.medium)).lineLimit(2).foregroundStyle(Palette.secondary)
            }
            Divider()
            if state.kind == .video { Meter(state: state) }
            valueLabel("thermometer.medium", state.conditions.caption, state.conditions.load >= .serious)
            if let bytes = state.conditions.availableBytes {
                valueLabel("externaldrive", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file), bytes < 1_000_000_000)
            }
            if state.kind == .video, let minutes = state.conditions.estimatedMinutes(state.profile) {
                valueLabel("internaldrive", "≈ \(minutes) min", minutes < 3)
            }
            if state.phase.isBusy && state.kind == .video {
                valueLabel("waveform.path", String(format: "H %.1f · V %.1f", state.horizontalFPS, state.verticalFPS), false)
                if state.losses > 0 { valueLabel("exclamationmark.triangle", "\(state.losses) perdas", true) }
            } else if !compact {
                Text("Toca na imagem para focar. Junta dois dedos para ajustar o zoom.")
                    .font(.caption2)
                    .foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(4)
            }
            if let enlarged = state.scaledSide {
                Text("\(enlarged.label) ampliado")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Palette.gold)
            }
        }
        .monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.74)
    }

    private func valueLabel(_ icon: String, _ label: String, _ warning: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 15)
            Text(label)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(warning ? Palette.gold : Palette.secondary)
    }
}


struct Meter: View {
    let state: CameraState
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: state.audioReady ? "mic.fill" : "mic.slash")
                .font(.caption).foregroundStyle(state.audioReady ? Palette.mint : Palette.gold)
            GeometryReader { proxy in
                Capsule().fill(.white.opacity(0.13))
                Capsule().fill(state.audioLevel > 0.94 ? Palette.recording : Palette.mint)
                    .frame(width: proxy.size.width * CGFloat(state.audioReady ? state.audioLevel : 0))
            }.frame(height: 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pico do microfone")
        .accessibilityValue(state.audioReady ? "\(Int(state.audioLevel * 60) - 60) dBFS" : "Sem áudio")
    }
}

@MainActor
private final class HorizonLevel: ObservableObject {
    private let motion = CMMotionManager()
    @Published var angle: Double?
    func setActive(_ active: Bool) {
        motion.stopDeviceMotionUpdates()
        angle = nil
        guard active && motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 15
        motion.startDeviceMotionUpdates(to: .main) { [weak self] value, _ in
            guard let g = value?.gravity, hypot(g.x, g.y) > 0.18 else { self?.angle = nil; return }
            let tilt = atan2(g.x, -g.y)
            self?.angle = tilt - (tilt / (.pi / 2)).rounded() * (.pi / 2)
        }
    }
    deinit { motion.stopDeviceMotionUpdates() }
}

private struct Guides: View {
    let grid: Bool
    let reticle: Bool
    let level: Bool
    @StateObject private var horizon = HorizonLevel()
    @Environment(\.scenePhase) private var phase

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
                if level, let angle = horizon.angle {
                    Capsule().fill(.white.opacity(0.6)).frame(width: size.width * 0.45, height: 1)
                    Capsule().fill(abs(angle) < 0.02 ? Palette.mint : Palette.gold)
                        .frame(width: size.width * 0.35, height: 2)
                        .rotationEffect(.radians(angle))
                }
            }.frame(width: size.width, height: size.height).shadow(radius: 1)
        }
        .onAppear { horizon.setActive(level && phase == .active) }
        .onChange(of: level) { _, flag in horizon.setActive(flag && phase == .active) }
        .onChange(of: phase) { _, next in horizon.setActive(level && next == .active) }
        .onDisappear { horizon.setActive(false) }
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
                    if caps.zoom.lowerBound < caps.zoom.upperBound {
                        adjustment("Zoom", String(format: "%.1f×", controls.zoom))
                        Slider(value: Binding(get: { controls.zoom }, set: { model.engine?.adjust(zoom: $0) }),
                               in: caps.zoom).accessibilityLabel("Zoom")
                    }
                    if caps.manualFocus {
                        adjustment("Foco", controls.focus.map { String(format: "%.2f", $0) } ?? "Auto")
                        Slider(value: Binding(get: { controls.focus ?? 0.5 }, set: { model.engine?.adjust(focus: $0) }),
                               in: Float(0)...Float(1)).accessibilityLabel("Foco manual")
                        Button("Foco automático") { model.engine?.adjust(autofocus: true) }
                    }
                    if caps.standard {
                        Toggle("Estabilização padrão", isOn: Binding(get: { controls.stabilize }, set: {
                            model.engine?.select(stabilize: $0)
                        })).disabled(model.state.phase != .ready)
                    }
                } header: {
                    Text(model.state.route.isMulti ? "Objetiva principal · H" : "Objetiva")
                }
                Section("Exposição") {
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
                    Section("Balanço de brancos") {
                        let k = min(9000, max(2500, controls.kelvin ?? (data.kelvin > 0 ? data.kelvin : 5500)))
                        adjustment("Temperatura", String(format: "%.0f K", k))
                        Slider(value: Binding(get: { k }, set: { model.engine?.adjust(kelvin: $0) }),
                               in: Float(2500)...Float(9000), step: 50).accessibilityLabel("Temperatura de cor")
                        Button(controls.kelvin == nil ? "Automático ✓" : "Repor automático") {
                            model.engine?.adjust(autoWhite: true)
                        }.disabled(controls.kelvin == nil)
                    }
                }
                Section("Guias do visor") {
                    Toggle("Grelha de terços", isOn: $model.grid)
                    Toggle("Mira central", isOn: $model.reticle)
                    if CMMotionManager().isDeviceMotionAvailable {
                        Toggle("Nível de horizonte", isOn: $model.showLevel)
                    }
                }
                Button("Repor os ajustes da objetiva") {
                    model.engine?.adjust(zoom: 1, exposure: 0, autofocus: true, point: Point2(0.5, 0.5),
                                         autoExposure: true, autoWhite: true)
                }
            }
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK", action: close) } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .tint(Palette.mint)
    }

    private func adjustment(_ name: String, _ reading: String) -> some View {
        LabeledContent(name) { Text(reading).monospacedDigit().foregroundStyle(Palette.mint) }
    }
}
