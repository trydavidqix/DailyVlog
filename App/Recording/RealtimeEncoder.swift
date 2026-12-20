import AVFoundation
import VideoToolbox

/// Candidate codec pairs are admitted only when VideoToolbox actually opens
/// both hardware encoders. Long GOP modes request periodic keyframes explicitly.
enum EncoderPlan: String, Codable, CaseIterable, Sendable {
    case original, hevcPeak, hevcAVC, avcHEVC, avcPeak, lowHEVC, lowAVC
    case hevcLT, hevcLT422, hevcProxy

    var proRes: Bool { self == .hevcLT || self == .hevcLT422 || self == .hevcProxy }
    var productionLT: Bool { self == .hevcLT || self == .hevcLT422 }

    var lowLatency: Bool { self == .lowAVC || self == .lowHEVC }

    func codec(_ side: VideoSide) -> CMVideoCodecType {
        switch self {
        case .hevcProxy: return side == .horizontal ? kCMVideoCodecType_HEVC : kCMVideoCodecType_AppleProRes422Proxy
        case .hevcLT, .hevcLT422: return side == .horizontal ? kCMVideoCodecType_HEVC : kCMVideoCodecType_AppleProRes422LT
        case .hevcAVC: return side == .horizontal ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        case .avcHEVC: return side == .horizontal ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC
        case .avcPeak, .lowAVC: return kCMVideoCodecType_H264
        default: return kCMVideoCodecType_HEVC
        }
    }

    static func selected(for p: CaptureProfile) -> Self {
        if p == .mixedPro { return EncoderSurvey.load(pro: true)?.proPlan ?? .hevcLT422 }
        guard p.horizontal.resolution == .uhd && p.minimumFPS == 60 &&
                p.quality == .standard && !p.tenBit else { return .hevcPeak }
        return EncoderSurvey.load()?.choice(dual: p.vertical.resolution == .uhd) ?? .hevcPeak
    }
}

struct EncoderRun: Codable, Sendable {
    let plan: EncoderPlan
    let dual: Bool
    var solo = false
    var status = "unavailable"
    var hardware = false
    var peakHint = false
    var speedHint = false
    var framesH = 0
    var framesV = 0
    var seconds = 0.0
    var workSeconds = 0.0
    var thermal = 0
    var paced: Bool?
    var bytesH: Int64?
    var bytesV: Int64?
    var fourCounts: [Int]?
    var throughput: Double {
        guard seconds > 0 else { return 0 }
        return Double(solo ? framesH : min(framesH, framesV)) / seconds
    }
}

struct EncoderSurvey: Codable, Sendable {
    static var url: URL { URL.cachesDirectory.appendingPathComponent("AppCam-Compression.json") }
    static var capacityURL: URL { URL.cachesDirectory.appendingPathComponent("DailyVlog-Capacity.json") }
    static var proURL: URL { URL.cachesDirectory.appendingPathComponent("AppCam-Compression-Pro.json") }
    var build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    var state = "ready"
    var runs = [EncoderRun]()

    /// Only these app updates retain the same device calibration and codecs.
    /// Build 6 predates the independent ProRes LT survey.
    static func accepts(build: String, current: String, pro: Bool) -> Bool {
        guard build != current else { return true }
        switch current {
        case "7": return build == "6" && !pro
        case "8", "9":
            return (build == "6" && !pro) || build == "7" || (current == "9" && build == "8")
        default: return false
        }
    }

    static func load(pro: Bool = false) -> Self? {
        guard let data = try? Data(contentsOf: pro ? proURL : url),
              let report = try? JSONDecoder().decode(Self.self, from: data),
              report.state == "done", let build = report.build,
              let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              accepts(build: build, current: current, pro: pro) else { return nil }
        return report
    }

    /// The optional LT mode must pass both throughput and real-time pacing.
    /// No unseen load is inferred from this short capacity check.
    var proPlan: EncoderPlan? {
        let good = runs.filter { $0.plan.productionLT && !$0.dual && !$0.solo && $0.hardware &&
            $0.status == "complete" && $0.framesH == 120 && $0.framesV == 120 && $0.thermal < 2 }
        return good.filter { run in
            run.paced == false && run.throughput >= 66 && good.contains {
                $0.paced == true && $0.plan == run.plan && $0.seconds <= 2.08
            }
        }.max { $0.throughput < $1.throughput }?.plan
    }

