import AVFoundation
import SwiftUI
import UIKit

/// Diagnostic launch only. No camera, microphone, media files or personal inputs.
/// The numbers describe compression throughput, never sensor or recorded FPS.
enum CompressionExercise {
    static let frames = 120
    private static let depth = 6

    private final class Slot: @unchecked Sendable {
        private let group = DispatchGroup()
        private let lock = NSLock()
        private var counts = [0, 0]
        private var byteCounts = [Int64(0), Int64(0)]
        let pts: CMTime
        init(_ pts: CMTime) { self.pts = pts }

        func submit(_ image: CVPixelBuffer, to encoder: RealtimeEncoder, index: Int) {
            group.enter()
            encoder.encode(image, pts: pts) { [self] sample in
                lock.lock()
                counts[index] = sample == nil ? 0 : 1
                if let sample { byteCounts[index] = Int64(CMSampleBufferGetTotalSampleSize(sample)) }
                lock.unlock()
                group.leave()
            }
        }

        func collect(_ result: inout EncoderRun, first: RealtimeEncoder, other: RealtimeEncoder?) -> Bool {
            if group.wait(timeout: .now() + .milliseconds(90)) == .timedOut {
                first.flush(through: pts)
                other?.flush(through: pts)
            }
            guard group.wait(timeout: .now() + .milliseconds(500)) == .success else { return false }
            lock.lock()
            defer { lock.unlock() }
            result.framesH += counts[0]
            result.framesV += counts[1]
            result.bytesH = (result.bytesH ?? 0) + byteCounts[0]
            result.bytesV = (result.bytesV ?? 0) + byteCounts[1]
            return counts[0] == 1 && (other == nil || counts[1] == 1)
        }
    }

    /// Moving synthetic luma pattern. Frame offsets vary across the entire run.
    private struct Pattern {
        let width: Int
        let height: Int
        let line: Int
        var rows: [UInt8]
        private var wideRows = [UInt16]()
        private var grayRow = [UInt16]()

        init(_ size: Size2) {
            width = Int(size.width)
            height = Int(size.height)
            line = width + 512
            rows = [UInt8](repeating: 0, count: 64 * line)
            for y in 0..<64 {
                for x in 0..<line {
                    let ramp = (x + 2 * y) % 160
                    let step = (x / 48 + y / 16) % 2 == 0 ? 8 : 54
                    rows[y * line + x] = UInt8(16 + ramp + step)
                }
            }
            wideRows = rows.map { UInt16($0) << 8 }
            grayRow = [UInt16](repeating: 512 << 6, count: width)
        }

