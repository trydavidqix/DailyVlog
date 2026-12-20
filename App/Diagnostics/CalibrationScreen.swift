import AVFoundation
import SwiftUI
import UIKit

/// Only aggregate results survive a trial. Keep separate from encoder restrictions
/// and camera preferences. A slower fallback must never earn a faster badge.
struct HDRecord: Identifiable, Codable {
    let id: UUID
    let date: Date
    let profile: CaptureProfile
    let seconds: Int
    let multi: Bool
    let pause: Bool
    let plugged: Bool?
    let system: String
    let build: String
    let result: TrialResult
    let evidence: HDEvidence

    @MainActor
    init(run: UUID, step: HDPlan.Step, measured: TrialResult, cancelled: Bool, power: Bool?) {
        id = UUID()
        date = Date()
        profile = step.profile
        seconds = step.seconds
        multi = step.multi
        pause = step.pause
        plugged = power
        system = UIDevice.current.systemVersion
        build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        var value = measured
        let issue: String?
        if cancelled { issue = "Interrompido" }
        else if !measured.filesRemoved { issue = "Limpeza temporária pendente" }
        else if measured.status == "unsupported" { issue = "Configuração não oferecida" }
        else if measured.status == "unavailable" { issue = "Perfil solicitado indisponível" }
        else if let a = measured.primary, let b = measured.secondary {
            let limitsOK = !step.multi || ((measured.hardwareCost ?? 2) <= 1 && (measured.pressureCost ?? 2) <= 1)
            let filesOK = (measured.maxPairSkewMS ?? .infinity) <= 1000 / Double(step.profile.fps) &&
                limitsOK && measured.status == "passed" && measured.verifiedProfile == true &&
                a.codec == kCMVideoCodecType_H264 && b.codec == kCMVideoCodecType_H264 &&
                measured.encoding?.compressionErrors == 0
            let metrics = HDMeasurement(fpsA: a.fps, fpsB: b.fps, framesA: a.frames, framesB: b.frames,
                duration: min(a.seconds, b.seconds), maxOffsetMS: measured.maxOffsetMS,
                losses: measured.totalLosses, audioGaps: measured.timeGapsInAudio, peak: measured.matchedPCMPeak,
                load: LoadLevel(rawValue: measured.maxLoad) ?? .critical,
                pauseCount: measured.pauseCount, filesOK: filesOK)
            issue = metrics.problem(for: step)
        } else { issue = "Par incompleto" }
        value.calibrationIssue = issue
        if issue != nil && value.status == "passed" { value.status = "review" }
        result = value
        let route = multi ? "main-front" : "main-single"
        let stabilizers = measured.stabilization?.joined(separator: ",") ?? "-"
        let rotation = measured.encoding?.rotation
        let conditions = [system, build, route, profile.id, String(seconds), String(pause),
                          String(rotation ?? -1), measured.sourceSize ?? "-", measured.input ?? "-",
                          stabilizers, power.map { $0 ? "plugged" : "battery" } ?? "unknown"]
        evidence = HDEvidence(run: run, scenario: conditions.joined(separator: "|"),
                              passed: issue == nil && rotation != nil && power != nil && build != "?")
    }

    var title: String {
        let cameras = multi ? "Traseira + frontal" : "Principal"
        return "\(cameras) · \(profile.fps) FPS"
    }

    var enlarged: String {
        let channels = result.enlargedChannels ?? [result.enlarged].compactMap { $0 }
        return channels.map { code in
            if multi { return code == "H" ? "traseira" : "frontal" }
            return code == "H" ? "horizontal" : "vertical"
        }.joined(separator: " + ")
    }

    func confirmed(in history: [Self]) -> Bool {
        let prior = history.prefix { $0.id != id }.last {
            $0.profile == profile && $0.multi == multi && $0.seconds == seconds && $0.pause == pause
        }
        guard let prior else { return false }
        return HDEvidence.confirmed(evidence, previous: [prior.evidence])
    }

