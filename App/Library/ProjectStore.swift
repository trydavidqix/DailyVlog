// Project, scene and take numbering, favorites and non-destructive trims.
// One small JSON file beside the receipts. Recordings are never renamed.
import AVFoundation
import Combine
import Foundation

@MainActor
final class ProjectStore: ObservableObject {
    static let shared = ProjectStore()

    @Published private(set) var book: ProjectBook

    private let file: URL
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(file: URL = URL.documentsDirectory.appendingPathComponent("Projects.json")) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           var stored = try? Self.decoder.decode(ProjectBook.self, from: data) {
            stored.normalize()
            book = stored
        } else {
            if FileManager.default.fileExists(atPath: file.path) {
                // Never overwrite an unreadable index. Keep it for recovery.
                let aside = file.deletingLastPathComponent()
                    .appendingPathComponent("Projects-damaged-\(UUID().uuidString).json")
                try? FileManager.default.moveItem(at: file, to: aside)
            }
            book = ProjectBook()
        }
    }

    func change(_ edit: (inout ProjectBook) -> Void) {
        var copy = book
        edit(&copy)
        guard copy != book else { return }
        book = copy
        save()
    }

    func begin(take: UUID) {
        change { $0.begin(take: take) }
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(book).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // The book is an index. The recordings stay valid without it.
        }
    }
}

/// Trims copy a range of one recording to a temporary file. Originals stay intact.
enum TrimExport {
    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Trims", isDirectory: true)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Passthrough keeps the original quality. The cut snaps to nearby sync frames.
    static func export(_ source: URL, trim: ProjectBook.Trim, name: String) async throws -> URL {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard let range = trim.clamped(to: duration) else {
            throw RecordingError.storage("O intervalo escolhido é demasiado curto.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appendingPathComponent(name).appendingPathExtension("mov")
        try? FileManager.default.removeItem(at: output)
        let bytes = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let needed = Int64(Double(bytes) * (range.end - range.start) / max(duration, 0.1)) + 50_000_000
        if let free = Conditions.freeSpace(), free < needed {
            throw RecordingError.storage("Espaço insuficiente para preparar o corte.")
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw RecordingError.storage("Este vídeo não pode ser cortado sem nova codificação.")
        }
        session.timeRange = CMTimeRange(start: CMTime(seconds: range.start, preferredTimescale: 600),
                                        end: CMTime(seconds: range.end, preferredTimescale: 600))
        session.shouldOptimizeForNetworkUse = false
        if #available(iOS 18, *) {
            try await session.export(to: output, as: .mov)
        } else {
            session.outputURL = output
            session.outputFileType = .mov
            await session.export()
            guard session.status == .completed else {
                throw session.error ?? RecordingError.storage("Não foi possível cortar o vídeo.")
            }
        }
        return output
    }
}
