// Adapted from HorizonCamera · Eabusham2 · MIT · ce39bdee44. See ThirdPartyNotices.txt.
import SwiftUI
import MetalKit
import CoreImage

/// Only numeric counters in a bounded, purgeable local cache.
private final class DisplayProbe: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "appcam.preview.metrics", qos: .utility)
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("PreviewTiming", isDirectory: true)
    private var key: String?
    private var report = PreviewTiming()
    private var pausedTake: (String, PreviewTiming)?

    private func flush() {
        guard let key, report.frames > 0, let folder = Self.folder else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("monitor24-\(key).json")
            let isNew = !fm.fileExists(atPath: url.path)
            try JSONEncoder().encode(report).write(to: url, options: .atomic)
            if isNew {
                let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
                    .filter { $0.lastPathComponent.hasPrefix("monitor24-") && $0.pathExtension == "json" }
                func date(_ file: URL) -> Date {
                    (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                }
                for file in files.sorted(by: { date($0) > date($1) }).dropFirst(32) {
                    try? fm.removeItem(at: file)
                }
            }
        } catch { NSLog("Daily Vlog: preview timing unavailable") }
    }

    func begin(_ new: String?) {
        Self.queue.async { [self] in
            guard key != new else { return }
            report.pause()
            flush()
            if let key, key.hasPrefix("take-") { pausedTake = (key, report) }
            key = new
            report = PreviewTiming()
            if let (prior, saved) = pausedTake, prior == new { report = saved }
        }
    }

    func sample(_ current: String, _ time: Double) {
        Self.queue.async { [self] in
            guard key == current else { return }
            report.accept(time)
            if report.frames == 30 || report.frames.isMultiple(of: 150) { flush() }
        }
    }
}

/// A monitor cannot hold more than two drawables or block a camera callback.
/// No UI objects are read by the rendering worker.
private final class MonitorEncoder: @unchecked Sendable {
    let slots = DispatchSemaphore(value: 2)
    private let worker = DispatchQueue(label: "appcam.monitor.encode", qos: .userInitiated)
    func submit(_ image: CIImage, renderer: ImageRenderer, command: MTLCommandBuffer,
                drawable: CAMetalDrawable, bounds: CGRect, probe: DisplayProbe?, key: String?) {
        worker.async { [slots] in
            autoreleasepool {
                renderer.context.render(image, to: drawable.texture, commandBuffer: command,
                                        bounds: bounds, colorSpace: renderer.colorSpace)
                if let probe, let key {
                    drawable.addPresentedHandler { shown in probe.sample(key, shown.presentedTime) }
                }
                command.addCompletedHandler { _ in slots.signal() }
                command.present(drawable)
                command.commit()
            }
        }
    }
}

