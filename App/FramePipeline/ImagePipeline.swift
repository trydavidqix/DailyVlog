// Adapted from HorizonCamera · Eabusham2 · MIT · ce39bdee44. See ThirdPartyNotices.txt.
import Foundation
import CoreImage
import Metal
import CoreVideo
import ImageIO

struct PreviewFrame {
    let horizontal: CIImage
    let vertical: CIImage
    let framing: Framing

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
    let context: CIContext
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let videoColorSpace = CGColorSpace(name: CGColorSpace.itur_709)!
    init?() {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.device = device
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