    var overloaded: Set<String> {
        var labels = Set<String>()
        for dual in [false, true] {
            let comparable = runs.filter { !$0.plan.proRes && !$0.solo && $0.dual == dual && $0.hardware &&
                $0.status == "complete" && $0.thermal < 2 && $0.framesH == $0.framesV }
            if comparable.count >= 2 && choice(dual: dual) == nil {
                labels.insert(CaptureProfile(.uhd, 60, dual ? .uhd : .hd, 60).label)
            }
        }
        return labels
    }

    func choice(dual: Bool) -> EncoderPlan? {
        let eligible = runs.filter { !$0.plan.proRes && !$0.solo && $0.dual == dual && $0.hardware && $0.status == "complete" &&
            $0.thermal < 2 && $0.framesH == $0.framesV && $0.throughput >= 60 }
        guard let fastest = eligible.max(by: { $0.throughput < $1.throughput }) else { return nil }
        // Keep HEVC on the main file and a normal GOP when performance is similar.
        for preferred in [EncoderPlan.hevcPeak, .hevcAVC, .original] {
            if let run = eligible.first(where: { $0.plan == preferred }), run.throughput >= fastest.throughput * 0.94 {
                return preferred
            }
        }
        return fastest.plan
    }
}

/// Encodes exactly one side. Each serial encoder queue calls VideoToolbox
/// independently. Pixel buffers are immutable once admitted and live until
/// encode returns. VideoToolbox retains any surfaces it still needs.
final class RealtimeEncoder {
    static let maxPending = 8
    private let session: VTCompressionSession
    private let worker: DispatchQueue
    private let step: CMTime
    let pool: CVPixelBufferPool
    let speedHint: Bool
    let peakHint: Bool
    let plan: EncoderPlan
    let pixelType: OSType
    private let forceInterval: Int
    private var submitted = 0
    let hardwareConfirmed: Bool

    static func preferred(_ profile: CaptureProfile) -> Bool {
        profile.fps == 60 && profile.isUHD && !profile.tenBit
    }

