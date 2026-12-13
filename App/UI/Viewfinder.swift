import SwiftUI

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
                             refreshRate: state.conditions.load >= .serious ? 12 : 30,
                             zoom: { model.state.controls.zoom },
                             tap: { point, device in
                                 guard state.phase.takesInput, state.capabilities.tapFocus else { return }
                                 lastTap += 1
                                 marker = point
                                 model.engine?.adjust(autofocus: true, point: device)
                             },
                             pinch: { zoom, _ in model.engine?.adjust(zoom: zoom) })
                    .accessibilityLabel("Pré-visualização \(side.label), \(side.ratio)")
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
                Text("OBJETIVA  ·  1×")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(0.7)
                    .foregroundStyle(Palette.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(String(format: "%.1f×", state.controls.zoom))
                        .font(.system(size: compact ? 21 : 29, weight: .semibold, design: .rounded))
                        .foregroundStyle(Palette.mint)
                    Spacer(minLength: 0)
                    Text(String(format: "%+.1f EV", state.controls.exposure))
                        .font(.caption2.weight(.medium))
                }
            }
            if !compact {
                HStack(spacing: 6) {
                    ForEach([1.0, 2.0, 3.0], id: \.self) { value in
                        Button {
                            model.engine?.adjust(zoom: value)
                        } label: {
                            Text("\(Int(value))×")
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .background(.white.opacity(0.08), in: Capsule())
                        }
                        .disabled(!state.capabilities.zoom.contains(value) || !state.phase.takesInput)
                    }
                }
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: state.audioReady ? "mic.fill" : "mic.slash")
                    .foregroundStyle(state.audioReady ? Palette.mint : Palette.gold)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(Palette.mint)
                            .frame(width: proxy.size.width * CGFloat(state.audioReady ? state.audioLevel : 0))
                    }
                }
                .frame(height: 5)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state.audioReady ? "Microfone ativo" : "Microfone indisponível")
            valueLabel("thermometer.medium", state.conditions.caption, state.conditions.load >= .serious)
            if let minutes = state.conditions.estimatedMinutes(state.profile) {
                valueLabel("internaldrive", "≈ \(minutes) min", minutes < 3)
            }
            if state.phase.isBusy {
                valueLabel("waveform.path", String(format: "%.1f FPS", state.actualFPS), false)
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

@MainActor
struct CameraAdjustments: View {
    @ObservedObject var model: CameraModel
    let close: () -> Void
    private var controls: Controls { model.state.controls }
    private var caps: CameraCapabilities { model.state.capabilities }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Ajustes").font(.headline)
                Spacer()
                Button("Repor") { model.engine?.adjust(zoom: 1, exposure: 0, autofocus: true, point: Point2(0.5, 0.5)) }
                    .foregroundStyle(Palette.mint)
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.title2).frame(width: 44, height: 38)
                }.accessibilityLabel("Fechar ajustes")
            }
            if caps.zoom.lowerBound < caps.zoom.upperBound {
                HStack {
                    Image(systemName: "magnifyingglass").frame(width: 28)
                    Slider(value: Binding(get: { controls.zoom }, set: { model.engine?.adjust(zoom: $0) }),
                           in: caps.zoom).accessibilityLabel("Zoom")
                    Text(String(format: "%.1f×", controls.zoom)).frame(width: 70, alignment: .trailing)
                }
            }
            if caps.ev.lowerBound < caps.ev.upperBound {
                HStack {
                    Image(systemName: "sun.max.fill").frame(width: 28)
                    Slider(value: Binding(get: { controls.exposure }, set: { model.engine?.adjust(exposure: $0) }),
                           in: caps.ev, step: 0.1).accessibilityLabel("Compensação de exposição")
                    Text(String(format: "%+.1f EV", controls.exposure)).frame(width: 70, alignment: .trailing)
                }
            }
            HStack {
                Image(systemName: "scope").frame(width: 28)
                if caps.manualFocus {
                    Slider(value: Binding(get: { controls.focus ?? 0.5 }, set: { model.engine?.adjust(focus: $0) }),
                           in: Float(0)...Float(1)).accessibilityLabel("Foco manual")
                } else { Text("Foco por toque"); Spacer() }
                Button(controls.focus == nil ? "Auto ✓" : "Auto") {
                    model.engine?.adjust(autofocus: true, point: Point2(0.5, 0.5))
                }
                .frame(width: 70, height: 36, alignment: .trailing).foregroundStyle(Palette.mint)
            }
        }
        .font(.subheadline.monospacedDigit())
        .padding(16)
        .frame(maxWidth: 420)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.12)) }
    }
}