    /// Keep a newer failure visible instead of reviving an obsolete pass.
    /// Rank only the requested duration, layout and pause behavior.
    @MainActor
    static func recommendations(_ history: [Self], for plan: HDPlan) -> [Self] {
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let system = UIDevice.current.systemVersion
        return [false, true].compactMap { multi -> Self? in
            let candidates = plan.steps.filter { $0.multi == multi }.compactMap { step -> Self? in
                guard let last = history.last(where: {
                    $0.multi == multi && $0.seconds == step.seconds && $0.pause == step.pause &&
                        $0.profile == step.profile
                }), last.system == system, last.build == current, last.confirmed(in: history) else { return nil }
                return last
            }
            return candidates.min { a, b in
                if a.enlarged.isEmpty != b.enlarged.isEmpty { return a.enlarged.isEmpty }
                if a.result.maxLoad != b.result.maxLoad { return a.result.maxLoad < b.result.maxLoad }
                return a.profile.fps > b.profile.fps
            }
        }
    }

    private static let url = URL.applicationSupportDirectory.appendingPathComponent("DailyVlog-HD-v1.json")

    static func history() throws -> [Self] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Self].self, from: Data(contentsOf: url))
    }

    static func append(_ item: Self) throws {
        var items = try history()
        items.append(item)
        var file = url
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Array(items.suffix(160))).write(to: file, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }
}

extension TrialResult {
    var maxLoad: Int { max(thermal, pressure, peakThermal ?? 0, peakPressure ?? 0) }
    var totalLosses: Int { max(sensorDrops, sensorIntervalsMissing) + writerDrops + gpuDrops + otherDrops }
    var maxOffsetMS: Double {
        guard let a = primary, let b = secondary, let x = a.startMs, let y = b.startMs else { return .infinity }
        let start = x - y
        let end = start + 1000 * (a.seconds - b.seconds)
        return [a.startDeltaMs, a.endDeltaMs, b.startDeltaMs, b.endDeltaMs, start, end,
                start + a.startDeltaMs - b.startDeltaMs, end + a.endDeltaMs - b.endDeltaMs]
            .map { abs($0) }.max() ?? .infinity
    }
}

private struct HDResultRow: View {
    let item: HDRecord
    let history: [HDRecord]
    private var result: TrialResult { item.result }
    private var confirmed: Bool {
        item.confirmed(in: history)
    }
    private var verdict: String {
        if let issue = result.calibrationIssue { return issue }
        if !item.evidence.passed { return "Medição OK · condições variáveis" }
        return confirmed ? "Estável em duas rodadas" : "Medição OK · repetir para confirmar"
    }
    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(item.date.formatted()) · iOS \(item.system) · #\(item.build)")
                Text("Saídas A / B · \(item.profile.layout[.horizontal].ratio) / \(item.profile.layout[.vertical].ratio)")
                if let a = result.primary, let b = result.secondary {
                    Text(String(format: "%.3f / %.3f FPS · %.1f s", a.fps, b.fps, min(a.seconds, b.seconds)))
                    Text("\(a.frames) / \(b.frames) quadros · \(result.totalLosses) perdas")
                    Text("Intervalos longos · \(a.longIntervals ?? 0) / \(b.longIntervals ?? 0)")
                    if let skew = result.maxPairSkewMS {
                        Text(String(format: "Maior diferença entre quadros A/B · %.3f ms", skew))
                    }
                    Text("Sensor · \(result.sourceSize ?? "–") · \(result.encoding?.rotation ?? 0)°")
                    Text("Pico térmico / câmera · \(result.peakThermal ?? result.thermal) / \(result.peakPressure ?? result.pressure) de 3")
                    if let modes = result.stabilization { Text("Estabilização · " + modes.joined(separator: " / ")) }
                    if let peak = result.matchedPCMPeak, peak > 0 {
                        Text(String(format: "PCM idêntico · pico estimado %.1f dBTP", 20 * log10(Double(peak))))
                    }
                    Text(String(format: "Maior desvio nas extremidades · %.2f ms", result.maxOffsetMS))
                    Text("Lacunas no áudio · \(result.timeGapsInAudio.map { String($0) } ?? "–")")
                    if let power = item.plugged { Text(power ? "Alimentação externa" : "Na bateria") }
                }
            }.font(.caption.monospacedDigit()).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.headline)
                Text("\(item.seconds / 60) min · \(item.profile.quality.title) · \(item.pause ? "Com pausa" : "Contínua")")
                    .font(.caption).foregroundStyle(Palette.secondary)
                Text(verdict).font(.subheadline).foregroundStyle(result.calibrationIssue == nil ? Palette.blue : Palette.lilac)
                if !item.enlarged.isEmpty { Text("Ampliação · " + item.enlarged).font(.caption).foregroundStyle(.orange) }
            }
        }
    }
}

