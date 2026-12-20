// Adapted from HorizonCamera MediaLibrary.swift and AdvancedCameraSupport.swift.
// MIT · ce39bdee44. Two autonomous MOVs, atomic receipts, add-only Photos access.
import AVFoundation
import Photos
import Combine
import CoreImage
import ImageIO

enum SegmentFiles {
    static var directory: URL {
        URL.documentsDirectory.appendingPathComponent("Captures", isDirectory: true)
    }

    static func prepare(profile: CaptureProfile) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard StorageBudget(profile: profile).canStart(available: Conditions.freeSpace()) else {
            throw RecordingError.storage("Espaço insuficiente para gravar e fechar os dois vídeos.")
        }
        return directory
    }

    static func url(_ id: SegmentKey, _ side: VideoSide) -> URL {
        directory.appendingPathComponent(id.videoName(side))
    }

    static func receipt(_ id: SegmentKey, in folder: URL = directory) -> URL {
        folder.appendingPathComponent(id.name).appendingPathExtension("json")
    }

    static func persist(_ segment: Segment, in folder: URL = directory) throws {
        try JSONEncoder().encode(segment).write(to: receipt(segment.id, in: folder), options: .atomic)
    }

    static func hasMedia(_ id: SegmentKey) -> Bool {
        VideoSide.allCases.contains { FileManager.default.fileExists(atPath: url(id, $0).path) }
    }
}

