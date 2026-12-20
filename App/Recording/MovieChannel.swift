// Adapted from HorizonCamera MovieRecorder.swift (ce39bdee44) and
// DualCam-Studio AssetWriterChannel.swift (bcea728349). MIT, see ThirdPartyNotices.txt.
import AVFoundation
import Darwin
import CoreVideo
import CoreImage
import VideoToolbox

enum RecordingError: LocalizedError {
    case capacity(String), audio(String), storage(String), camera(String), interruption(String)

    var errorDescription: String? {
        switch self {
        case .capacity(let s), .audio(let s), .storage(let s), .camera(let s), .interruption(let s):
            return s
        }
    }

    var allowsLowerProfile: Bool {
        if case .capacity = self { return true }
        return false
    }
}

/// One independent MOV. Only the frame queue touches this object until finishWriting.
final class MovieChannel: RecordingSink {
    let side: VideoSide
    let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor?
    let encoder: RealtimeEncoder?
    private(set) var videoCount = 0
    private(set) var audioCount = 0
    private var closing = false

    static func codec(_ profile: CaptureProfile, side: VideoSide) -> AVVideoCodecType {
        if profile.dualLT || (profile == .mixedPro && side == .vertical) { return .proRes422LT }
        if profile.quality == .proResHQ { return .proRes422HQ }
        return profile.tenBit || RealtimeEncoder.preferred(profile) || profile[side].resolution == .uhd ? .hevc : .h264
    }

    static func settings(_ profile: CaptureProfile, side: VideoSide) -> [String: Any] {
        let size = side.size(for: profile)
        let mode = profile[side]
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: mode.bitRate(profile.quality),
            AVVideoExpectedSourceFrameRateKey: mode.fps,
            AVVideoMaxKeyFrameIntervalKey: mode.fps * 2,
            AVVideoAllowFrameReorderingKey: false
        ]
        if profile.tenBit {
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel
        }
        var result: [String: Any] = [
            AVVideoCodecKey: codec(profile, side: side),
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: compression
        ]
        // ProRes is intra-frame with its own rate: HEVC keys don't apply.
        if codec(profile, side: side) != .hevc && codec(profile, side: side) != .h264 {
            result.removeValue(forKey: AVVideoCompressionPropertiesKey)
        }
        // Log inherits the original 10-bit Apple Log/BT.2020 attachments.
        if profile.hdr {
            result[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ]
        } else if !profile.log {
            result[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        }
        return result
    }

    static func pixelType(for profile: CaptureProfile) -> OSType {
        profile.tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    /// Probe both encoders concurrently, then free them before creating AVAssetWriters.
    /// iOS lacks AVVideoEncoderSpecificationKey. A probe cannot guarantee sustained FPS.
    static func canPrepareEncoders(_ profile: CaptureProfile) -> Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        guard #available(iOS 17.4, *) else { return !profile.tenBit && !profile.isUHD }
        do {
            let pair = try VideoSide.allCases.map {
                try RealtimeEncoder(profile, side: $0, direct: RealtimeEncoder.preferred(profile))
            }
            return withExtendedLifetime(pair) { pair.count == 2 }
        } catch { return false }
        #endif
    }