struct CalibrationScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var draft = HDPlan()
    @State private var active: TrialCoordinator?
    @State private var history = [HDRecord]()
    @State private var readError = false

    private func reload() {
        do { history = try HDRecord.history(); readError = false }
        catch { readError = true }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let active {
                    CalibrationRun(model: active, previous: history) {
                        self.active = nil
                        reload()
                    }
                } else {
                    Form {
                        setup
                        if readError {
                            Text("Não foi possível ler o histórico. Os dados anteriores foram preservados.")
                        } else if !history.isEmpty {
                            Section("Histórico neste iPhone") {
                                ForEach(history.reversed()) { item in
                                    HDResultRow(item: item, history: history)
                                }
                            }
                        }
                    }
                    .navigationTitle("Calibrar 1080p")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Voltar") { dismiss() } }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { reload() }
        .onChange(of: phase) { _, value in if value == .background { active?.cancel() } }
        .interactiveDismissDisabled(active != nil)
        .tint(Palette.blue)
    }

    @ViewBuilder private var setup: some View {
        Section {
            Picker("Câmeras", selection: $draft.cameras) {
                ForEach(HDPlan.Cameras.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if draft.cameras != .rear {
                Picker("Traseira / frontal", selection: $draft.layout) {
                    ForEach(OutputLayout.allCases, id: \.self) { layout in
                        Text("\(layout[.horizontal].ratio) / \(layout[.vertical].ratio)").tag(layout)
                    }
                }
            }
            Picker("FPS", selection: $draft.rate) {
                ForEach(HDPlan.Rate.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Picker("Qualidade", selection: $draft.quality) {
                Text("Alta").tag(EncodingQuality.high)
                Text("Normal").tag(EncodingQuality.standard)
            }
            Picker("Por perfil", selection: $draft.seconds) {
                ForEach(HDPlan.durations, id: \.self) { Text("\($0 / 60) min").tag($0) }
            }
            Toggle("Pausar e retomar uma vez", isOn: $draft.pause)
        } header: {
            Text("Dois arquivos · SDR · H.264 + PCM")
        } footer: {
            Text("A principal grava horizontal e vertical. Com duas câmeras, escolha a orientação de cada uma. Alta aumenta a taxa de vídeo em 35%. O teste mantém seus ajustes originais.")
        }
        let choices = HDRecord.recommendations(history, for: draft)
        if !choices.isEmpty {
            Section {
                ForEach(choices) { choice in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(choice.title, systemImage: "checkmark.circle.fill").foregroundStyle(Palette.blue)
                        let power = choice.plugged == true ? "alimentação externa" : "bateria"
                        let angle = choice.result.encoding?.rotation ?? 0
                        let position = angle == 90 || angle == 270 ? "em pé" : "deitado"
                        Text("\(choice.seconds / 60) min · \(position) · \(power)").font(.caption)
                        if !choice.enlarged.isEmpty {
                            Text("Ampliação · " + choice.enlarged).font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            } header: {
                Text("Sugestão para a seleção atual")
            } footer: {
                Text("Duas rodadas estáveis na mesma configuração. Prioridade para recorte sem ampliação, menor pressão e depois mais FPS. Nada é aplicado automaticamente.")
            }
        }
        Section {
            LabeledContent("Gravação prevista", value: "\(draft.steps.count * draft.seconds / 60) min")
            if let bytes = draft.requiredSpace {
                LabeledContent("Espaço com margem", value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal))
            }
            Text("Mantenha a orientação, mova a câmera e fale. O teste usa câmera e microfone, apaga somente os pares temporários após a leitura e guarda as métricas neste iPhone.")
                .font(.footnote).foregroundStyle(Palette.secondary)
            Button {
                guard phase == .active, active == nil else { return }
                let run = TrialCoordinator(calibration: draft)
                active = run
                run.start()
            } label: {
                Label("Iniciar calibração", systemImage: "play.fill").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).foregroundStyle(.black)
        } footer: {
            Text("Comece com 1 min. Repita o perfil escolhido na duração desejada e nas mesmas condições. O resultado avalia os arquivos. Confira a fluidez da prévia e a sincronia dos lábios em uma gravação normal.")
        }
    }
}

private struct CalibrationRun: View {
    @ObservedObject var model: TrialCoordinator
    let previous: [HDRecord]
    let back: () -> Void

    var body: some View {
        VStack {
            if model.finished {
                List {
                    if let note = model.report.note { Text(note).foregroundStyle(Palette.lilac) }
                    ForEach(model.saved) { item in
                        HDResultRow(item: item, history: previous + model.saved)
                    }
                    if model.saved.isEmpty { Text("Nenhum par medido.") }
                    Text("Para confirmar estabilidade, repita a mesma configuração. Se houver perdas ou calor, teste 30 FPS antes de diminuir a qualidade.").font(.footnote)
                }
                Button("Voltar à calibração", action: back).disabled(model.releasing)
                    .buttonStyle(.borderedProminent).foregroundStyle(.black)
            } else if let step = model.current {
                ScrollView {
                    VStack(spacing: 14) {
                        Text("\(step.route.label) · 1080p · \(step.profile.fps) FPS").font(.headline)
                        Text("\(model.report.results.count + 1) de \(model.steps.count) · \(model.camera.phase.caption)")
                            .foregroundStyle(Palette.secondary)
                        if let renderer = model.renderer {
                            HStack {
                                ForEach(VideoSide.allCases) { side in
                                    VStack {
                                        MetalPreview(feed: model.feed, renderer: renderer, side: side,
                                                     refreshRate: model.camera.previewRate,
                                                     previewScale: CGFloat(model.camera.previewScale), tap: { _, _ in })
                                            .aspectRatio(step.profile.layout[side] == .horizontal ? 16.0 / 9 : 9.0 / 16,
                                                         contentMode: .fit)
                                            .clipShape(RoundedRectangle(cornerRadius: 12))
                                        Text(step.route.outputName(side, profile: step.profile)).font(.caption)
                                    }.frame(maxWidth: .infinity)
                                }
                            }.frame(maxHeight: 310)
                        }
                        if model.report.state == "checking" {
                            ProgressView("Conferindo os dois vídeos e o áudio…")
                        } else {
                            Text(model.camera.elapsed.clockText + " / " + Double(step.seconds).clockText)
                                .font(.title2.monospacedDigit())
                            ProgressView(value: min(1, max(0, model.camera.elapsed / Double(step.seconds))))
                            Text(String(format: "%.1f / %.1f FPS · %d perdas", model.camera.horizontalFPS,
                                        model.camera.verticalFPS, model.camera.losses)).monospacedDigit()
                            Text("Pressão · \(model.camera.conditions.caption)").font(.caption)
                        }
                    }.padding()
                }
                Button("Parar calibração", role: .destructive) { model.cancel() }.buttonStyle(.bordered)
            }
        }
        .padding(.bottom)
        .navigationTitle(model.finished ? (model.report.state == "done" ? "Resultados" : "Teste interrompido") : "Calibrando")
    }
}
