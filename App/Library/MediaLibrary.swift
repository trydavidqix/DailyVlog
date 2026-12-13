// Adapted from HorizonCamera MediaLibrary.swift and AdvancedCameraSupport.swift.
// MIT · ce39bdee44. Two autonomous MOVs, atomic receipts, add-only Photos access.
import AVFoundation
import Photos
import Combine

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

    static func receipt(_ id: SegmentKey) -> URL {
        directory.appendingPathComponent(id.name).appendingPathExtension("json")
    }

    static func persist(_ segment: Segment) throws {
        try JSONEncoder().encode(segment).write(to: receipt(segment.id), options: .atomic)
    }

    static func hasMedia(_ id: SegmentKey) -> Bool {
        VideoSide.allCases.contains { FileManager.default.fileExists(atPath: url(id, $0).path) }
    }
}

/// All library operations take place outside the sample and main queues.
/// Each receipt belongs to one pair. Damage to one index never hides the rest.
actor SegmentStore {
    static let shared = SegmentStore()

    func load() async throws -> [Segment] {
        let fm = FileManager.default
        let folder = SegmentFiles.directory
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
            let receipt = SegmentFiles.receipt(id)
            var segment: Segment
            let exists = fm.fileExists(atPath: receipt.path)
            if let data = try? Data(contentsOf: receipt),
               let saved = try? JSONDecoder().decode(Segment.self, from: data), saved.id == id {
                segment = saved
            } else {
                if exists {
                    let backup = folder.appendingPathComponent("backup-\(UUID().uuidString).json")
                    try fm.moveItem(at: receipt, to: backup)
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
                let accessible = fm.fileExists(atPath: SegmentFiles.url(id, side).path)
                if !accessible && segment.playable.contains(side) {
                    segment.playable.removeAll { $0 == side }
                    segment.note("Falta o ficheiro \(side.ratio).")
                    changed = true
                }
            }
            if !segment.inspected {
                segment = await inspect(segment)
                changed = true
            }
            if changed { try SegmentFiles.persist(segment) }
            segments.append(segment)
        }
        return segments.sorted { $0.created > $1.created }
    }

    func inspect(_ original: Segment) async -> Segment {
        var result = original
        result.playable = []
        let tolerance = 1.0 / Double(original.profile?.fps ?? 30) + 0.002
        var durations: [Double] = []
        for side in VideoSide.allCases {
            let url = SegmentFiles.url(original.id, side)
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
                if let profile = original.profile {
                    let expected = side.size(for: profile)
                    if size.width != expected.width || size.height != expected.height {
                        result.note("Dimensões inesperadas em \(side.ratio).")
                    }
                }
                guard try Self.readsFirstFrame(asset, track: video, video: true) else {
                    throw RecordingError.storage("O primeiro fotograma não é legível.")
                }
                result.playable.append(side)
                let videoRange = try await video.load(.timeRange)
                durations.append(videoRange.duration.seconds)
                if original.duration > 0, abs(videoRange.duration.seconds - original.duration) > tolerance {
                    result.note("Duração de vídeo inesperada em \(side.ratio).")
                }
                guard sounds.count == 1, let audio = sounds.first,
                      try Self.readsFirstFrame(asset, track: audio, video: false) else {
                    throw RecordingError.audio("Pista de áudio ausente ou ilegível.")
                }
                let soundRange = try await audio.load(.timeRange)
                if abs(videoRange.start.seconds - soundRange.start.seconds) > tolerance ||
                    abs(videoRange.end.seconds - soundRange.end.seconds) > tolerance {
                    result.note("Confere o alinhamento de som em \(side.ratio).")
                }
            } catch {
                result.note("\(side.ratio) · \(error.localizedDescription)")
            }
        }
        if durations.count == 2, abs(durations[0] - durations[1]) > tolerance {
            result.note("Os vídeos têm durações diferentes.")
        }
        if result.duration <= 0 { result.duration = durations.max() ?? 0 }
        result.inspected = true
        return result
    }

    private static func readsFirstFrame(_ asset: AVAsset, track: AVAssetTrack, video: Bool) throws -> Bool {
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = video
            ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            : [AVFormatIDKey: kAudioFormatLinearPCM]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return false }
        reader.add(output)
        guard reader.startReading() else { return false }
        defer { reader.cancelReading() }
        guard let sample = output.copyNextSampleBuffer() else { return false }
        return CMSampleBufferDataIsReady(sample) && CMSampleBufferGetNumSamples(sample) > 0
    }

    func setPhotoState(id: SegmentKey, side: VideoSide, state: PhotoState) throws -> Segment {
        var copy = try JSONDecoder().decode(Segment.self, from: Data(contentsOf: SegmentFiles.receipt(id)))
        guard copy.id == id, copy.playable.contains(side) else {
            throw RecordingError.storage("O vídeo já não está na biblioteca.")
        }
        copy.exported[side] = state
        try SegmentFiles.persist(copy)
        return copy
    }
}

@MainActor
final class MediaLibrary: ObservableObject {
    @Published private(set) var segments: [Segment] = []
    @Published private(set) var busy = false
    @Published var message: String?

    func reload() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { segments = try await SegmentStore.shared.load() }
        catch { message = "Não foi possível ler a biblioteca. \(error.localizedDescription)" }
    }

    func export(_ id: SegmentKey, side: VideoSide, confirmUncertain: Bool = false) async {
        guard !busy, let current = segments.first(where: { $0.id == id }),
              current.playable.contains(side) else { return }
        switch current.exported[side] ?? .local {
        case .saved, .pending: return
        case .uncertain where !confirmUncertain: return
        default: break
        }
        busy = true
        defer { busy = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            message = "A cópia ficou na app. Autoriza a adição a Fotos ou usa Partilhar."
            return
        }
        let url = SegmentFiles.url(id, side)
        var copied = false
        do {
            try await update(id, side: side, state: .pending)
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = current.created
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                request.addResource(with: .video, fileURL: url, options: options)
            }
            copied = true
            try await update(id, side: side, state: .saved)
            message = "\(side.label) guardado em Fotos. O original continua na app."
        } catch {
            try? await update(id, side: side, state: copied ? .uncertain : .local)
            message = copied ? "Confirma em Fotos antes de repetires a exportação." :
                "Não foi possível guardar em Fotos. O original continua na app."
        }
    }

    private func update(_ id: SegmentKey, side: VideoSide, state: PhotoState) async throws {
        let segment = try await SegmentStore.shared.setPhotoState(id: id, side: side, state: state)
        if let position = segments.firstIndex(where: { $0.id == id }) { segments[position] = segment }
    }
}