        func frame(_ tick: Int, for encoder: RealtimeEncoder) throws -> CVPixelBuffer {
            var output: CVPixelBuffer?
            let options = [kCVPixelBufferPoolAllocationThresholdKey as String: RealtimeEncoder.maxPending + 1]
            let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault,
                encoder.pool, options as CFDictionary, &output)
            guard result == kCVReturnSuccess, let output,
                  CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else {
                throw RecordingError.capacity("Memória temporária indisponível.")
            }
            defer { CVPixelBufferUnlockBaseAddress(output, []) }
            guard let luma = CVPixelBufferGetBaseAddressOfPlane(output, 0),
                  let chroma = CVPixelBufferGetBaseAddressOfPlane(output, 1) else {
                throw RecordingError.capacity("Plano de teste indisponível.")
            }
            let stride = CVPixelBufferGetBytesPerRowOfPlane(output, 0)
            if encoder.pixelType == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange {
                let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(output, 1)
                wideRows.withUnsafeBytes { bytes in
                    grayRow.withUnsafeBytes { gray in
                        guard let base = bytes.baseAddress, let lineUV = gray.baseAddress else { return }
                        for y in 0..<height {
                            let offset = ((y + tick) % 64) * line + (tick * 3) % 512
                            memcpy(luma.advanced(by: y * stride), base.advanced(by: offset * 2), 2 * width)
                            memcpy(chroma.advanced(by: y * chromaStride), lineUV, 2 * width)
                        }
                    }
                }
            } else {
                rows.withUnsafeBytes { bytes in
                    guard let base = bytes.baseAddress else { return }
                    for y in 0..<height {
                        let offset = ((y + tick) % 64) * line + (tick * 3) % 512
                        memcpy(luma.advanced(by: y * stride), base.advanced(by: offset), width)
                    }
                }
                memset(chroma, 128, CVPixelBufferGetBytesPerRowOfPlane(output, 1) * (height / 2))
            }
            return output
        }
    }

    private static func seconds(_ delta: Duration) -> Double {
        Double(delta.components.seconds) + Double(delta.components.attoseconds) * 1e-18
    }

    /// Probe four concurrent H.264 sessions in memory. This cannot establish
    /// simultaneous sensor support, a safe sustained rate or usable MOV files.
    static func fourOutputs() -> EncoderRun {
        var result = EncoderRun(plan: .original, dual: false)
        result.fourCounts = [0, 0, 0, 0]
        do {
            let profile = CaptureProfile.hd30
            let outputs = try (0..<4).map { i in
                try RealtimeEncoder(profile, side: i % 2 == 0 ? .horizontal : .vertical, direct: true)
            }
            result.hardware = outputs.allSatisfy(\.hardwareConfirmed)
            guard result.hardware else { return result }
            let h = Pattern(VideoSide.horizontal.size(for: profile))
            let v = Pattern(VideoSide.vertical.size(for: profile))
            var a = EncoderRun(plan: .original, dual: false)
            var b = a
            var slots = [(Slot, Slot)]()
            let clock = ContinuousClock.now
            let anchor = DispatchTime.now()
            let timer = DispatchSemaphore(value: 0)
            result.paced = true
            result.status = "running"
            for tick in 0..<frames {
                result.thermal = max(result.thermal, ProcessInfo.processInfo.thermalState.rawValue)
                if result.thermal >= 2 || Task.isCancelled || clock.duration(to: .now) > .seconds(6) {
                    result.status = "stopped"
                    break
                }
                _ = timer.wait(timeout: anchor + .nanoseconds(tick * 1_000_000_000 / 30))
                if slots.count == 5 {
                    let pair = slots.removeFirst()
                    if !pair.0.collect(&a, first: outputs[0], other: outputs[1]) ||
                        !pair.1.collect(&b, first: outputs[2], other: outputs[3]) {
                        result.status = "delivery"
                        break
                    }
                }
                let pts = CMTime(value: Int64(tick), timescale: 30)
                let group = (Slot(pts), Slot(pts))
                for i in outputs.indices {
                    let image = try (i % 2 == 0 ? h : v).frame(tick + i, for: outputs[i])
                    (i < 2 ? group.0 : group.1).submit(image, to: outputs[i], index: i % 2)
                }
                slots.append(group)
            }
            for output in outputs { output.flush() }
            for (p, q) in slots {
                _ = p.collect(&a, first: outputs[0], other: outputs[1])
                _ = q.collect(&b, first: outputs[2], other: outputs[3])
            }
            result.seconds = seconds(clock.duration(to: .now))
            result.fourCounts = [a.framesH, a.framesV, b.framesH, b.framesV]
            result.framesH = min(a.framesH, b.framesH)
            result.framesV = min(a.framesV, b.framesV)
            if result.status == "running" {
                result.status = result.fourCounts?.min() == frames ? "complete" : "partial"
            }
        } catch { if result.status == "running" { result.status = "buffers" } }
        return result
    }

    static func run(_ plan: EncoderPlan, dual: Bool, solo: Bool = false, paced: Bool = false) -> EncoderRun {
        var result = EncoderRun(plan: plan, dual: dual, solo: solo)
        if plan.proRes { result.paced = paced }
        let profile = plan.proRes && !dual ? CaptureProfile.mixedPro : CaptureProfile(.uhd, 60, dual ? .uhd : .hd, 60)
        do {
            let first = try RealtimeEncoder(profile, side: .horizontal, direct: true, strategy: plan)
            let other = solo ? nil : try RealtimeEncoder(profile, side: .vertical, direct: true, strategy: plan)
            result.hardware = first.hardwareConfirmed && (other?.hardwareConfirmed ?? true)
            result.peakHint = first.peakHint && (other?.peakHint ?? true)
            result.speedHint = first.speedHint && (other?.speedHint ?? true)
            let patternH = Pattern(VideoSide.horizontal.size(for: profile))
            let patternV = Pattern(VideoSide.vertical.size(for: profile))
            var pending = [Slot]()
            let timer = DispatchSemaphore(value: 0)
            let anchor = DispatchTime.now()
            let start = ContinuousClock.now
            result.status = "running"
            for tick in 0..<frames {
                if paced {
                    // Wall-clock delivery with one new pattern per 1/60 s.
                    let deadline = anchor + .nanoseconds(tick * 1_000_000_000 / 60)
                    _ = timer.wait(timeout: deadline)
                }
                let elapsed = start.duration(to: .now)
                let thermal = ProcessInfo.processInfo.thermalState
                result.thermal = max(result.thermal, thermal.rawValue)
                if thermal.rawValue >= 2 || Task.isCancelled || elapsed > .seconds(5) {
                    result.status = "stopped"
                    break
                }
                if pending.count == depth {
                    guard pending.removeFirst().collect(&result, first: first, other: other) else {
                        result.status = "delivery"
                        break
                    }
                }
                let slot = Slot(CMTime(value: Int64(tick), timescale: 60))
                let t = ContinuousClock.now
                let h = try patternH.frame(tick, for: first)
                let v = try other.map { try patternV.frame(tick, for: $0) }
                result.workSeconds += seconds(t.duration(to: .now))
                slot.submit(h, to: first, index: 0)
                if let v, let other { slot.submit(v, to: other, index: 1) }
                pending.append(slot)
            }
            first.flush()
            other?.flush()
            for item in pending {
                if !item.collect(&result, first: first, other: other) { result.status = "delivery"; break }
            }
            result.seconds = seconds(start.duration(to: .now))
            if result.status == "running" {
                result.status = result.framesH == frames && (solo || result.framesV == frames) ? "complete" : "partial"
            }
        } catch { if result.status == "running" { result.status = "buffers" } }
        return result
    }
}

