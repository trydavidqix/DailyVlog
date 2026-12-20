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
    @ObservedObject private var projects = ProjectStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var playback: MovieSelection?
    @State private var confirm: OriginalExport?
    @State private var selecting = false
    @State private var selected = Set<UUID>()
    @State private var favoritesOnly = false
    @State private var review: ReviewTarget?
    @State private var deletion: TakeDeletion?

    private struct ReviewTarget: Identifiable { let id: UUID }

    var body: some View {
        let visible = orderedTakes
        let eligible = selected.intersection(visible)
        NavigationStack {
            libraryContent(visible)
            .safeAreaInset(edge: .top) { ProjectNotice() }
            .navigationTitle(projects.book.activeTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { libraryToolbar(eligible) }
            .onChange(of: visible) { _, ids in selected.formIntersection(ids) }
            .sheet(item: $review) { target in TakeReview(take: target.id, library: library) }
            .confirmationDialog(deletion?.takes.count == 1 ? "Apagar 1 take da app?" : "Apagar \(deletion?.takes.count ?? 0) takes da app?",
                                isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                                titleVisibility: .visible, presenting: deletion) { request in
                Button("Apagar", role: .destructive) {
                    Task {
                        guard await library.delete(takes: selected.intersection(orderedTakes), confirming: request) else { return }
                        selected.removeAll()
                        selecting = false
                    }
                }
                Button("Cancelar", role: .cancel) {}
            } message: { request in
                Text(request.warning)
            }
        }
        .tint(Palette.blue)
        .preferredColorScheme(.dark)
    }

    private func libraryContent(_ visible: [UUID]) -> some View {
        captureList(visible)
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
                Task { await library.export(selection, confirmUncertain: true) }
            }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func captureList(_ visible: [UUID]) -> some View {
        Group {
            if library.busy && library.segments.isEmpty && library.stills.isEmpty { ProgressView("A verificar os vídeos") }
            else if library.segments.isEmpty && library.stills.isEmpty {
                ContentUnavailableView("Sem capturas", systemImage: "rectangle.stack",
                                       description: Text("Os dois enquadramentos de cada captura ficam aqui."))
            } else {
                List {
                    if !library.stills.isEmpty {
                        Section("Fotos locais") {
                            ForEach(library.stills, id: \.self) { url in
                                HStack {
                                    let side = url.lastPathComponent.hasSuffix("_H.jpg") ? VideoSide.horizontal : .vertical
                                    NavigationLink {
                                        StillPreview(url: url)
                                    } label: {
                                        Label(side.label, systemImage: "photo")
                                        if let stamp = url.lastPathComponent.split(separator: "_").dropFirst().first,
                                           let date = Double(stamp) {
                                            Text(Date(timeIntervalSince1970: date).formatted(date: .abbreviated, time: .standard))
                                                .font(.caption).foregroundStyle(Palette.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    ForEach(visible, id: \.self) { take in
                        let parts = library.segments.filter { $0.id.take == take }
                            .sorted { $0.id.number < $1.id.number }
                        Section {
                            takeHeader(take, parts: parts)
                                .listRowBackground(Palette.panel)
                            if !selecting {
                                ForEach(parts) { item in
                                    segmentRow(item)
                                        .listRowBackground(Palette.panel)
                                        .padding(.vertical, 6)
                                }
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
    }

    @ToolbarContentBuilder
    private func libraryToolbar(_ eligible: Set<UUID>) -> some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Concluído") { dismiss() }.disabled(library.busy)
        }
        ToolbarItem(placement: .topBarLeading) {
            NavigationLink { ProjectsScreen() } label: { Label("Projetos", systemImage: "folder") }
        }
        ToolbarItemGroup(placement: .bottomBar) {
            Button { favoritesOnly.toggle() } label: {
                Image(systemName: favoritesOnly ? "star.fill" : "star")
            }.accessibilityLabel(favoritesOnly ? "Mostrar todos" : "Só favoritos")
            Spacer()
            if selecting {
                Button {
                    let targets = selected.intersection(orderedTakes)
                    let all = targets.allSatisfy { projects.book.entry($0)?.favorite == true }
                    projects.change { book in for take in targets { book.setFavorite(take, !all) } }
                } label: { Image(systemName: "star.leadinghalf.filled") }
                    .disabled(eligible.isEmpty || library.busy).accessibilityLabel("Alternar favoritos")
                Button(role: .destructive) {
                    deletion = library.deletionRequest(takes: selected.intersection(orderedTakes))
                } label: { Image(systemName: "trash") }
                    .disabled(eligible.isEmpty || library.busy).accessibilityLabel("Apagar selecionados")
            }
            Button(selecting ? "Concluir" : "Selecionar") {
                selecting.toggle()
                selected.removeAll()
            }.disabled(library.segments.isEmpty)
        }
    }

    private var orderedTakes: [UUID] {
        projects.book.visibleTakes(in: library.segments, favoritesOnly: favoritesOnly)
    }

    private func takeHeader(_ take: UUID, parts: [Segment]) -> some View {
        let entry = projects.book.entry(take)
        let total = parts.reduce(0) { $0 + $1.duration }
        return HStack(spacing: 12) {
            if selecting {
                Image(systemName: selected.contains(take) ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected.contains(take) ? Palette.blue : Palette.secondary)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.map { ProjectBook.takeLabel($0.number) } ?? "Take anterior").font(.headline)
                    if let speed = parts.first?.timelapse {
                        Text(TimelapseClock.label(speed)).font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Palette.lilac.opacity(0.25), in: Capsule()).foregroundStyle(Palette.lilac)
                    }
                }
                Text(entry.flatMap { e in
                        projects.book.project(of: e.scene).flatMap { p in
                            projects.book.scene(e.scene).map { "\(p.name) / \($0.name)" } }
                     } ?? "Sem projeto")
                    .font(.caption).foregroundStyle(Palette.secondary)
            }
            Spacer()
            Text(total.clockText).font(.subheadline.monospacedDigit())
            if entry != nil {
                Button {
                    projects.change { $0.setFavorite(take, !(entry?.favorite ?? false)) }
                } label: {
                    Image(systemName: entry?.favorite == true ? "star.fill" : "star")
                        .foregroundStyle(entry?.favorite == true ? Palette.lilac : Palette.secondary)
                        .frame(width: 40, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(entry?.favorite == true ? "Remover dos favoritos" : "Marcar como favorito")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if selecting {
                if selected.contains(take) { selected.remove(take) } else { selected.insert(take) }
            } else {
                review = ReviewTarget(id: take)
            }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(selecting ? "Seleciona o take" : "Abre a revisão do take")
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
                    .foregroundStyle(segment.isComplete ? Palette.blue : Palette.lilac)
            }
            .font(.subheadline.weight(.semibold))
            if let reason = segment.reason { Text(reason).foregroundStyle(Palette.lilac).font(.caption) }
            if !segment.issues.isEmpty {
                Text(segment.issues.joined(separator: "\n")).foregroundStyle(Palette.lilac).font(.caption)
            }
            ForEach(VideoSide.allCases) { side in
                if segment.playable.contains(side) {
                    movieActions(segment, side)
                } else {
                    Label("\(segment.outputTitle(side)) indisponível", systemImage: "video.slash").foregroundStyle(.secondary)
                }
            }
            if VideoSide.allCases.contains(where: { !segment.playable.contains($0) }) {
                Button("Verificar ficheiros novamente") {
                    Task { await library.reload(rechecking: segment.id) }
                }
                .disabled(library.busy)
            }
            Text(technicalSummary(segment))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(segment.lossCount == 0 && !segment.discontinuity ? Palette.secondary : Palette.lilac)
        }
    }

    private func technicalSummary(_ item: Segment) -> String {
        var values = [String(format: "%.1f / %.1f FPS", item.effectiveHorizontalFPS, item.effectiveVerticalFPS),
                      "\(item.lossCount) perdas detetadas"]
        if let route = item.cameraMode { values.append(route) }
        if item.lossCount > 0 {
            values.append("Sensor \(item.sensorLosses) · GPU \(item.droppedByGPU ?? 0) · Gravador \(item.droppedByEncoder ?? item.rejectedPairs)")
        }
        if let gaps = item.sourceGaps, gaps > 0 { values.append("\(gaps) intervalos em falta no relógio") }
        if item.discontinuity { values.append("Descontinuidade") }
        if let source = item.actualSource { values.append("Fonte \(source)") }
        if let count = item.pauses { values.append("\(count) retomas") }
        if let sides = item.enlargedOutputs, !sides.isEmpty {
            values.append("Ampliação · " + sides.map { item.outputTitle($0) }.joined(separator: " + "))
        } else if let scaled = item.scaledSide { values.append("Ampliação · \(item.outputTitle(scaled))") }
        return values.joined(separator: "  ·  ")
    }

    private func movieActions(_ segment: Segment, _ side: VideoSide) -> some View {
        let selection = MovieSelection(segment: segment.id, side: side)
        let saved = segment.exported[side] == .saved
        let unknown = segment.exported[side] == .uncertain
        return HStack(spacing: 10) {
            Button { playback = selection } label: {
                Label(segment.outputTitle(side), systemImage: "play.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(side == .horizontal ? Palette.lilac : Palette.blue)
                    .frame(minHeight: 44)
            }.accessibilityLabel("Reproduzir \(segment.outputTitle(side))")
            Spacer(minLength: 0)
            Button {
                let request = OriginalExport(segment, side: side)
                if unknown { confirm = request }
                else { Task { await library.export(request) } }
            } label: {
                Image(systemName: saved ? "checkmark.circle.fill" : (unknown ? "questionmark.circle" : "photo.badge.plus"))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(saved ? "Em Fotos" : "Guardar \(segment.outputTitle(side)) em Fotos")
            .disabled(saved || segment.exported[side] == .pending || library.busy)
            ShareLink(item: selection.url) {
                Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
            }.accessibilityLabel("Partilhar \(segment.outputTitle(side))")
        }
        .buttonStyle(.borderless)
    }
}

private struct StillPreview: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { ContentUnavailableView("Foto indisponível", systemImage: "photo") }
        }
        .onAppear { image = UIImage(contentsOfFile: url.path) }
        .toolbar { ToolbarItem(placement: .primaryAction) { ShareLink(item: url) } }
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
            try? sound.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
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
                    LabeledContent("Câmaras", value: state.route.label)
                    LabeledContent("Saída", value: state.profile.label)
                    if state.kind == .video {
                        ForEach(VideoSide.allCases) { side in
                            let type = MovieChannel.codec(state.profile, side: side)
                            let codec = type == .proRes422HQ ? "ProRes 422 HQ" :
                                (type == .proRes422LT ? "ProRes 422 LT" : (type == .hevc ? "HEVC" : "H.264"))
                            LabeledContent(state.route.outputName(side, profile: state.profile), value: codec + " · " + state.profile.colorTitle)
                        }
                    } else { LabeledContent("Foto", value: "JPEG · sRGB") }
                    LabeledContent("Som", value: state.audioReady ? "Microfone · PCM" : "Indisponível")
                    LabeledContent("Estabilização", value: state.conditions.stabilization.joined(separator: " + "))
                    LabeledContent("Pressão", value: state.conditions.caption)
                    if let hw = state.conditions.hardwareCost, let pressure = state.conditions.pressureCost {
                        LabeledContent("Custo MultiCam", value: String(format: "%.0f%%", hw * 100))
                        LabeledContent("Pressão estimada", value: String(format: "%.0f%%", pressure * 100))
                    }
                    if let detail = state.lossDetail {
                        LabeledContent("Última parte", value: String(format: "%.1f / %.1f FPS", state.horizontalFPS, state.verticalFPS))
                        Text(detail)
                    }
                    if let space = state.conditions.availableBytes {
                        LabeledContent("Espaço disponível",
                                       value: ByteCountFormatter.string(fromByteCount: space, countStyle: .file))
                    }
                }
                Section("Perfis da câmara") {
                    Text("No seletor da objetiva principal, 2× S indica um recorte com resolução nativa do sensor. 2× D é zoom digital. O iPhone decide quais as objetivas e pares disponíveis.")
                    Text("O desempenho simultâneo é medido ao gravar. Se faltar capacidade, a app fecha os dois vídeos e continua numa nova parte. Pode haver uma pausa.")
                    Text("Uma fonte 4K não contém dois recortes 4K nativos perpendiculares. O símbolo de expansão identifica a saída ampliada. A orientação fica fixa durante a tomada.")
                    Text("O modo Eco reduz o débito e usa uma entrada 1080p quando ambas as saídas são HD. A qualidade máxima não é reposta durante a mesma tomada.")
                }.font(.subheadline)
                Section("Privacidade") {
                    Text("Os originais ficam na app. As duas saídas são adicionadas automaticamente a Fotos com a tua autorização. A app não lê a galeria.")
                    NavigationLink("Licenças e atribuições") { NoticesView() }
                }
            }
            .navigationTitle("Daily Vlog")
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