/// All library operations take place outside the sample and main queues.
/// Each receipt belongs to one pair. Damage to one index never hides the rest.
actor SegmentStore {
    static let shared = SegmentStore()

    func load(in folder: URL = SegmentFiles.directory, rechecking: SegmentKey? = nil) async throws -> [Segment] {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                               options: [.skipsHiddenFiles])
        var ids = Set<SegmentKey>()
        for file in files where file.pathExtension.lowercased() == "mov" {
            let name = file.deletingPathExtension().lastPathComponent
            guard name.hasSuffix("_H") || name.hasSuffix("_V"),
                  let id = SegmentKey(name: String(name.dropLast(2))) else { continue }
            ids.insert(id)
        }

        var segments: [Segment] = []
        for id in ids {
            let receipt = SegmentFiles.receipt(id, in: folder)
            var segment: Segment
            let exists = fm.fileExists(atPath: receipt.path)
            // A protected file is not a corrupt index. Never move or overwrite it.
            let contents: Data?
            do { contents = exists ? try Data(contentsOf: receipt) : nil }
            catch {
                var locked = Segment(id: id, created: Date(), profile: nil)
                locked.note("Índice temporariamente inacessível. Desbloqueia o iPhone e reabre a biblioteca.")
                for side in VideoSide.allCases { locked.exported[side] = .uncertain }
                segments.append(locked)
                continue
            }
            if let data = contents,
               let saved = try? JSONDecoder().decode(Segment.self, from: data), saved.id == id {
                segment = saved
            } else {
                if exists {
                    let backup = folder.appendingPathComponent("backup-\(UUID().uuidString).json")
                    do { try fm.moveItem(at: receipt, to: backup) }
                    catch {
                        var blocked = Segment(id: id, created: Date(), profile: nil)
                        blocked.note("Índice danificado. Não foi possível criar uma cópia segura.")
                        segments.append(blocked)
                        continue
                    }
                }
                segment = Segment(id: id, created: Date(), profile: nil)
                segment.note("Ficheiro recuperado sem índice confirmado.")
                for side in VideoSide.allCases { segment.exported[side] = .uncertain }
            }
            var changed = false
            for side in VideoSide.allCases {
                if segment.exported[side] == .pending {
                    segment.exported[side] = .uncertain
                    changed = true
                }
                let accessible = fm.fileExists(atPath: folder.appendingPathComponent(id.videoName(side)).path)
                if !accessible && segment.playable.contains(side) {
                    segment.playable.removeAll { $0 == side }
                    segment.note("Falta o ficheiro \(segment.outputTitle(side)).")
                    changed = true
                }
            }
            if !segment.inspected || id == rechecking {
                segment = await inspect(segment, in: folder)
                changed = true
            }
            if changed {
                do { try SegmentFiles.persist(segment, in: folder) }
                catch { segment.note("Não foi possível guardar a verificação do índice.") }
            }
            segments.append(segment)
        }
        return segments.sorted { $0.created > $1.created }
    }

    func inspect(_ original: Segment, in folder: URL = SegmentFiles.directory) async -> Segment {
        var result = original
        result.playable = []
        let tolerance = 1.0 / Double(original.profile?.minimumFPS ?? 30) + 0.002
        var durations: [Double] = []
        for side in VideoSide.allCases {
            let url = folder.appendingPathComponent(original.id.videoName(side))
            do {
                guard FileManager.default.fileExists(atPath: url.path),
                      let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
                    throw RecordingError.storage("Ficheiro ausente ou vazio.")
                }
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration)
                let videos = try await asset.loadTracks(withMediaType: .video)
                let sounds = try await asset.loadTracks(withMediaType: .audio)
                guard duration.isNumeric, duration > .zero, videos.count == 1, let video = videos.first else {
                    throw RecordingError.storage("Pista de vídeo inválida.")
                }
                let size = try await video.load(.naturalSize)
                if let profile = original.profile, profile.dualProRes {
                    let expected = profile.dualLT ? kCMVideoCodecType_AppleProRes422LT : kCMVideoCodecType_AppleProRes422HQ
                    let descriptions = try await video.load(.formatDescriptions)
                    if !descriptions.contains(where: { CMFormatDescriptionGetMediaSubType($0) == expected }) {
                        result.note("O codec \(profile.quality.title) não foi confirmado em \(original.outputTitle(side)).")
                    }
                }
                if original.profile?.hdr == true {
                    let descriptions = try await video.load(.formatDescriptions)
                    let verified = descriptions.contains { description in
                        guard let curve = CMFormatDescriptionGetExtension(description,
                                extensionKey: kCMFormatDescriptionExtension_TransferFunction) else { return false }
                        return CFEqual(curve, kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG)
                    }
                    if !verified { result.note("Metadados HDR HLG por confirmar em \(original.outputTitle(side)).") }
                }
                if original.profile == .mixedPro {
                    let descriptions = try await video.load(.formatDescriptions)
                    let codec = side == .horizontal ? kCMVideoCodecType_HEVC : kCMVideoCodecType_AppleProRes422LT
                    if !descriptions.contains(where: { CMFormatDescriptionGetMediaSubType($0) == codec }) {
                        result.note("O codec do perfil ProRes LT não foi confirmado em \(original.outputTitle(side)).")
                    }
                }
                if #available(iOS 17.2, *), original.profile?.log == true {
                    let descriptions = try await video.load(.formatDescriptions)
                    let verified = descriptions.contains { description in
                        guard let flag = CMFormatDescriptionGetExtension(description,
                                extensionKey: kCMFormatDescriptionExtension_LogTransferFunction) else { return false }
                        return CFEqual(flag, kCVImageBufferLogTransferFunction_AppleLog)
                    }
                    if !verified { result.note("Metadados Apple Log por confirmar em \(original.outputTitle(side)).") }
                }
                if let profile = original.profile {
                    let expected = side.size(for: profile)
                    if size.width != expected.width || size.height != expected.height {
                        result.note("Dimensões inesperadas em \(original.outputTitle(side)).")
                    }
                }
                guard try Self.readsFirstFrame(asset, track: video, video: true, log: original.profile?.tenBit == true) else {
                    throw RecordingError.storage("O primeiro fotograma não é legível.")
                }
                result.playable.append(side)
                let videoRange = try await video.load(.timeRange)
                durations.append(videoRange.duration.seconds)
                if original.pairs == 0, videoRange.duration.seconds > 0.3 {
                    // A fragmented file may have a readable header but a damaged tail.
                    // Locate a frame near the final fragment before offering playback.
                    let start = videoRange.end - CMTime(seconds: 0.25, preferredTimescale: 60_000)
                    if try !Self.readsFirstFrame(asset, track: video, video: true, log: original.profile?.tenBit == true,
                                                 from: start) {
                        result.note("Último fragmento de \(original.outputTitle(side)) por confirmar.")
                    }
                }
                if original.duration > 0, abs(videoRange.duration.seconds - original.duration) > tolerance {
                    result.note("Duração de vídeo inesperada em \(original.outputTitle(side)).")
                }
                guard sounds.count == 1, let audio = sounds.first,
                      try Self.readsFirstFrame(asset, track: audio, video: false) else {
                    throw RecordingError.audio("Pista de áudio ausente ou ilegível.")
                }
                let soundRange = try await audio.load(.timeRange)
                if abs(videoRange.start.seconds - soundRange.start.seconds) > tolerance ||
                    abs(videoRange.end.seconds - soundRange.end.seconds) > tolerance {
                    result.note("Confere o alinhamento de som em \(original.outputTitle(side)).")
                }
            } catch {
                result.note("\(original.outputTitle(side)) · \(error.localizedDescription)")
            }
        }
        if durations.count == 2, abs(durations[0] - durations[1]) > tolerance {
            result.note("Os vídeos têm durações diferentes.")
        }
        if result.duration <= 0 { result.duration = durations.max() ?? 0 }
        result.inspected = true
        return result
    }

    private static func readsFirstFrame(_ asset: AVAsset, track: AVAssetTrack, video: Bool, log: Bool = false,
                                        from start: CMTime? = nil) throws -> Bool {
        let reader = try AVAssetReader(asset: asset)
        if let start { reader.timeRange = CMTimeRange(start: start, duration: .positiveInfinity) }
        let settings: [String: Any] = video
            ? [kCVPixelBufferPixelFormatTypeKey as String: log ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            : [AVFormatIDKey: kAudioFormatLinearPCM]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return false }
        reader.add(output)
        guard reader.startReading() else { return false }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) == 0 { continue }
            return CMSampleBufferDataIsReady(sample)
        }
        return false
    }

    /// One PhotoKit transaction adds both resources. Pending is durable before
    /// Photos is called, so recovery after termination cannot add duplicates.
    func autoExport(_ input: Segment) async -> Bool {
        guard input.isComplete, input.exported.values.allSatisfy({ $0 == .local }),
              PhotoDelivery.allowed else { return false }
        var copy = input
        let paths = VideoSide.allCases.map { SegmentFiles.url(copy.id, $0) }
        let sizes = paths.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        guard sizes.count == 2, let free = Conditions.freeSpace(),
              free > sizes.reduce(Int64(100_000_000), { $0 + Int64($1) }) else { return false }
        for side in VideoSide.allCases { copy.exported[side] = .pending }
        do { try SegmentFiles.persist(copy) } catch { return false }
        do {
            try await PhotoDelivery.save(paths, type: .video, created: input.created)
        } catch {
            for side in VideoSide.allCases { copy.exported[side] = .local }
            try? SegmentFiles.persist(copy)
            return false
        }
        for side in VideoSide.allCases { copy.exported[side] = .saved }
        do { try SegmentFiles.persist(copy) } catch { return false }
        return true
    }

    /// Removes both MOVs and the receipt of one part. Copies already in Photos stay there.
    /// Movies go first: a receipt without media is reindexed as missing, never the reverse.
    func delete(_ id: SegmentKey, in folder: URL = SegmentFiles.directory) throws {
        let fm = FileManager.default
        var failure: Error?
        for side in VideoSide.allCases {
            let url = folder.appendingPathComponent(id.videoName(side))
            if fm.fileExists(atPath: url.path) {
                do { try fm.removeItem(at: url) } catch { failure = error }
            }
        }
        if let failure { throw failure }
        let receipt = SegmentFiles.receipt(id, in: folder)
        if fm.fileExists(atPath: receipt.path) { try fm.removeItem(at: receipt) }
    }

    func setPhotoState(id: SegmentKey, side: VideoSide, from expected: PhotoState, state: PhotoState) throws -> Segment {
        var copy = try JSONDecoder().decode(Segment.self, from: Data(contentsOf: SegmentFiles.receipt(id)))
        guard copy.id == id, copy.playable.contains(side) else {
            throw RecordingError.storage("O vídeo já não está na biblioteca.")
        }
        guard (copy.exported[side] ?? .local) == expected else {
            throw RecordingError.storage("O estado da cópia mudou. Reabre a biblioteca.")
        }
        copy.exported[side] = state
        try SegmentFiles.persist(copy)
        return copy
    }
}

