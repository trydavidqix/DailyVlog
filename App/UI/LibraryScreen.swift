import AVKit
import AVFoundation
import SwiftUI

private struct MovieSelection: Identifiable {
    let segment: SegmentKey
    let side: VideoSide
    var url: URL { SegmentFiles.url(segment, side) }
    var id: String { segment.videoName(side) }
}

@MainActor
struct LibraryScreen: View {
    @StateObject private var library = MediaLibrary()
    @Environment(\.dismiss) private var dismiss
    @State private var playback: MovieSelection?
    @State private var confirm: MovieSelection?

    var body: some View {
        NavigationStack {
            Group {
                if library.busy && library.segments.isEmpty { ProgressView("A verificar os vídeos") }
                else if library.segments.isEmpty {
                    ContentUnavailableView("Sem vídeos", systemImage: "rectangle.stack",
                                           description: Text("Cada tomada guarda dois vídeos independentes nesta app."))
                } else {
                    List {
                        ForEach(orderedTakes, id: \.self) { take in
                            let parts = library.segments.filter { $0.id.take == take }
                                .sorted { $0.id.number < $1.id.number }
                            Section {
                                ForEach(parts) { item in
                                    segmentRow(item)
                                        .listRowBackground(Palette.panel)
                                        .padding(.vertical, 6)
                                }
                            } header: {
                                if let first = parts.first {
                                    Text(first.created.formatted(date: .abbreviated, time: .standard))
                                }
                            } footer: {
                                if parts.count > 1 {
                                    Text("O perfil mudou durante a gravação. Pode haver uma pausa entre as partes.")
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(Palette.base)
                }
            }
            .navigationTitle("Vídeos")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Concluído") { dismiss() }.disabled(library.busy)
                }
            }
            .task { await library.reload() }
            .interactiveDismissDisabled(library.busy)
            .fullScreenCover(item: $playback) { selection in MoviePlayer(url: selection.url) }
            .alert("Biblioteca", isPresented: Binding(get: { library.message != nil },
                                                       set: { if !$0 { library.message = nil } })) {
                Button("OK") { library.message = nil }
            } message: { Text(library.message ?? "") }
            .confirmationDialog("A cópia anterior não foi confirmada. O vídeo pode já estar em Fotos.",
                                isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                                titleVisibility: .visible, presenting: confirm) { selection in
                Button("Guardar outra cópia") {
                    Task { await library.export(selection.segment, side: selection.side, confirmUncertain: true) }
                }
                Button("Cancelar", role: .cancel) {}
            }
        }
        .tint(Palette.mint)
        .preferredColorScheme(.dark)
    }

    private var orderedTakes: [UUID] {
        var seen = Set<UUID>()
        return library.segments.compactMap { seen.insert($0.id.take).inserted ? $0.id.take : nil }
    }

    private func segmentRow(_ segment: Segment) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Parte \(segment.id.number)").font(.headline)
                Spacer()
                Text(segment.duration.clockText).font(.subheadline.monospacedDigit())
            }
            HStack {
                Text(segment.profile?.label ?? "Recuperado")
                Spacer()
                Label(segment.isComplete ? "Par guardado" : "Parcial",
                      systemImage: segment.isComplete ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(segment.isComplete ? Palette.mint : Palette.gold)
            }
            .font(.subheadline.weight(.semibold))
            if let reason = segment.reason { Text(reason).foregroundStyle(Palette.gold).font(.caption) }
            if !segment.issues.isEmpty {
                Text(segment.issues.joined(separator: "\n")).foregroundStyle(Palette.gold).font(.caption)
            }
            ForEach(VideoSide.allCases) { side in
                if segment.playable.contains(side) {
                    movieActions(segment, side)
                } else {
                    Label("\(side.ratio) indisponível", systemImage: "video.slash").foregroundStyle(.secondary)
                }
            }
            Text(technicalSummary(segment))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(segment.lossCount == 0 && !segment.discontinuity ? Palette.secondary : Palette.gold)
        }
    }

