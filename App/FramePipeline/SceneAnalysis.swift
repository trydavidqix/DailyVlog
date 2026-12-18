import AVFoundation
import CoreImage
import CoreMotion
import Vision

/// The sample queue owns admission. This worker holds at most one camera
/// surface. Vision only sees a small oriented copy, never a library asset.
final class SceneAnalysis: @unchecked Sendable {
    struct Result: Sendable {
        let light: LumaStats?
        let subjects: [SubjectBox]?
        var visionFailed = false
    }

    private let worker = DispatchQueue(label: "dailyvlog.scene", qos: .utility, autoreleaseFrequency: .workItem)
    private let motion = CMMotionManager()
    private var lastTime = -1.0
    private var busy = false
    private var alternate = false
    private var level = LevelFilter()
    private var movement = MotionWindow()
    private(set) var intensity: MotionIntensity?

    var supportsMotion: Bool { motion.isDeviceMotionAvailable }

    func setMotion(_ on: Bool) {
        if on && supportsMotion && !motion.isDeviceMotionActive {
            motion.deviceMotionUpdateInterval = 1.0 / 30
            motion.startDeviceMotionUpdates()
        } else if !on && motion.isDeviceMotionActive {
            motion.stopDeviceMotionUpdates()
            level = LevelFilter()
            movement = MotionWindow()
            intensity = nil
        }
    }

    deinit { motion.stopDeviceMotionUpdates() }

    func roll(time: Double, enabled: Bool) -> (guide: Double?, correction: Double) {
        let reading = motion.deviceMotion
        if let reading {
            let a = reading.userAcceleration
            intensity = movement.update(acceleration: sqrt(a.x*a.x + a.y*a.y + a.z*a.z), time: reading.timestamp)
        } else { intensity = nil }
        let gravity = reading?.gravity
        let g = gravity.map { Point2($0.x, $0.y) }
        let correction = level.update(gravity: g, now: time, enabled: enabled)
        guard let g, g.length > 0.22 else { return (nil, correction) }
        let tilt = atan2(g.x, -g.y)
        return (tilt - (tilt / (.pi / 2)).rounded() * (.pi / 2), correction)
    }

    func analyze(_ pair: SensorPair, time: Double, detect: Bool, lowCost: Bool,
                 renderer: ImageRenderer, returnOn: DispatchQueue,
                 completion: @escaping (VideoSide, SensorRotation, Result) -> Void) {
        let interval = detect ? (lowCost ? 0.27 : 0.16) : (lowCost ? 0.48 : 0.24)
        guard !busy, time - lastTime >= interval else { return }
        busy = true
        lastTime = time
        let side: VideoSide = detect && pair.second != nil && alternate ? .vertical : .horizontal
        alternate = !alternate
        let frame = pair[side]
        let rotation = frame.rotation
        worker.async { [weak self] in
            let result: Result = autoreleasepool {
                let light = side == .horizontal ? Self.measure(frame.pixel) : nil
                guard detect else { return Result(light: light, subjects: nil) }
                do {
                    let boxes = try Self.observe(frame, renderer: renderer, edge: lowCost ? 384 : 512)
                    return Result(light: light, subjects: boxes)
                } catch {
                    return Result(light: light, subjects: [], visionFailed: true)
                }
            }
            returnOn.async { [weak self] in
                self?.busy = false
                completion(side, rotation, result)
            }
        }
    }

    /// Sparse samples of Y' before overlays. Normalize video/full range,
    /// including the ten significant high bits of P010 and 4:2:2.
    static func measure(_ pixel: CVPixelBuffer) -> LumaStats? {
        guard CVPixelBufferGetPlaneCount(pixel) >= 1,
              CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixel, 0) else { return nil }
        let type = CVPixelBufferGetPixelFormatType(pixel)
        let ten = type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                  type == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        let full = type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        guard ten || full || type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(pixel, 0)
        let h = CVPixelBufferGetHeightOfPlane(pixel, 0)
        let bytes = CVPixelBufferGetBytesPerRowOfPlane(pixel, 0)
        let stepX = max(1, w / 96), stepY = max(1, h / 54)
        var histogram = LumaStats()
        for y in stride(from: stepY / 2, to: h, by: stepY) {
            let row = base.advanced(by: y * bytes)
            for x in stride(from: stepX / 2, to: w, by: stepX) {
                let value = ten ? Double(row.assumingMemoryBound(to: UInt16.self)[x] >> 6) / 4 :
                    Double(row.assumingMemoryBound(to: UInt8.self)[x])
                histogram.add(full ? value / 255 : (value - 16) / 219)
            }
        }
        return histogram
    }

    static func observe(_ frame: SensorFrame, renderer: ImageRenderer, edge: CGFloat) throws -> [SubjectBox] {
        let orientation: CGImagePropertyOrientation
        switch frame.rotation {
        case .up: orientation = .up
        case .right: orientation = .right
        case .down: orientation = .down
        case .left: orientation = .left
        }
        let full = CIImage(cvPixelBuffer: frame.pixel).oriented(orientation)
        let factor = min(1, edge / max(full.extent.width, full.extent.height))
        let small = full.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        guard let image = renderer.context.createCGImage(small, from: small.extent.integral) else {
            throw RecordingError.camera("Sem imagem para a deteção local.")
        }
        let faces = VNDetectFaceRectanglesRequest()
        let bodies = VNDetectHumanRectanglesRequest()
        bodies.upperBodyOnly = false
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        try handler.perform([faces, bodies])
        func box(_ observation: VNDetectedObjectObservation, kind: SubjectBox.Kind) -> SubjectBox? {
            let rect = observation.boundingBox
            guard observation.confidence >= 0.48, rect.width > 0.025, rect.height > 0.025 else { return nil }
            return SubjectBox(kind: kind, center: Point2(rect.midX, rect.midY),
                              size: Size2(rect.width, rect.height))
        }
        let faceBoxes = (faces.results ?? []).compactMap { box($0, kind: .face) }
        let bodyBoxes = (bodies.results ?? []).compactMap { box($0, kind: .body) }
        return Array((faceBoxes + bodyBoxes).prefix(16))
    }
}