enum PhotoDelivery {
    static var allowed: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return status == .authorized || status == .limited
    }

    static func requestOnce() async {
        if PHPhotoLibrary.authorizationStatus(for: .addOnly) == .notDetermined {
            _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
    }

    static func save(_ urls: [URL], type: PHAssetResourceType, created: Date) async throws {
        guard allowed else { throw RecordingError.storage("Sem autorização para adicionar a Fotos.") }
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = created
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                request.addResource(with: type, fileURL: url, options: options)
            }
        }
    }
}

/// A still is a matched camera instant, never a screenshot of the preview.
/// Keep local JPEGs so denied Photos access and interrupted writes are recoverable.
actor StillStore {
    static let shared = StillStore()
    private var directory: URL { URL.documentsDirectory.appendingPathComponent("Photos", isDirectory: true) }

    func files() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return urls.filter {
            $0.pathExtension == "jpg" && ($0.lastPathComponent.hasPrefix("DailyVlog_") ||
                $0.lastPathComponent.hasPrefix("AppCam_"))
        }.sorted {
            $0.lastPathComponent.drop(while: { $0 != "_" }) > $1.lastPathComponent.drop(while: { $0 != "_" })
        }
    }

    func capture(_ frame: PreviewFrame, using renderer: ImageRenderer, date: Date) async -> String {
        var urls = [URL]()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let prefix = "DailyVlog_\(Int(date.timeIntervalSince1970))_\(UUID().uuidString)"
            for side in VideoSide.allCases {
                let path = directory.appendingPathComponent(prefix + "_\(side.id).jpg")
                let options: [CIImageRepresentationOption: Any] = [
                    CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.96
                ]
                guard let data = renderer.context.jpegRepresentation(of: frame[side], colorSpace: renderer.colorSpace,
                                                                       options: options) else {
                    throw RecordingError.storage("Falha ao criar a foto \(side.ratio).")
                }
                try data.write(to: path, options: [.atomic])
                urls.append(path)
            }
        } catch {
            return "Guardadas \(urls.count) de 2 fotos locais. \(error.localizedDescription)"
        }
        do {
            try await PhotoDelivery.save(urls, type: .photo, created: date)
            return "Duas fotos guardadas em Fotos e na app."
        } catch {
            return "Duas fotos na biblioteca da app. Confere a permissão de Fotos e o espaço livre."
        }
    }
}