    private func technicalSummary(_ item: Segment) -> String {
        var values = [String(format: "%.1f FPS", item.effectiveFPS), "\(item.lossCount) perdas detetadas"]
        if item.discontinuity { values.append("Descontinuidade") }
        if let source = item.actualSource { values.append("Fonte \(source)") }
        if let scaled = item.scaledSide { values.append("\(scaled.label) ampliado") }
        return values.joined(separator: "  ·  ")
    }

    private func movieActions(_ segment: Segment, _ side: VideoSide) -> some View {
        let selection = MovieSelection(segment: segment.id, side: side)
        let saved = segment.exported[side] == .saved
        let unknown = segment.exported[side] == .uncertain
        return HStack(spacing: 10) {
            Button { playback = selection } label: {
                Label(side.ratio, systemImage: "play.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(side == .horizontal ? Palette.gold : Palette.mint)
                    .frame(minHeight: 44)
            }.accessibilityLabel("Reproduzir \(side.label)")
            Spacer(minLength: 0)
            Button {
                if unknown { confirm = selection }
                else { Task { await library.export(segment.id, side: side) } }
            } label: {
                Image(systemName: saved ? "checkmark.circle.fill" : (unknown ? "questionmark.circle" : "photo.badge.plus"))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(saved ? "Em Fotos" : "Guardar \(side.label) em Fotos")
            .disabled(saved || library.busy)
            ShareLink(item: selection.url) {
                Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
            }.accessibilityLabel("Partilhar \(side.label)")
        }
        .buttonStyle(.borderless)
    }
}

private struct MoviePlayer: View {
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    let url: URL

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: player)
            Button("Fechar") { dismiss() }
                .buttonStyle(.borderedProminent).tint(.black.opacity(0.65)).padding()
        }
        .onAppear {
            let sound = AVAudioSession.sharedInstance()
            try? sound.setCategory(.playback, mode: .moviePlayback)
            try? sound.setActive(true)
            let movie = AVPlayer(url: url)
            player = movie
            movie.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

@MainActor
struct CameraDetails: View {
    @ObservedObject var model: CameraModel
    @Environment(\.dismiss) private var dismiss
    private var state: CameraState { model.state }

    var body: some View {
        NavigationStack {
            List {
                Section("Sessão atual") {
                    LabeledContent("Entrada", value: state.sourceSize ?? "A verificar")
                    LabeledContent("Saída", value: state.profile.label + " FPS")
                    LabeledContent("Vídeo", value: state.profile.isUHD ? "HEVC · SDR" : "H.264 · SDR")
                    LabeledContent("Som", value: state.audioReady ? "Microfone · AAC" : "Indisponível")
                    LabeledContent("Estabilização", value: state.conditions.stabilized ? "Padrão" : "Inativa")
                    LabeledContent("Pressão", value: state.conditions.caption)
                    if let space = state.conditions.availableBytes {
                        LabeledContent("Espaço disponível",
                                       value: ByteCountFormatter.string(fromByteCount: space, countStyle: .file))
                    }
                }
                Section("Perfis da câmara") {
                    ForEach(CaptureProfile.selectable) { profile in
                        LabeledContent(profile.label + " FPS",
                                       value: state.capabilities.profiles.contains(profile) ? "Elegível" : "Indisponível")
                    }
                    Text("O desempenho simultâneo é medido ao gravar. Se faltar capacidade, a app fecha os dois vídeos e continua numa nova parte. Pode haver uma pausa.")
                    Text("Uma fonte 4K não contém dois recortes 4K nativos perpendiculares. O símbolo de expansão identifica a saída ampliada. A orientação fica fixa durante a tomada.")
                    Text("O modo Eco reduz o débito e utiliza uma entrada 1080p. A qualidade máxima não é reposta durante a mesma tomada.")
                }.font(.subheadline)
                Section("Privacidade") {
                    Text("Os originais ficam na app. Só são copiados para Fotos ou partilhados quando o pedires.")
                    NavigationLink("Licenças e atribuições") { NoticesView() }
                }
            }
            .navigationTitle("AppCam")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
    }
}

private struct NoticesView: View {
    private var notices: String {
        guard let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "Licenças indisponíveis." }
        return text
    }

    var body: some View {
        ScrollView { Text(verbatim: notices).font(.footnote).textSelection(.enabled).padding() }
            .navigationTitle("Licenças")
            .navigationBarTitleDisplayMode(.inline)
    }
}