    init(url: URL, side: VideoSide, profile: CaptureProfile, microphone: MicrophoneFormat,
         planar: Bool = false, compressed: Bool = false) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw RecordingError.storage("O ficheiro de destino já existe.")
        }
        self.url = url
        self.side = side
        encoder = compressed ? try RealtimeEncoder(profile, side: side, direct: true) : nil
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        self.writer = writer
        let output = Self.settings(profile, side: side)
        guard compressed || writer.canApply(outputSettings: output, forMediaType: .video) else {
            throw RecordingError.capacity("O formato \(side.ratio) não é suportado pelo gravador.")
        }
        let audioOutput = microphone.settings
        guard writer.canApply(outputSettings: audioOutput, forMediaType: .audio) else {
            throw RecordingError.audio("Não é possível preservar o PCM deste microfone. Escolhe outra entrada.")
        }
        // QuickTime accepts compressed video samples without a second encode.
        video = AVAssetWriterInput(mediaType: .video, outputSettings: compressed ? nil : output)
        video.expectsMediaDataInRealTime = true
        // Exact size on both axes, including 1080. No automatic 16-pixel rounding.
        video.mediaTimeScale = 60_000
        let size = side.size(for: profile)
        adaptor = compressed ? nil : AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: planar ? Self.pixelType(for: profile) : kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ])
        audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioOutput, sourceFormatHint: microphone.source)
        audio.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw RecordingError.capacity("Entrada de vídeo recusada.") }
        writer.add(video)
        guard writer.canAdd(audio) else { throw RecordingError.audio("Entrada de áudio recusada.") }
        writer.add(audio)
        writer.movieTimeScale = 60_000
        writer.shouldOptimizeForNetworkUse = false
        // Leave recoverable fragments on disk if the app or the camera is interrupted.
        writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
    }

    func accepts(_ image: CVPixelBuffer, profile: CaptureProfile) -> Bool {
        CVPixelBufferGetPixelFormatType(image) == (encoder?.pixelType ?? Self.pixelType(for: profile))
    }

    private func failure(_ text: String, audio: Bool = false) -> RecordingError {
        if let underlying = writer.error as NSError?,
           (underlying.domain == AVFoundationErrorDomain && underlying.code == AVError.Code.diskFull.rawValue) ||
            (underlying.domain == NSCocoaErrorDomain && underlying.code == NSFileWriteOutOfSpaceError) ||
            (underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOSPC)) {
            return .storage("O armazenamento ficou cheio.")
        }
        let message = "\(side.ratio) · \(text)"
        return audio ? .audio(message) : .capacity(message)
    }

    func prepareWriting() throws {
        guard writer.status == .unknown, writer.startWriting() else {
            throw failure("Não foi possível iniciar o codificador.")
        }
    }

    func start(at time: CMTime) throws {
        if writer.status == .unknown { try prepareWriting() }
        guard writer.status == .writing else { throw failure("O gravador não está preparado.") }
        writer.startSession(atSourceTime: time)
        // The adaptor's pool is not available before startSession.
        guard writer.status == .writing else { throw failure("O codificador parou no arranque.") }
    }

    func ready(_ type: AVMediaType) throws -> Bool {
        guard !closing, writer.status == .writing else { throw failure("O gravador deixou de aceitar dados.") }
        return (type == .video ? video : audio).isReadyForMoreMediaData
    }

    func readyForVideo() throws -> Bool { try ready(.video) }
    func readyForAudio() throws -> Bool { try ready(.audio) }

    func reserve() throws -> CVPixelBuffer? {
        if encoder == nil {
            guard try ready(.video) else { return nil }
        }
        return try reserveForLive()
    }

    /// The live path can render while the writer is transiently busy. The
    /// recorder checks readiness for the entire pair just before appending.
    func reserveForLive() throws -> CVPixelBuffer? {
        guard !closing, writer.status == .writing else { throw failure("O gravador deixou de aceitar imagens.") }
        guard let pool = encoder?.pool ?? adaptor?.pixelBufferPool else { throw failure("Sem memória de vídeo disponível.") }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool,
            [kCVPixelBufferPoolAllocationThresholdKey as String: encoder == nil ? 5 : RealtimeEncoder.maxPending + 1] as CFDictionary, &buffer)
        if status == kCVReturnWouldExceedAllocationThreshold { return nil }
        guard status == kCVReturnSuccess, let buffer else { throw failure("Falhou a reserva de imagem.") }
        return buffer
    }

    func append(_ buffer: CVPixelBuffer, at time: CMTime) throws {
        guard let adaptor, adaptor.append(buffer, withPresentationTime: time) else {
            throw failure("O codificador recusou uma imagem.")
        }
        videoCount += 1
    }

    func appendCompressed(_ sample: CMSampleBuffer) throws {
        guard encoder != nil, video.append(sample) else {
            throw failure("O ficheiro recusou uma imagem já comprimida.")
        }
        videoCount += 1
    }

    func appendAudio(_ packet: CMSampleBuffer) throws {
        guard audio.append(packet) else { throw failure("O gravador recusou o som.", audio: true) }
        audioCount += 1
    }

    func finish(at end: CMTime?, completion: @escaping (RecordingError?) -> Void) {
        precondition(!closing)
        closing = true
        guard writer.status == .writing, videoCount > 0 else {
            cancelIfEmpty()
            completion(failure("Não há imagens suficientes para finalizar o vídeo."))
            return
        }
        if let end, end.isNumeric { writer.endSession(atSourceTime: end) }
        video.markAsFinished()
        audio.markAsFinished()
        writer.finishWriting { [self] in
            completion(writer.status == .completed ? nil : failure("Falha ao fechar o vídeo."))
        }
    }

    /// Retain failed non-empty files for recovery. Never touch the other channel.
    func cancelIfEmpty() {
        guard videoCount == 0 else { return }
        if writer.status == .writing { writer.cancelWriting() }
        if writer.status != .completed { try? FileManager.default.removeItem(at: url) }
    }
}
