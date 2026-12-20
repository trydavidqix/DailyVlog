// Project, scene and take numbering, favorites and non-destructive trims.
// One small JSON file beside the receipts. Recordings are never renamed.
import AVFoundation
import Combine
import Foundation

@MainActor
final class ProjectStore: ObservableObject {
    static let shared = ProjectStore()

    @Published private(set) var book = ProjectBook()
    @Published private(set) var warning: String?
    private(set) var readBlocked = false

    private let file: URL
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(file: URL = URL.documentsDirectory.appendingPathComponent("Projects.json")) {
        self.file = file
        readIndex()
    }

    func retryRead() {
        if readBlocked { readIndex() }
    }

    private func readIndex() {
        do {
            let data: Data
            do { data = try Data(contentsOf: file) }
            catch CocoaError.fileReadNoSuchFile {
                readBlocked = false
                warning = nil
                return
            }
            do {
                var stored = try Self.decoder.decode(ProjectBook.self, from: data)
                stored.normalize()
                book = stored
                warning = nil
            } catch is DecodingError {
                let aside = file.deletingLastPathComponent()
                    .appendingPathComponent("Projects-damaged-\(UUID().uuidString).json")
                try FileManager.default.moveItem(at: file, to: aside)
                warning = "Índice inválido preservado para recuperação. Novo índice de projetos."
            }
            readBlocked = false
        } catch {
            // Never replace a locked index or an index we failed to isolate.
            readBlocked = true
            warning = "Projetos inacessíveis. Alterações suspensas. Os vídeos ficam na app."
        }
    }

    func change(_ edit: (inout ProjectBook) -> Void) {
        guard !readBlocked else { return }
        var copy = book
        edit(&copy)
        guard copy != book else { return }
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(copy).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            book = copy
            warning = nil
        } catch {
            warning = "Alteração do projeto não guardada. Verifica o espaço e tenta novamente."
        }
    }

    func begin(take: UUID) {
        change { $0.begin(take: take) }
    }
}

/// Trims copy a range of one recording to a temporary file. Originals stay intact.
enum TrimExport {
    static func folder(_ review: UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Trims", isDirectory: true)
            .appendingPathComponent(review.uuidString, isDirectory: true)
    }

    static func clear(_ review: UUID) {
        try? FileManager.default.removeItem(at: folder(review))
    }

    /// Passthrough keeps the original quality. The cut snaps to nearby sync frames.
    static func export(_ source: URL, trim: ProjectBook.Trim, name: String, review: UUID) async throws -> URL {
        let folder = TrimExport.folder(review)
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
        try await VerifiedAudioExport.writeCopy(session, to: output)
        return output
    }
}

/// Combines the two framings of a two-camera take into one movie: one framing
/// fills the frame and the other sits in a corner window. Originals stay intact.
enum CombineExport {
    enum Layout: String, CaseIterable, Identifiable {
        case horizontalMain, verticalMain
        var id: String { rawValue }
        var title: String {
            self == .horizontalMain ? "Horizontal com o vertical em janela" : "Vertical com o horizontal em janela"
        }
    }

    static func export(horizontal: URL, vertical: URL, trim: ProjectBook.Trim?, layout: Layout,
                       name: String, review: UUID) async throws -> URL {
        let folder = TrimExport.folder(review)
        let failure = RecordingError.storage("Não foi possível combinar os dois vídeos.")
        let h = AVURLAsset(url: horizontal), v = AVURLAsset(url: vertical)
        guard let hTrack = try await h.loadTracks(withMediaType: .video).first,
              let vTrack = try await v.loadTracks(withMediaType: .video).first else { throw failure }
        // Video ranges, not asset durations: the soundtrack can outlast the last image.
        let total = CMTimeMinimum(try await hTrack.load(.timeRange).end, try await vTrack.load(.timeRange).end)
        guard total.isNumeric, total.seconds > 0.1 else { throw failure }
        var range = CMTimeRange(start: .zero, duration: total)
        if let trim {
            guard let cut = trim.clamped(to: total.seconds) else {
                throw RecordingError.storage("O intervalo escolhido é demasiado curto.")
            }
            range = CMTimeRange(start: CMTime(seconds: cut.start, preferredTimescale: 600),
                                end: CMTime(seconds: cut.end, preferredTimescale: 600))
        }
        let composition = AVMutableComposition()
        guard let hTarget = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let vTarget = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw failure }
        try hTarget.insertTimeRange(range, of: hTrack, at: .zero)
        try vTarget.insertTimeRange(range, of: vTrack, at: .zero)
        // Both files carry the same microphone. Use one soundtrack.
        guard let sound = try await h.loadTracks(withMediaType: .audio).first,
              let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RecordingError.audio("Não foi possível incluir o som do vídeo horizontal.")
        }
        try target.insertTimeRange(range, of: sound, at: .zero)
        let hSize = try await hTrack.load(.naturalSize), vSize = try await vTrack.load(.naturalSize)
        let rate = try await hTrack.load(.nominalFrameRate)
        let main = layout == .horizontalMain ? hTarget : vTarget
        let inset = layout == .horizontalMain ? vTarget : hTarget
        let mainSize = layout == .horizontalMain ? hSize : vSize
        let insetSize = layout == .horizontalMain ? vSize : hSize
        let plan = CombineLayout(main: Size2(Double(mainSize.width), Double(mainSize.height)),
                                 inset: Size2(Double(insetSize.width), Double(insetSize.height)))
        guard let window = plan.window else { throw failure }

        let top = AVMutableVideoCompositionLayerInstruction(assetTrack: inset)
        top.setTransform(CGAffineTransform(a: window.scale, b: 0, c: 0, d: window.scale,
                                           tx: window.origin.x, ty: window.origin.y), at: .zero)
        let bottom = AVMutableVideoCompositionLayerInstruction(assetTrack: main)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: range.duration)
        instruction.layerInstructions = [top, bottom]
        let video = AVMutableVideoComposition()
        video.renderSize = CGSize(width: plan.render.width, height: plan.render.height)
        let fps = rate.isFinite && rate >= 1 ? Int32(rate.rounded()) : 30
        video.frameDuration = CMTime(value: 1, timescale: fps)
        video.instructions = [instruction]

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appendingPathComponent(name).appendingPathExtension("mov")
        try? FileManager.default.removeItem(at: output)
        let bytes = [horizontal, vertical].compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
            .reduce(Int64(0)) { $0 + Int64($1) }
        let share = range.duration.seconds / max(total.seconds, 0.1)
        if let free = Conditions.freeSpace(), free < Int64(Double(bytes) * share) + 100_000_000 {
            throw RecordingError.storage("Espaço insuficiente para combinar os vídeos.")
        }
        let presets = AVAssetExportSession.exportPresets(compatibleWith: composition)
        let preset = presets.contains(AVAssetExportPresetHEVCHighestQuality) ?
            AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: composition, presetName: preset) else { throw failure }
        session.videoComposition = video
        if #available(iOS 18, *) {
            try await session.export(to: output, as: .mov)
        } else {
            session.outputURL = output
            session.outputFileType = .mov
            await session.export()
            guard session.status == .completed else { throw session.error ?? failure }
        }
        return output
    }
}