@MainActor
private final class CompressionModel: ObservableObject {
    @Published var report = EncoderSurvey()
    private var worker: Task<Void, Never>?
    let pro = ProcessInfo.processInfo.arguments.contains("-AppCamProCheck")
    let research = ProcessInfo.processInfo.arguments.contains("-DailyVlogCapacity")
    var count: Int { research ? 9 : (pro ? 4 : 1 + 2 * EncoderPlan.allCases.filter { !$0.proRes }.count) }

    func start() {
        guard report.state == "ready" else { return }
        report.state = "running"
        persist()
        UIApplication.shared.isIdleTimerDisabled = true
        let onlyPro = pro
        let capacity = research
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            var checks = [(EncoderPlan, Bool, Bool, Bool)]()
            if capacity {
                for plan in [EncoderPlan.hevcLT, .hevcProxy] {
                    for dual in [false, true] {
                        for paced in [false, true] { checks.append((plan, dual, false, paced)) }
                    }
                }
            } else {
                if !onlyPro { checks.append((.hevcPeak, false, true, false)) }
                for plan in EncoderPlan.allCases where plan.proRes == onlyPro && plan != .hevcProxy {
                    checks.append((plan, false, false, false))
                    checks.append((plan, !onlyPro, false, onlyPro))
                }
            }
            for (plan, dual, solo, paced) in checks {
                if Task.isCancelled || ProcessInfo.processInfo.thermalState.rawValue >= 2 {
                    await self?.finish("stopped")
                    return
                }
                let result = autoreleasepool { CompressionExercise.run(plan, dual: dual, solo: solo, paced: paced) }
                await self?.append(result)
                if result.thermal >= 2 || Task.isCancelled { await self?.finish("stopped"); return }
            }
            if capacity && !Task.isCancelled {
                let four = autoreleasepool { CompressionExercise.fourOutputs() }
                await self?.append(four)
                if four.thermal >= 2 || Task.isCancelled { await self?.finish("stopped"); return }
            }
            await self?.finish("done")
        }
    }

    private func append(_ result: EncoderRun) {
        guard report.state == "running" else { return }
        report.runs.append(result)
        persist()
    }

    private func persist() {
        let output = research ? EncoderSurvey.capacityURL : (pro ? EncoderSurvey.proURL : EncoderSurvey.url)
        try? JSONEncoder().encode(report).write(to: output, options: [.atomic, .completeFileProtection])
        // A successful synthetic LT measurement can restore a purged cache.
        // Never promote Proxy, four-stream or dual-UHD research results.
        if research, report.state == "done", report.proPlan != nil, EncoderSurvey.load(pro: true)?.proPlan == nil {
            var lt = report
            lt.runs = report.runs.filter { $0.plan.productionLT && !$0.dual && $0.fourCounts == nil }
            try? JSONEncoder().encode(lt).write(to: EncoderSurvey.proURL, options: [.atomic, .completeFileProtection])
        }
    }

    func finish(_ state: String) {
        guard report.state == "running" else { return }
        worker?.cancel()
        worker = nil
        UIApplication.shared.isIdleTimerDisabled = false
        report.state = state
        persist()
    }
}

struct CompressionScreen: View {
    @StateObject private var model = CompressionModel()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 18) {
            CameraMark()
            Text("Daily Vlog · Codificadores").font(.title2.bold())
            Text("Padrões de imagem gerados em memória. Câmara e microfone desligados. Nenhuma gravação.")
                .font(.subheadline).foregroundStyle(Palette.secondary)
            if model.report.state == "running" {
                ProgressView(value: Double(model.report.runs.count), total: Double(model.count))
                    .tint(Palette.blue)
                Button("Interromper", role: .destructive) { model.finish("stopped") }.buttonStyle(.bordered)
            } else {
                Text(model.report.state == "done" ? "Medição terminada" : "Sem medição ativa")
                Text("Fecha o Daily Vlog e volta a abri-lo para usar a câmara.").font(.footnote)
            }
        }
        .padding(28).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.base.ignoresSafeArea())
        .onAppear { model.start() }
        .onChange(of: phase) { _, value in if value == .background { model.finish("stopped") } }
    }
}
