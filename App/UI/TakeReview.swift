// Post-take review: both framings side by side, a shared non-destructive trim,
// delete, share and save. The capture session is suspended while this is open.
import AVFoundation
import AVKit
import SwiftUI

@MainActor
struct TakeReview: View {
    let take: UUID
    @ObservedObject var library: MediaLibrary
    @ObservedObject private var projects = ProjectStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var part = 1
    @State private var players: [VideoSide: AVPlayer] = [:]
    @State private var duration = 0.0
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var position = 0.0
    @State private var playing = false
    @State private var thumbnails: [UIImage] = []
    @State private var working = false
    @State private var retryExport: OriginalExport?
    @State private var deletion: TakeDeletion?
    @State private var shared: [URL] = []
    @State private var reviewID = UUID()
    @State private var loaded: SegmentKey?
    @State private var loadProblem: String?
    @State private var observer: (owner: AVPlayer, token: Any)?
    @State private var chooseLayout = false
    @State private var chooseAudio = false
    @State private var audioTask: Task<Void, Never>?

    private var parts: [Segment] {
        library.segments.filter { $0.id.take == take }.sorted { $0.id.number < $1.id.number }
    }
    private var segment: Segment? { parts.first { $0.id.number == part } ?? parts.first }
    private var entry: ProjectBook.Entry? { projects.book.entry(take) }
    private var trimmed: Bool { duration > 0 && !(ProjectBook.Trim(start: start, end: end).isFull(duration)) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                if let segment {
                    playerRow(for: segment)
                    if parts.count > 1 {
                        Picker("Parte", selection: $part) {
                            ForEach(parts) { Text("Parte \($0.id.number)").tag($0.id.number) }
                        }.pickerStyle(.segmented).disabled(working || library.busy)
                    }
                    if loaded == segment.id {
                        transport.disabled(working || library.busy)
                        timeline.disabled(working || library.busy)
                    } else if let loadProblem {
                        Text(loadProblem).foregroundStyle(Palette.lilac)
                    } else if !segment.playable.isEmpty {
                        ProgressView("A carregar o intervalo")
                    }
                    if let audioTask {
                        HStack {
                            ProgressView("A verificar o áudio")
                            Spacer()
                            Button("Cancelar") { audioTask.cancel() }
                        }
                    } else {
                        actions(segment)
                    }
                } else if library.busy {
                    ProgressView("A abrir o take")
                } else {
                    ContentUnavailableView("Take indisponível", systemImage: "film",
                                           description: Text("Os ficheiros deste take já não estão na app."))
                }
            }
            .padding()
            .background(Palette.base)
            .safeAreaInset(edge: .top) { ProjectNotice() }
            .navigationTitle(projects.book.title(of: take) ?? "Take")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() }.disabled(working || library.busy) }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        projects.change { $0.setFavorite(take, !(entry?.favorite ?? false)) }
                    } label: {
                        Image(systemName: entry?.favorite == true ? "star.fill" : "star")
                            .foregroundStyle(entry?.favorite == true ? Palette.lilac : Color.white)
                    }
                    .disabled(entry == nil)
                    .accessibilityLabel(entry?.favorite == true ? "Remover dos favoritos" : "Marcar como favorito")
                }
            }
            .confirmationDialog("Apagar este take da app?",
                                isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                                titleVisibility: .visible, presenting: deletion) { request in
                Button("Apagar", role: .destructive) {
                    Task {
                        stopPlayback()
                        if await library.delete(takes: [take], confirming: request) { dismiss() }
                        else { await load() }
                    }
                }
                Button("Cancelar", role: .cancel) {}
            } message: { request in
                Text(request.warning)
            }
            .confirmationDialog("Uma cópia pode já estar em Fotos.",
                                isPresented: Binding(get: { retryExport != nil }, set: { if !$0 { retryExport = nil } }),
                                titleVisibility: .visible, presenting: retryExport) { request in
                Button("Guardar outra cópia") {
                    Task { await library.export(request, confirmUncertain: true) }
                }
                Button("Cancelar", role: .cancel) {}
            } message: { request in
                Text("Por confirmar em Fotos — " + request.uncertain.map(\.label).joined(separator: ", "))
            }
            .alert("Take", isPresented: Binding(get: { library.message != nil },
                                                set: { if !$0 { library.message = nil } })) {
                Button("OK") { library.message = nil }
            } message: { Text(library.message ?? "") }
        }
        .interactiveDismissDisabled(working || library.busy)
        .preferredColorScheme(.dark)
        .tint(Palette.blue)
        .task {
            if library.segments.isEmpty { await library.reload() }
            part = parts.first?.id.number ?? 1
        }
        .task(id: "\(part)-\(segment?.id.name ?? "")") { await load() }
        .onDisappear {
            audioTask?.cancel()
            stopPlayback()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            if !working { TrimExport.clear(reviewID) }
        }
    }

    // MARK: Players

    private func playerRow(for segment: Segment) -> some View {
        HStack(alignment: .center, spacing: 10) {
            ForEach([VideoSide.vertical, .horizontal], id: \.self) { side in
                if segment.playable.contains(side), let player = players[side] {
                    VideoPlayer(player: player)
                        .aspectRatio((segment.profile?.layout[side] ?? side) == .horizontal ? 16 / 9 : 9 / 16, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(alignment: .topLeading) {
                            Text(segment.outputTitle(side)).font(.caption2.bold()).padding(5)
                                .background(.black.opacity(0.6), in: Capsule()).padding(6)
                        }
                        .accessibilityLabel("Vídeo \(segment.outputTitle(side))")
                } else {
                    RoundedRectangle(cornerRadius: 10).fill(Palette.panel)
                        .aspectRatio((segment.profile?.layout[side] ?? side) == .horizontal ? 16 / 9 : 9 / 16, contentMode: .fit)
                        .overlay { Label("\(segment.outputTitle(side)) indisponível", systemImage: "video.slash").font(.caption) }
                }
            }
        }
        .frame(maxHeight: 320)
    }

    private var transport: some View {
        HStack {
            Button { togglePlayback() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.title2).frame(width: 48, height: 44)
            }.accessibilityLabel(playing ? "Pausa" : "Reproduzir")
            Text("\(position.clockText) / \((end - start).clockText)")
                .font(.subheadline.monospacedDigit()).foregroundStyle(Palette.secondary)
            Spacer()
            if trimmed {
                Button("Repor corte") {
                    setTrim(0, duration)
                    saveTrim()
                    seek(0)
                }.font(.subheadline)
            }
        }
    }

    // MARK: Trim

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        ForEach(thumbnails.indices, id: \.self) { index in
                            Image(uiImage: thumbnails[index]).resizable().scaledToFill()
                                .frame(width: width / CGFloat(max(thumbnails.count, 1)), height: 54).clipped()
                        }
                    }
                    .frame(width: width, height: 54, alignment: .leading)
                    .background(Palette.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    if duration > 0 {
                        let left = CGFloat(start / duration) * width
                        let right = CGFloat(end / duration) * width
                        Rectangle().fill(.black.opacity(0.6)).frame(width: left, height: 54)
                        Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, width - right), height: 54)
                            .offset(x: right)
                        RoundedRectangle(cornerRadius: 4).stroke(Palette.lilac, lineWidth: 3)
                            .frame(width: max(8, right - left), height: 54).offset(x: left)
                        handle(at: left, width: width, leading: true)
                        handle(at: right, width: width, leading: false)
                    }
                }
                .coordinateSpace(.named("trim"))
            }
            .frame(height: 54)
            if entry == nil {
                Text("Corte temporário. Este take não tem projeto associado.").font(.caption)
            }
            Text(trimmed ? "Corte \(start.clockText) – \(end.clockText). O original fica intacto."
                         : "Arrasta as extremidades para cortar os dois vídeos.")
                .font(.caption).foregroundStyle(Palette.secondary)
        }
    }

    private func handle(at x: CGFloat, width: CGFloat, leading: Bool) -> some View {
        Capsule().fill(Palette.lilac).frame(width: 14, height: 62)
            .contentShape(Rectangle().inset(by: -12))
            .offset(x: x - 7)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim")).onChanged { value in
                let seconds = Double(max(0, min(width, value.location.x)) / width) * duration
                if leading { setTrim(min(seconds, end - 0.5), end) }
                else { setTrim(start, max(seconds, start + 0.5)) }
                seek(leading ? start : end)
            }.onEnded { _ in saveTrim() })
            .accessibilityElement()
            .accessibilityLabel(leading ? "Início do corte" : "Fim do corte")
            .accessibilityValue((leading ? start : end).clockText)
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.5 : -0.5
                if leading { setTrim(min(max(0, start + step), end - 0.5), end) }
                else { setTrim(start, max(min(duration, end + step), start + 0.5)) }
                saveTrim()
            }
    }

    private func setTrim(_ lower: Double, _ upper: Double) {
        start = max(0, min(lower, duration))
        end = max(start, min(upper, duration))
    }

    private func saveTrim() {
        guard !working, let loaded, loaded == segment?.id, loaded.number == part else { return }
        let value = ProjectBook.Trim(start: start, end: end)
        projects.change { $0.setTrim(take, part: loaded.number, value.isFull(duration) ? nil : value) }
    }

    // MARK: Actions

    private func actions(_ segment: Segment) -> some View {
        HStack(spacing: 12) {
            Button(role: .destructive) { deletion = library.deletionRequest(takes: [take]) } label: {
                Label("Apagar", systemImage: "trash").frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.bordered).tint(Palette.recording)
            if shared.isEmpty {
                Button { chooseAudio = true } label: {
                    Label("Partilhar", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.bordered)
            } else {
                ShareLink(items: shared) {
                    Label("Enviar", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.borderedProminent)
            }
            if canCombine(segment) {
                Button { chooseLayout = true } label: {
                    Label("Combinar", systemImage: "rectangle.on.rectangle").frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.bordered)
            }
            Button { perform(segment) { await saveToPhotos(segment, trim: $0) } } label: {
                Label("Salvar", systemImage: "photo.badge.plus").frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.borderedProminent)
        }
        .disabled(working || library.busy || loaded != segment.id)
        .overlay { if working { ProgressView() } }
        .labelStyle(VerticalLabel())
        .confirmationDialog("Som para partilhar", isPresented: $chooseAudio, titleVisibility: .visible) {
            Button("AAC com picos verificados") { prepareShare(segment, verify: true) }
            Button("Manter som original") { prepareShare(segment, verify: false) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("O AAC cria cópias temporárias sem recodificar o vídeo. Pode demorar e reduzir o volume para evitar picos.")
        }
        .confirmationDialog("Combinar os dois vídeos num só", isPresented: $chooseLayout, titleVisibility: .visible) {
            ForEach(CombineExport.Layout.allCases) { layout in
                Button(segment.cameraLabels == nil ? layout.title : segment.outputTitle(layout == .horizontalMain ? .horizontal : .vertical) + " em destaque") { perform(segment) { await combine(segment, layout: layout, trim: $0) } }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(trimmed ? "Usa o corte escolhido e o som do vídeo horizontal." : "Usa o som do vídeo horizontal.")
        }
        .onChange(of: start) { shared = [] }
        .onChange(of: end) { shared = [] }
        .onChange(of: part) { shared = [] }
    }

    private func prepareShare(_ segment: Segment, verify: Bool) {
        perform(segment, verifying: verify) { trim in
            if playing { togglePlayback() }
            // Isolate intermediate cuts so cancellation or a failed encode
            // never leaves a second full-size pair until review is closed.
            let scratch = verify && trim != nil ? UUID() : nil
            defer { if let scratch { TrimExport.clear(scratch) } }
            let urls = await prepare(segment, trim: trim, staging: scratch)
            guard loaded == segment.id, !urls.isEmpty, !Task.isCancelled else { return }
            do {
                let copies = verify ? try await VerifiedAudioExport.export(urls, in: TrimExport.folder(reviewID)) : urls
                if loaded == segment.id, !Task.isCancelled { shared = copies }
            } catch {
                if !Task.isCancelled { library.message = error.localizedDescription }
            }
        }
    }

    /// Two cameras only: one camera gives two crops of the same image.
    /// 10-bit takes (Apple Log, HDR) are excluded: the combined movie is SDR.
    private func canCombine(_ segment: Segment) -> Bool {
        segment.cameraMode?.contains(" + ") == true && segment.profile?.tenBit != true &&
            VideoSide.allCases.allSatisfy { segment.playable.contains($0) }
    }

    /// Freeze both the selected part and the edit before the first suspension.
    private func perform(_ segment: Segment, verifying: Bool = false,
                         action: @escaping @MainActor (ProjectBook.Trim?) async -> Void) {
        guard !working, !library.busy, loaded == segment.id, self.segment?.id == segment.id else { return }
        let trim = trimmed ? ProjectBook.Trim(start: start, end: end) : nil
        working = true
        let task = Task { @MainActor in
            defer {
                working = false
                audioTask = nil
                if loaded == nil { TrimExport.clear(reviewID) }
            }
            guard loaded == segment.id else { return }
            await action(trim)
        }
        if verifying { audioTask = task }
    }

    private func combine(_ segment: Segment, layout: CombineExport.Layout, trim: ProjectBook.Trim?) async {
        let name = (projects.book.entry(take).map { ProjectBook.takeLabel($0.number).replacingOccurrences(of: " ", with: "_") }
            ?? segment.id.name) + "_\(segment.id.number)_Combinado"
        do {
            let url = try await CombineExport.export(horizontal: SegmentFiles.url(segment.id, .horizontal),
                                                     vertical: SegmentFiles.url(segment.id, .vertical),
                                                     trim: trim,
                                                     layout: layout, name: name, review: reviewID)
            guard loaded == segment.id else { return }
            shared = [url]
            if await library.save(copy: url, created: segment.created) {
                library.message = "Vídeo combinado guardado em Fotos. Usa Enviar para o partilhar."
            }
        } catch {
            library.message = error.localizedDescription
        }
    }

    /// Originals when uncut, otherwise passthrough copies of the chosen range.
    private func prepare(_ segment: Segment, trim: ProjectBook.Trim?, staging: UUID? = nil) async -> [URL] {
        let sides = VideoSide.allCases.filter { segment.playable.contains($0) }
        guard let trim else { return sides.map { SegmentFiles.url(segment.id, $0) } }
        var urls: [URL] = []
        let name = projects.book.entry(take).map { ProjectBook.takeLabel($0.number).replacingOccurrences(of: " ", with: "_") }
            ?? segment.id.name
        do {
            for side in sides {
                try Task.checkCancellation()
                urls.append(try await TrimExport.export(SegmentFiles.url(segment.id, side),
                                                        trim: trim,
                                                        name: "\(name)_\(segment.id.number)_\(side == .horizontal ? "A" : "B")_\((segment.profile?.layout[side] ?? side).rawValue)", review: staging ?? reviewID))
                guard loaded == segment.id else { return [] }
            }
        } catch {
            if !Task.isCancelled { library.message = error.localizedDescription }
            return []
        }
        return urls
    }

    private func saveToPhotos(_ segment: Segment, trim: ProjectBook.Trim?) async {
        if trim == nil {
            let request = OriginalExport(segment)
            if request.uncertain.isEmpty { await library.export(request) }
            else { retryExport = request }
            return
        }
        let urls = await prepare(segment, trim: trim)
        guard !urls.isEmpty else { return }
        var saved = 0
        for url in urls {
            guard loaded == segment.id else { return }
            if await library.save(copy: url, created: segment.created) { saved += 1 }
        }
        if saved == urls.count { library.message = "Corte guardado em Fotos. O original continua na app." }
    }

    // MARK: Playback

    private func load() async {
        guard !Task.isCancelled else { return }
        stopPlayback()
        thumbnails = []
        loadProblem = nil
        shared = []
        guard let segment, !segment.playable.isEmpty, segment.id.number == part else { return }
        let sound = AVAudioSession.sharedInstance()
        try? sound.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? sound.setActive(true)
        var created: [VideoSide: AVPlayer] = [:]
        for side in VideoSide.allCases where segment.playable.contains(side) {
            let player = AVPlayer(url: SegmentFiles.url(segment.id, side))
            // One soundtrack only. Both files carry the same microphone.
            player.isMuted = side == .vertical && segment.playable.contains(.horizontal)
            player.actionAtItemEnd = .pause
            created[side] = player
        }
        players = created
        let reference = created[.horizontal] ?? created[.vertical]
        let source = SegmentFiles.url(segment.id, segment.playable.contains(.horizontal) ? .horizontal : .vertical)
        let asset = AVURLAsset(url: source)
        let seconds = (try? await asset.load(.duration).seconds).flatMap { $0.isFinite ? $0 : nil } ?? segment.duration
        guard !Task.isCancelled, self.segment?.id == segment.id, part == segment.id.number else { return }
        guard seconds > 0 else {
            loadProblem = "Não foi possível ler a duração. Reabre o take."
            return
        }
        duration = seconds
        let previous = entry?.trims[part]
        let stored = previous?.clamped(to: duration)
        if previous != nil && stored == nil {
            loadProblem = "O corte guardado é inválido para esta parte. Verifica os ficheiros."
            return
        }
        loaded = segment.id
        setTrim(stored?.start ?? 0, stored?.end ?? duration)
        seek(start)
        if let reference {
            let token = reference.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { time in
                MainActor.assumeIsolated { if loaded == segment.id { tick(time.seconds) } }
            }
            observer = (reference, token)
        }
        let images = await Self.thumbnails(asset, duration: duration, count: 8)
        guard !Task.isCancelled, loaded == segment.id else { return }
        thumbnails = images
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        position = max(0, seconds - start)
        if playing && seconds >= end {
            playing = false
            players.values.forEach { $0.pause() }
            seek(start)
        }
    }

    private func togglePlayback() {
        if playing {
            players.values.forEach { $0.pause() }
            playing = false
            return
        }
        if let current = (players[.horizontal] ?? players[.vertical])?.currentTime().seconds,
           current < start || current >= end - 0.05 { seek(start) }
        let host = CMClockGetHostTimeClock()
        let begin = CMTimeAdd(CMClockGetTime(host), CMTime(value: 1, timescale: 5))
        for player in players.values {
            player.automaticallyWaitsToMinimizeStalling = false
            player.setRate(1, time: .invalid, atHostTime: begin)
        }
        playing = true
    }

    private func seek(_ seconds: Double) {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        for player in players.values {
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        position = max(0, seconds - start)
    }

    private func stopPlayback() {
        players.values.forEach { $0.pause() }
        loaded = nil
        if let observer { observer.owner.removeTimeObserver(observer.token) }
        observer = nil
        playing = false
        players = [:]
    }

    private static func thumbnails(_ asset: AVURLAsset, duration: Double, count: Int) async -> [UIImage] {
        guard duration > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        var images: [UIImage] = []
        for index in 0..<count {
            if Task.isCancelled { break }
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image { images.append(UIImage(cgImage: image)) }
        }
        return images
    }
}

/// Owns the library for a review opened from the camera.
@MainActor
struct TakeReviewSheet: View {
    let take: UUID
    @StateObject private var library = MediaLibrary()

    var body: some View { TakeReview(take: take, library: library) }
}

/// Icon above a short title, so four actions fit on a phone.
private struct VerticalLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 3) {
            configuration.icon.font(.body)
            configuration.title.font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}