    /// ProRes needs the hardware ProRes engine of an iPhone Pro. iOS has no
    /// software fallback. Opens one 4K HQ session once and caches the answer.
    static let hardwareProRes: Bool = {
        #if targetEnvironment(simulator)
        return false
        #else
        guard #available(iOS 17.4, *) else { return false }
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true]
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: 3840, height: 2160,
            codecType: kCMVideoCodecType_AppleProRes422HQ, encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
            compressionSessionOut: &session)
        guard status == noErr, let session else { return false }
        defer { VTCompressionSessionInvalidate(session) }
        return VTCompressionSessionPrepareToEncodeFrames(session) == noErr
        #endif
    }()

    /// Use the same dimensions, pixel layout, codec and rate for preflight
    /// and for the live compression sessions. No software fallback on device.
    init(_ profile: CaptureProfile, side: VideoSide, direct: Bool, strategy: EncoderPlan? = nil) throws {
        let size = side.size(for: profile)
        let mode = profile[side]
        let calibrated = direct && Self.preferred(profile)
        let plan = strategy ?? (calibrated ? EncoderPlan.selected(for: profile) : .original)
        self.plan = plan
        forceInterval = plan.lowLatency ? mode.fps * 2 : 0
        let writerCodec = MovieChannel.codec(profile, side: side)
        let codec: CMVideoCodecType
        if calibrated {
            codec = plan.codec(side)
        } else {
            switch writerCodec {
            case .proRes422HQ: codec = kCMVideoCodecType_AppleProRes422HQ
            case .proRes422LT: codec = kCMVideoCodecType_AppleProRes422LT
            case .hevc: codec = kCMVideoCodecType_HEVC
            default: codec = kCMVideoCodecType_H264
            }
        }
        let isLT = codec == kCMVideoCodecType_AppleProRes422LT || codec == kCMVideoCodecType_AppleProRes422Proxy
        let isProRes = isLT || codec == kCMVideoCodecType_AppleProRes422HQ
        pixelType = isLT && plan == .hevcLT422 ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange :
            MovieChannel.pixelType(for: profile)
        worker = DispatchQueue(label: "appcam.video." + side.rawValue, qos: .userInitiated)
        step = CMTime(value: 1, timescale: CMTimeScale(mode.fps))
        let attributes: [String: Any] = [
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferPixelFormatTypeKey as String: pixelType,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        let unavailable = RecordingError.capacity("O codificador \(side.ratio) não aceitou o perfil.")
        var surfaces: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &surfaces) == kCVReturnSuccess,
              let surfaces else { throw unavailable }
        pool = surfaces
        var spec = [String: Any]()
        #if !targetEnvironment(simulator)
        guard #available(iOS 17.4, *) else { throw unavailable }
        spec[kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String] = true
        #endif
        if plan.lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl as String] = true }
        var candidate: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault,
            width: Int32(size.width), height: Int32(size.height), codecType: codec,
            encoderSpecification: spec as CFDictionary, imageBufferAttributes: attributes as CFDictionary,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &candidate)
        guard status == noErr, let candidate else { throw unavailable }
        var keep = false
        defer { if !keep { VTCompressionSessionInvalidate(candidate) } }
        var settings: [String: Any] = [
            kVTCompressionPropertyKey_RealTime as String: true,
            kVTCompressionPropertyKey_ExpectedFrameRate as String: mode.fps,
            kVTCompressionPropertyKey_AverageBitRate as String: mode.bitRate(profile.quality),
            kVTCompressionPropertyKey_AllowFrameReordering as String: false,
            kVTCompressionPropertyKey_MaxKeyFrameInterval as String: mode.fps * 2
        ]
        if plan.lowLatency {
            settings.removeValue(forKey: kVTCompressionPropertyKey_MaxKeyFrameInterval as String)
        }
        if profile.tenBit { settings[kVTCompressionPropertyKey_ProfileLevel as String] = kVTProfileLevel_HEVC_Main10_AutoLevel }
        if isProRes {
            // ProRes is intra-frame, with its own variable rate. AVC/HEVC
            // inter-frame keys and the user's HEVC bitrate don't apply.
            _ = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
            _ = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: mode.fps as CFNumber)
        } else {
            guard VTSessionSetProperties(candidate, propertyDictionary: settings as CFDictionary) == noErr else {
                throw unavailable
            }
        }
        if #available(iOS 18.0, *), direct && plan != .original {
            peakHint = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_MaximumRealTimeFrameRate,
                                            value: mode.fps as CFNumber) == noErr
        } else { peakHint = false }
        // Optional hints must not make an otherwise valid codec unavailable.
        speedHint = direct && VTSessionSetProperty(candidate,
            key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue) == noErr
        if direct {
            if !isProRes {
                _ = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 3 as CFNumber)
            }
            // Apple Log keeps the attachments of its source buffers.
            if !profile.log {
                let hdr = profile.hdr
                _ = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_ColorPrimaries,
                    value: hdr ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2)
                _ = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_TransferFunction,
                    value: hdr ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_ITU_R_709_2)
                _ = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_YCbCrMatrix,
                    value: hdr ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : kCVImageBufferYCbCrMatrix_ITU_R_709_2)
            }
        }
        guard VTCompressionSessionPrepareToEncodeFrames(candidate) == noErr else { throw unavailable }
        #if targetEnvironment(simulator)
        hardwareConfirmed = false
        #else
        // VTSessionCopyProperty returns a retained object through a void pointer.
        var value: Unmanaged<CFTypeRef>?
        let read = VTSessionCopyProperty(candidate, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                                         allocator: kCFAllocatorDefault, valueOut: &value)
        hardwareConfirmed = read == noErr && (value?.takeRetainedValue() as? Bool) == true
        #endif
        if (plan.proRes || isProRes) && !hardwareConfirmed { throw unavailable }
        session = candidate
        keep = true
    }

    deinit { VTCompressionSessionInvalidate(session) }

    /// A frame must produce one compressed sample with its original PTS.
    /// The caller serializes the pair and never writes an orphaned P-frame.
    func encode(_ image: CVPixelBuffer, pts: CMTime, completion: @escaping (CMSampleBuffer?) -> Void) {
        worker.async { [self] in
            let force = forceInterval > 0 && submitted % forceInterval == 0
            submitted += 1
            let options = force ? [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary : nil
            var flags = VTEncodeInfoFlags()
            let status = VTCompressionSessionEncodeFrame(session, imageBuffer: image,
                presentationTimeStamp: pts, duration: step, frameProperties: options, infoFlagsOut: &flags) {
                status, flags, sample in
                guard status == noErr, !flags.contains(.frameDropped), let sample,
                      CMSampleBufferDataIsReady(sample), CMSampleBufferGetNumSamples(sample) == 1,
                      CMSampleBufferGetPresentationTimeStamp(sample) == pts else {
                    completion(nil)
                    return
                }
                completion(sample)
            }
            if status != noErr { completion(nil) }
        }
    }

    /// Request a bounded watermark while encoding or all remaining frames
    /// at the stop barrier. Never wait on the camera or audio queue.
    func flush(through watermark: CMTime = .invalid) {
        worker.async { [self] in
            _ = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: watermark)
        }
    }
}
