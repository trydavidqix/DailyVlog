// Adapted from HorizonCamera · Eabusham2 · MIT · ce39bdee44. See ThirdPartyNotices.txt.
import Foundation
import CoreImage
import Metal
import CoreVideo
import CoreMedia
import ImageIO

struct PreviewFrame {
    let horizontal: CIImage
    let vertical: CIImage
    let framing: Framing
    var secondaryFraming: Framing?
    func geometry(_ side: VideoSide) -> Framing {
        side == .vertical ? (secondaryFraming ?? framing) : framing
    }
    var enlarged: VideoSide? {
        if framing.horizontal.upscales { return .horizontal }
        return geometry(.vertical).vertical.upscales ? .vertical : nil
    }

    subscript(side: VideoSide) -> CIImage { side == .horizontal ? horizontal : vertical }
}

/// Holds only ONE latest frame. Slow UI consumers cannot accumulate camera buffers.
final class PreviewFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var value: PreviewFrame?
    func publish(_ frame: PreviewFrame?) { lock.lock(); value = frame; lock.unlock() }
    func snapshot() -> PreviewFrame? { lock.lock(); defer { lock.unlock() }; return value }
}
final class ImageRenderer: @unchecked Sendable {
    let device: MTLDevice
    let planes: PlaneRenderer?
    let context: CIContext
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let videoColorSpace = CGColorSpace(name: CGColorSpace.itur_709)!
    init?() {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.device = device
        planes = PlaneRenderer(device)
        context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false,
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
    }
    func transform(_ image: CIImage, plan: CropPlan) -> CIImage {
        let c = cos(plan.angle), s = sin(plan.angle), z = plan.scale
        let transform = CGAffineTransform(a: z*c, b: z*s, c: -z*s, d: z*c,
            tx: plan.output.width/2-z*(c*plan.center.x-s*plan.center.y),
            ty: plan.output.height/2-z*(s*plan.center.x+c*plan.center.y))
        // Extend edge texels only for the resampling filter footprint. Geometry
        // still constrains the entire output to the real sensor image.
        return image.clampedToExtent().transformed(by: transform).cropped(to: CGRect(x: 0, y: 0,
            width: plan.output.width, height: plan.output.height))
    }
    func renderVideo(_ image: CIImage, into buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer,kCVImageBufferColorPrimariesKey,kCVImageBufferColorPrimaries_ITU_R_709_2,.shouldPropagate)
        CVBufferSetAttachment(buffer,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_ITU_R_709_2,.shouldPropagate)
        CVBufferSetAttachment(buffer,kCVImageBufferYCbCrMatrixKey,kCVImageBufferYCbCrMatrix_ITU_R_709_2,.shouldPropagate)
        context.render(image,to:buffer,bounds:image.extent,colorSpace:videoColorSpace)
    }

    /// Keep a lazy CI graph rooted in one sample. Both the viewfinders and
    /// the encoder inputs use these two images, including the same rotation.
    func compose(_ image: CIImage, rotation: SensorRotation, profile: CaptureProfile) throws -> PreviewFrame {
        let orientation: CGImagePropertyOrientation
        switch rotation {
        case .up: orientation = .up
        case .right: orientation = .right
        case .down: orientation = .down
        case .left: orientation = .left
        }
        let source = image.oriented(orientation)
        let normalized = source.transformed(by: CGAffineTransform(
            translationX: -source.extent.minX, y: -source.extent.minY
        ))
        let framing = try Framing(sensor: Size2(image.extent.width, image.extent.height),
                                  rotation: rotation, profile: profile)
        return PreviewFrame(horizontal: transform(normalized, plan: framing.horizontal),
                            vertical: transform(normalized, plan: framing.vertical),
                            framing: framing)
    }
}

struct SensorFrame {
    let pixel: CVPixelBuffer
    let pts: CMTime
    let rotation: SensorRotation
    var size: Size2 { Size2(Double(CVPixelBufferGetWidth(pixel)), Double(CVPixelBufferGetHeight(pixel))) }
}