struct MetalPreview: UIViewRepresentable {
    let feed: PreviewFeed
    let renderer: ImageRenderer
    let side: VideoSide
    var refreshRate = 30
    var previewScale: CGFloat = 1
    @Environment(\.displayScale) private var displayScale
    var zebra = false
    var fill = false
    var showContext = false
    var probeKey: String? = nil
    var zoom: () -> Double = { 1 }
    var tap: (Point2, Point2) -> Void = { _, _ in }
    var pinch: (Double, Point2) -> Void = { _,_ in }
    var widen: () -> Void = {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame:.zero,device:renderer.device)
        view.framebufferOnly = false; view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = refreshRate
        // Redraw both monitors together when a new pair arrives, without
        // racing a second 30 Hz timer against the camera clock.
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.isOpaque = true; view.backgroundColor = .black
        view.isMultipleTouchEnabled = true
        view.delegate = context.coordinator
        context.coordinator.connect(view)
        let tap = UITapGestureRecognizer(target:context.coordinator,action:#selector(Coordinator.tapped(_:)))
        let pinch = UIPinchGestureRecognizer(target:context.coordinator,action:#selector(Coordinator.pinched(_:)))
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(pinch)
        return view
    }
    func updateUIView(_ uiView: MTKView, context: Context) {
        let coordinator = context.coordinator
        let changedFeed = coordinator.parent.feed !== feed
        if changedFeed { coordinator.disconnect() }
        let invalidate = coordinator.parent.fill != fill || coordinator.parent.zebra != zebra ||
            coordinator.parent.showContext != showContext || coordinator.parent.side != side
        coordinator.parent = self
        if changedFeed { coordinator.connect(uiView) }
        coordinator.probe.begin(probeKey)
        if invalidate || changedFeed { uiView.setNeedsDisplay() }
        let scale = max(1, displayScale * previewScale)
        if uiView.contentScaleFactor != scale { uiView.contentScaleFactor = scale }
    }
    static func dismantleUIView(_ uiView: MTKView, coordinator: Coordinator) {
        coordinator.disconnect()
        uiView.delegate = nil
    }
    final class Coordinator: NSObject, MTKViewDelegate {
        var parent: MetalPreview
        private let queue: MTLCommandQueue?
        fileprivate let probe = DisplayProbe()
        private let encoder = MonitorEncoder()
        private var startZoom = 1.0
        private weak var lastImage: CIImage?
        private var lastBounds = CGSize.zero
        private var lastFill = false
        private var lastContext = false
        private var lastZebra = false
        init(_ parent: MetalPreview) { self.parent = parent; queue = parent.renderer.device.makeCommandQueue() }
        private var token: UUID?
        @MainActor func connect(_ view: MTKView) {
            token = parent.feed.observe { [weak view] in view?.setNeedsDisplay() }
            view.setNeedsDisplay()
        }
        @MainActor func disconnect() {
            if let token { parent.feed.remove(token) }
            token = nil
            probe.begin(nil)
        }
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.setNeedsDisplay() }
        func draw(in view: MTKView) {
            let frame = parent.feed.snapshot()
            let source = frame?[parent.side]
            let bounds = CGRect(origin: .zero, size: view.drawableSize)
            guard bounds.width > 0 && bounds.height > 0 else { return }
            if let source, source === lastImage, lastBounds == bounds.size,
               lastContext == parent.showContext, lastFill == parent.fill, lastZebra == parent.zebra { return }
            guard encoder.slots.wait(timeout: .now()) == .success else { return }
            guard let drawable = view.currentDrawable, let command = queue?.makeCommandBuffer() else {
                encoder.slots.signal()
                return
            }
            lastImage = source
            lastBounds = bounds.size
            lastFill = parent.fill
            lastContext = parent.showContext
            lastZebra = parent.zebra
            var image = CIImage(color:.black).cropped(to:bounds)
            if let source {
                let e = source.extent
                let rect = PreviewLayout.imageRect(image: e.size, in: bounds.size, fill: parent.fill)
                let scale = rect.width/e.width
                let matrix = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                               tx: rect.minX - e.minX * scale, ty: rect.minY - e.minY * scale)
                let transformed = source.transformed(by: matrix)
                if parent.showContext, !parent.fill, let outside = frame?.surroundings[parent.side],
                   rect.width < bounds.width - 1 || rect.height < bounds.height - 1 {
                    let extra = outside.transformed(by: matrix).cropped(to: bounds)
                    let shade = CIImage(color: CIColor(red: 0.01, green: 0.05, blue: 0.06, alpha: 0.68))
                        .cropped(to: bounds)
                    image = shade.composited(over: extra.composited(over: image))
                }
                let preview = parent.zebra ? Self.warning(transformed) : transformed
                image = preview.cropped(to: bounds.intersection(rect)).composited(over: image)
            }
            encoder.submit(image, renderer: parent.renderer, command: command, drawable: drawable,
                           bounds: bounds, probe: probe, key: source == nil ? nil : parent.probeKey)
        }
        /// Compose only on the small drawable after preview scaling. The
        /// recorder and JPEG encoder never see this CI graph.
        private static func warning(_ image: CIImage) -> CIImage {
            let weights = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
            let grey = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": weights, "inputGVector": weights, "inputBVector": weights
            ])
            let mask = grey.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.88])
            guard let lines = CIFilter(name: "CIStripesGenerator", parameters: [
                "inputWidth": 7, "inputSharpness": 1,
                "inputColor0": CIColor(red: 1, green: 0.78, blue: 0.08),
                "inputColor1": CIColor(red: 0.08, green: 0.07, blue: 0.03)
            ])?.outputImage else { return image }
            return lines.transformed(by: CGAffineTransform(rotationAngle: .pi / 4))
                .cropped(to: image.extent).applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask
                ]).cropped(to: image.extent)
        }

        private func point(_ recognizer: UIGestureRecognizer) -> Point2? {
            guard let view = recognizer.view, let frame = parent.feed.snapshot() else { return nil }
            let size = frame[parent.side].extent.size
            return PreviewLayout.normalizedUIKitPoint(recognizer.location(in:view),image: size, in: view.bounds.size, fill: parent.fill)
        }
        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            if let point = point(recognizer), let frame = parent.feed.snapshot(),
               let devicePoint = frame.geometry(parent.side).devicePoint(for: point, side: parent.side) {
                parent.tap(point, devicePoint)
            }
        }
        @objc func pinched(_ recognizer: UIPinchGestureRecognizer) {
            if recognizer.state == .began { startZoom = parent.zoom() }
            if recognizer.state == .ended, startZoom <= 1.02, recognizer.scale < 0.80 {
                parent.widen()
                return
            }
            guard recognizer.state == .began || recognizer.state == .changed || recognizer.state == .ended,
                  let point = point(recognizer) else { return }
            parent.pinch(startZoom * Double(recognizer.scale), point)
        }
    }
}
