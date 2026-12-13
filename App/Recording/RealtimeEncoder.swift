import AVFoundation
import VideoToolbox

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
    let hardwareConfirmed: Bool

    static func preferred(_ profile: CaptureProfile) -> Bool {
        profile.fps == 60 && profile.isUHD && !profile.log
    }

    /// Use the same dimensions, pixel layout, codec and rate for preflight
    /// and for the live compression sessions. No software fallback on device.
    init(_ profile: CaptureProfile, side: VideoSide, direct: Bool) throws {
        let size = side.size(for: profile)
        let mode = profile[side]
        let codec = MovieChannel.codec(profile, side: side) == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        worker = DispatchQueue(label: "appcam.video." + side.rawValue, qos: .userInitiated)
        step = CMTime(value: 1, timescale: CMTimeScale(mode.fps))
        let attributes: [String: Any] = [
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferPixelFormatTypeKey as String: MovieChannel.pixelType(for: profile),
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
        if profile.log { settings[kVTCompressionPropertyKey_ProfileLevel as String] = kVTProfileLevel_HEVC_Main10_AutoLevel }
        guard VTSessionSetProperties(candidate, propertyDictionary: settings as CFDictionary) == noErr else {
            throw unavailable
        }
        // Keep the 60 FPS path responsive without requesting an infinite GOP.
        // Optional hints must not make an otherwise valid codec unavailable.
        speedHint = direct && VTSessionSetProperty(candidate,
            key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue) == noErr
        if direct {
            _ = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 3 as CFNumber)
            _ = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_ColorPrimaries,
                                     value: kCVImageBufferColorPrimaries_ITU_R_709_2)
            _ = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_TransferFunction,
                                     value: kCVImageBufferTransferFunction_ITU_R_709_2)
            _ = VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_YCbCrMatrix,
                                     value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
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
        session = candidate
        keep = true
    }

    deinit { VTCompressionSessionInvalidate(session) }

    /// A frame must produce one compressed sample with its original PTS.
    /// The caller serializes the pair and never writes an orphaned P-frame.
    func encode(_ image: CVPixelBuffer, pts: CMTime, completion: @escaping (CMSampleBuffer?) -> Void) {
        worker.async { [self] in
            var flags = VTEncodeInfoFlags()
            let status = VTCompressionSessionEncodeFrame(session, imageBuffer: image,
                presentationTimeStamp: pts, duration: step, frameProperties: nil, infoFlagsOut: &flags) {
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