struct SensorPair {
    let first: SensorFrame
    let second: SensorFrame?
    subscript(side: VideoSide) -> SensorFrame { side == .vertical ? (second ?? first) : first }
}

extension ImageRenderer {
    func preview(_ pair: SensorPair, profile: CaptureProfile) throws -> PreviewFrame {
        let a = try compose(CIImage(cvPixelBuffer: pair.first.pixel), rotation: pair.first.rotation, profile: profile)
        guard let other = pair.second else { return a }
        let b = try compose(CIImage(cvPixelBuffer: other.pixel), rotation: other.rotation, profile: profile)
        return PreviewFrame(horizontal: a.horizontal, vertical: b.vertical, framing: a.framing,
                            secondaryFraming: b.framing)
    }
}

/// One compiled compute pipeline. Crop and quarter-turn directly in the two Y′CbCr
/// planes. No 4K BGRA intermediates, CPU copies or display overlays reach a writer.
final class PlaneRenderer {
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let cache: CVMetalTextureCache

    // Compiled once, including on Apple systems without the offline Metal toolchain.
    private static let kernel = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void cropPlane(texture2d<float, access::sample> src [[texture(0)]],
                          texture2d<float, access::write> dst [[texture(1)]],
                          constant uint4 &flags [[buffer(0)]],
                          uint2 p [[thread_position_in_grid]]) {
        const float2 outSize = float2(dst.get_width(), dst.get_height());
        if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
        // For 4:2:2 chroma convert the source extent to square-pixel geometry
        // before mapping to the 4:2:0 output. Normalized sampling averages rows.
        const float2 input = float2(src.get_width(), float(src.get_height()) * (flags.w == 2 ? 0.5f : 1.0f));
        const float2 oriented = (flags.x & 1) != 0 ? input.yx : input;
        const float2 display = flags.w == 4 ? outSize * float2(1.0f, 0.5f) : outSize;
        const float2 ratios = oriented / display;
        const float2 uv = ((float2(p) + 0.5f) / outSize - 0.5f) * display
                        * min(ratios.x, ratios.y) / oriented + 0.5f;
        float2 t = uv;
        if (flags.x == 1) t = float2(uv.y, 1.0f - uv.x);
        else if (flags.x == 2) t = 1.0f - uv;
        else if (flags.x == 3) t = float2(1.0f - uv.y, uv.x);
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 v;
        if (flags.w == 2) {
            // Average adjacent source rows explicitly. A single bilinear lookup
            // can quantize the half-row position on a hardware sampler.
            const float2 halfRow = float2(0.0f, 0.5f / float(src.get_height()));
            v = (src.sample(linearSampler, t - halfRow) + src.sample(linearSampler, t + halfRow)) * 0.5f;
        } else {
            v = src.sample(linearSampler, t);
        }
        if (flags.y != 0) {
            v = flags.z == 0 ? (v * 219.0f + 16.0f) / 255.0f
                             : ((v - 128.0f / 255.0f) * 224.0f + 128.0f) / 255.0f;
        }
        // P010 stores ten significant bits in the high bits of each 16-bit word.
        if (flags.w >= 3) v = round(v * 1020.0f) * (64.0f / 65535.0f);
        else if (flags.w != 0) v = round(v * (65535.0f / 64.0f)) * (64.0f / 65535.0f);
        dst.write(v, p);
    }
    """

    init?(_ device: MTLDevice) {
        var pool: CVMetalTextureCache?
        guard let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.kernel, options: nil),
              let kernel = library.makeFunction(name: "cropPlane"),
              let pipeline = try? device.makeComputePipelineState(function: kernel),
              CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device,
                  [kCVMetalTextureUsage as String: MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue] as CFDictionary, &pool) == kCVReturnSuccess,
              let pool else { return nil }
        self.queue = queue
        self.pipeline = pipeline
        self.cache = pool
    }

    func flush() { CVMetalTextureCacheFlush(cache, 0) }

    private func texture(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat,
                         keep: inout [CVMetalTexture]) throws -> MTLTexture {
        var wrapper: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, buffer, nil,
            format, CVPixelBufferGetWidthOfPlane(buffer, plane), CVPixelBufferGetHeightOfPlane(buffer, plane),
            plane, &wrapper)
        guard status == kCVReturnSuccess, let wrapper, let texture = CVMetalTextureGetTexture(wrapper) else {
            throw RecordingError.capacity("Metal não conseguiu ligar os planos de vídeo.")
        }
        keep.append(wrapper)
        return texture
    }

    static func hasLog(_ source: CVPixelBuffer) -> Bool {
        guard #available(iOS 17.2, *),
              [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange]
                .contains(CVPixelBufferGetPixelFormatType(source)),
              let tag = CVBufferCopyAttachment(source, kCVImageBufferLogTransferFunctionKey, nil) else { return false }
        return CFEqual(tag, kCVImageBufferLogTransferFunction_AppleLog)
    }

    static func tag(_ destination: CVPixelBuffer, like source: CVPixelBuffer, log: Bool) throws {
        CVBufferRemoveAllAttachments(destination)
        let keys = [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey]
        for key in keys {
            if let value = CVBufferCopyAttachment(source, key, nil) {
                CVBufferSetAttachment(destination, key, value, .shouldPropagate)
            }
        }
        if log {
            guard #available(iOS 17.2, *), hasLog(source) else {
                throw RecordingError.camera("O sensor não confirmou a curva Apple Log de 10 bits.")
            }
            CVBufferSetAttachment(destination, kCVImageBufferLogTransferFunctionKey,
                                  kCVImageBufferLogTransferFunction_AppleLog, .shouldPropagate)
        }
    }

    /// Retain the source IOSurfaces and CVMetalTexture wrappers until GPU completion.
    /// The caller bounds in-flight frames and commits completed buffers in PTS order.
    func submit(_ work: [(SensorFrame, CVPixelBuffer)], log: Bool,
                completion: @escaping (Bool) -> Void) throws {
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw RecordingError.capacity("Sem capacidade para processar o vídeo em Metal.")
        }
        encoder.setComputePipelineState(pipeline)
        var keep: [CVMetalTexture] = []
        do {
            for (frame, output) in work {
                let input = frame.pixel
                let full = CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                let output422 = !log && CVPixelBufferGetPixelFormatType(output) == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
                let chroma422 = log && CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
                let expected = log ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                guard CVPixelBufferGetPlaneCount(input) == 2, CVPixelBufferGetPlaneCount(output) == 2,
                      CVPixelBufferGetPixelFormatType(output) == expected || output422,
                      CVPixelBufferGetPixelFormatType(input) == expected || chroma422 || (full && !log) else {
                    throw RecordingError.camera("A câmara mudou o formato de cor.")
                }
                try Self.tag(output, like: input, log: log)
                for plane in 0...1 {
                    let format: MTLPixelFormat = log ? (plane == 0 ? .r16Unorm : .rg16Unorm) :
                        (plane == 0 ? .r8Unorm : .rg8Unorm)
                    let src = try texture(input, plane: plane, format: format, keep: &keep)
                    let destinationFormat: MTLPixelFormat = output422 ? (plane == 0 ? .r16Unorm : .rg16Unorm) : format
                    let dst = try texture(output, plane: plane, format: destinationFormat, keep: &keep)
                    let layout: UInt32 = output422 ? (plane == 0 ? 3 : 4) : (chroma422 && plane == 1 ? 2 : (log ? 1 : 0))
                    var flags = SIMD4<UInt32>(UInt32(frame.rotation.rawValue / 90), full ? 1 : 0,
                                              UInt32(plane), layout)
                    encoder.setTexture(src, index: 0)
                    encoder.setTexture(dst, index: 1)
                    encoder.setBytes(&flags, length: MemoryLayout.size(ofValue: flags), index: 0)
                    encoder.dispatchThreads(MTLSize(width: dst.width, height: dst.height, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
                }
            }
        } catch {
            encoder.endEncoding()
            throw error
        }
        encoder.endEncoding()
        command.addCompletedHandler { [keep, work] result in
            withExtendedLifetime((keep, work)) { completion(result.status == .completed) }
        }
        command.commit()
    }
}