extension TakeDeletion {
    var warning: String {
        needsWarning
            ? "Há vídeos sem cópia confirmada em Fotos. Apagar pode remover a única cópia."
            : "Os vídeos H e V e os recibos serão removidos da app. As cópias em Fotos mantêm-se."
    }
}

@MainActor
final class MediaLibrary: ObservableObject {
    @Published private(set) var segments: [Segment] = []
    @Published private(set) var busy = false
    @Published private(set) var stills: [URL] = []
    @Published var message: String?

    func reload(rechecking: SegmentKey? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        stills = await StillStore.shared.files()
        do {
            segments = try await SegmentStore.shared.load(rechecking: rechecking)
            guard rechecking == nil else { return }
            // Takes that ended without files keep no entry. Scenes stay removable.
            let present = Set(segments.map(\.id.take))
            ProjectStore.shared.change { book in
                for key in book.takes.keys {
                    if let take = UUID(uuidString: key), !present.contains(take) { book.remove(take: take) }
                }
            }
        }
        catch { message = "Não foi possível ler a biblioteca. \(error.localizedDescription)" }
    }

    func export(_ request: OriginalExport, confirmUncertain: Bool = false) async {
        guard !busy else { return }
        let id = request.id
        guard let current = segments.first(where: { $0.id == id }),
              request == OriginalExport(current, side: request.requestedSide),
              request.uncertain.isEmpty || confirmUncertain else {
            message = "Verifica o estado das cópias antes de repetir."
            return
        }
        guard !request.sides.isEmpty else {
            message = Self.originalSaveMessage(for: id, in: segments)
            return
        }
        busy = true
        defer { busy = false }
        await PhotoDelivery.requestOnce()
        guard PhotoDelivery.allowed else {
            message = "A cópia ficou na app. Autoriza a adição a Fotos ou usa Partilhar."
            return
        }
        let results = await request.deliver(confirmUncertain: confirmUncertain) { side, state in
            try await self.update(id, side: side, state: state)
        } copy: { side in
            try await PhotoDelivery.save([SegmentFiles.url(id, side)], type: .video, created: current.created)
        }
        let details = request.sides.map { side in
            switch results[side] {
            case .saved: return "\(current.outputTitle(side)) guardado em Fotos."
            case .uncertain: return "\(current.outputTitle(side)) por confirmar. Verifica em Fotos antes de repetir."
            default: return "Falha ao guardar o vídeo \(current.outputTitle(side)). O original continua na app."
            }
        }.joined(separator: "\n")
        if request.requestedSide == nil {
            message = Self.originalSaveMessage(for: id, in: segments) + "\n" + details
        } else {
            message = details
        }
    }

    /// Read the updated receipt after the last export, not the snapshot passed to the view.
    nonisolated static func originalSaveMessage(for id: SegmentKey, in segments: [Segment]) -> String {
        guard let part = segments.first(where: { $0.id == id }), !part.playable.isEmpty else {
            return "Vídeos indisponíveis. Não foi possível confirmar a cópia em Fotos."
        }
        if part.originalsSaved { return "Cópia dos dois vídeos em Fotos confirmada." }
        if part.exported.values.contains(.saved) { return "Cópia de 1 de 2 vídeos em Fotos confirmada." }
        return "Cópia em Fotos não confirmada. Verifica antes de repetir."
    }

    func deletionRequest(takes: Set<UUID>) -> TakeDeletion? {
        let request = TakeDeletion(takes: takes, segments: segments)
        if request == nil { message = "Seleção indisponível. Reabre a biblioteca e tenta novamente." }
        return request
    }

    /// Deletes every part of the given takes from the app. Photos copies are kept.
    @discardableResult
    func delete(takes: Set<UUID>, confirming request: TakeDeletion) async -> Bool {
        guard !busy else { return false }
        guard TakeDeletion(takes: takes, segments: segments) == request else {
            message = "A seleção ou os vídeos mudaram. Confirma novamente antes de apagar."
            return false
        }
        busy = true
        defer { busy = false }
        var failed = 0
        for segment in segments where request.parts.contains(segment.id) {
            do { try await SegmentStore.shared.delete(segment.id) } catch { failed += 1 }
        }
        do { segments = try await SegmentStore.shared.load() }
        catch {
            message = "Não foi possível verificar a biblioteca. Reabre antes de tentar novamente."
            return false
        }
        let remaining = Set(segments.map(\.id.take))
        ProjectStore.shared.change { book in
            for take in takes where !remaining.contains(take) { book.remove(take: take) }
        }
        if failed > 0 {
            message = "Não foi possível apagar \(failed) ficheiro(s). Tenta novamente."
            return false
        }
        message = takes.count == 1 ? "Take apagado da app." : "\(takes.count) takes apagados da app."
        return true
    }

    /// Saves one already prepared file, such as a trim, to Photos.
    func save(copy url: URL, created: Date) async -> Bool {
        await PhotoDelivery.requestOnce()
        guard PhotoDelivery.allowed else {
            message = "Autoriza a adição a Fotos ou usa Partilhar."
            return false
        }
        do {
            try await PhotoDelivery.save([url], type: .video, created: created)
            return true
        } catch {
            message = "Não foi possível guardar em Fotos. \(error.localizedDescription)"
            return false
        }
    }

    private func update(_ id: SegmentKey, side: VideoSide, state: PhotoState) async throws {
        guard let current = segments.first(where: { $0.id == id }) else {
            throw RecordingError.storage("Vídeo indisponível.")
        }
        let segment = try await SegmentStore.shared.setPhotoState(id: id, side: side,
            from: current.exported[side] ?? .local, state: state)
        if let position = segments.firstIndex(where: { $0.id == id }) { segments[position] = segment }
    }
}
