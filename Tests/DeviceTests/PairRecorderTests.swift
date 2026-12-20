// Based on HorizonCamera PipelineTests.swift · MIT · ce39bdee44.
import XCTest
import AVFoundation
import CoreImage
import Metal
import AudioToolbox
import ImageIO
@testable import AppCam

final class PairRecorderTests: XCTestCase {
    private func makeRenderer() throws -> ImageRenderer {
        guard let renderer = ImageRenderer() else { throw XCTSkip("Este ensaio requer Metal.") }
        return renderer
    }
    private func pattern(width: Double, height: Double) -> CIImage {
        let bounds = CGRect(x:0,y:0,width:width,height:height)
        var image = CIImage(color:CIColor(red:0.08,green:0.12,blue:0.20)).cropped(to:bounds)
        let colors = [CIColor(red:0.9,green:0.1,blue:0.1), CIColor(red:0.1,green:0.8,blue:0.2),
                      CIColor(red:0.1,green:0.2,blue:0.9), CIColor(red:0.9,green:0.8,blue:0.1)]
        for row in 0..<2 {
            for column in 0..<2 {
                let rect = CGRect(x:Double(column)*width/2,y:Double(row)*height/2,width:width/2,height:height/2)
                image = CIImage(color:colors[row*2+column]).cropped(to:rect).composited(over:image)
            }
        }
        return image.cropped(to:bounds)
    }
    private func pixel(_ image:CIImage, _ point:Point2, renderer:ImageRenderer) -> [UInt8] {
        var bytes = [UInt8](repeating:0,count:4)
        bytes.withUnsafeMutableBytes { memory in
            renderer.context.render(image,toBitmap:memory.baseAddress!,rowBytes:4,
                bounds:CGRect(x:floor(point.x),y:floor(point.y),width:1,height:1),
                format:.RGBA8,colorSpace:renderer.colorSpace)
        }
        return bytes
    }
    private func audioPacket(pts:Double,index:Int) throws -> CMSampleBuffer {
        try audioPacket(start: Int((pts * 48_000).rounded()), sampleOffset: index * 1600, marked: false)
    }

    private func markerPacket(_ tick: Int, fps: Int = 30, pause: Int = 0, gain: Float = 1) throws -> CMSampleBuffer {
        let step = SyncProbe.rate / fps
        return try audioPacket(start: 4_800_000 + (tick + pause) * step,
                               sampleOffset: tick * step, marked: true, gain: gain)
    }

    private func audioPacket(start: Int, sampleOffset: Int, marked: Bool, gain: Float = 1) throws -> CMSampleBuffer {
        let count = 1600
        var asbd = AudioStreamBasicDescription(mSampleRate:48000,mFormatID:kAudioFormatLinearPCM,
            mFormatFlags:kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,mBytesPerPacket:4,
            mFramesPerPacket:1,mBytesPerFrame:4,mChannelsPerFrame:1,mBitsPerChannel:32,mReserved:0)
        var format: CMAudioFormatDescription?
        XCTAssertEqual(CMAudioFormatDescriptionCreate(allocator:kCFAllocatorDefault,asbd:&asbd,
            layoutSize:0,layout:nil,magicCookieSize:0,magicCookie:nil,extensions:nil,formatDescriptionOut:&format),noErr)
        var block: CMBlockBuffer?
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator:kCFAllocatorDefault,memoryBlock:nil,
            blockLength:count*4,blockAllocator:kCFAllocatorDefault,customBlockSource:nil,offsetToData:0,
            dataLength:count*4,flags:0,blockBufferOut:&block),noErr)
        let data: [Float] = (0..<count).map { (sample: Int) -> Float in
            let sampleIndex = sampleOffset + sample
            if marked { return gain * SyncProbe.sample(sampleIndex) }
            let position = Double(sampleIndex)
            let phase: Double = position * 2.0 * Double.pi * 440.0 / 48_000.0
            return Float(sin(phase) * 0.2)
        }
        let payload = try XCTUnwrap(block)
        let status = data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with:bytes.baseAddress!,blockBuffer:payload,offsetIntoDestination:0,dataLength:bytes.count)
        }
        XCTAssertEqual(status,noErr)
        var timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:48000),
            // CMTime(seconds:) can truncate 1/30 s steps to the previous PCM sample.
            presentationTimeStamp: CMTime(value: Int64(start), timescale: 48000),
            decodeTimeStamp: .invalid)
        var sampleSize = 4
        var result: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreateReady(allocator:kCFAllocatorDefault,dataBuffer:block,formatDescription:format,
            sampleCount:count,sampleTimingEntryCount:1,sampleTimingArray:&timing,sampleSizeEntryCount:1,
            sampleSizeArray:&sampleSize,sampleBufferOut:&result),noErr)
        return try XCTUnwrap(result)
    }

    func testPCMWindowHasNoRollingBoundaryLoss() throws {
        let packet = try audioPacket(pts: 100, index: 0)
        var audio = try AudioPipeline(format: MicrophoneFormat(packet))
        try audio.enqueue(packet)
        let t0 = CMTime(value: 4_800_100, timescale: 48_000)
        let watermark = CMTime(value: 4_800_900, timescale: 48_000)
        var copies: [CMSampleBuffer] = []
        XCTAssertTrue(try audio.drain(from: t0, through: watermark, final: false, ready: { true },
                                      write: { copies.append($0) }))
        XCTAssertTrue(copies.isEmpty)
        XCTAssertFalse(try audio.drain(from: t0, through: watermark, final: true, ready: { false },
                                       write: { copies.append($0) }))
        XCTAssertTrue(try audio.drain(from: t0, through: watermark, final: true, ready: { true },
                                      write: { copies.append($0) }))
        let first = try XCTUnwrap(copies.first)
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(first), t0)
        XCTAssertEqual(CMSampleBufferGetNumSamples(first), 800)
        XCTAssertEqual(audio.writtenUntil, watermark)
    }

    func testAudioBacklogIsBounded() throws {
        let packet = try audioPacket(pts: 100, index: 0)
        var audio = try AudioPipeline(format: MicrophoneFormat(packet))
        for i in 0..<22 {
            try audio.enqueue(audioPacket(pts: 100 + Double(i) / 30, index: i))
        }
        let excess = try audioPacket(pts: 100 + 22.0 / 30, index: 22)
        XCTAssertThrowsError(try audio.enqueue(excess))
    }

    func testEmptyPairDoesNotReportSuccess() async throws {
        let renderer = try makeRenderer()
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = DispatchQueue(label: "appcam.tests.empty")
        let recorder = try PairRecorder(key: SegmentKey(), directory: folder, profile: .hd30,
                                        firstAudio: audioPacket(pts: 100, index: 0), renderer: renderer, queue: queue)
        let item = await finish(recorder, queue: queue)
        XCTAssertTrue(item.written.isEmpty)
        XCTAssertFalse(item.isComplete)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    func testSimultaneousMoviesAtNonzeroTime() async throws {
        try await checkMarkedPair(count: 32)
        #if os(macOS)
        if ProcessInfo.processInfo.environment["APPCAM_LONG_SYNC"] == "1" {
            for seconds in [65, 66] {
                try await checkMarkedPair(count: seconds * 30)
                print("APPCAM_OFFLINE_SYNC frames=\(seconds * 30) rate=48000 pcm=\(seconds * 48_000)")
            }
        }
        if ProcessInfo.processInfo.environment["APPCAM_LEVELS"] == "1" {
            for enhance in [false, true] {
                try await checkMarkedPair(count: 1980, gain: 4, enhance: enhance)
                print("APPCAM_LEVELS frames=1980 gain=4 voice=\(enhance)")
            }
        }
        #endif
    }

    private func checkMarkedPair(count: Int, gain: Float = 1, enhance: Bool = false) async throws {
        let renderer = try makeRenderer()
        let queue = DispatchQueue(label: "appcam.tests.pair")
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = SegmentKey()
        let recorder = try PairRecorder(key: key, directory: folder, profile: .hd30,
                                        firstAudio: markerPacket(0, gain: gain), renderer: renderer,
                                        queue: queue, enhanceVoice: enhance)
        let base = pattern(width: 3840, height: 2160)
        // A stabilized callback can deliver a pre-take picture after audio.
        let early = try renderer.compose(base, rotation: .up, profile: .hd30)
        try queue.sync {
            try recorder.receiveVideo(early, at: CMTime(value: 2999, timescale: 30),
                                      duration: CMTime(value: 1, timescale: 30))
            XCTAssertFalse(recorder.hasVideo)
        }
        for index in 0..<count {
            let time = CMTime(value: Int64(3000 + index), timescale: 30)
            var image = base
            let code = SyncProbe.word(index)
            for bit in (0..<16).reversed() {
                let r = Double(bit + 1) * 32
                let color: CIColor = code & (1 << bit) == 0 ? .black : .white
                image = CIImage(color: color)
                    .cropped(to: CGRect(x: 1920 - r, y: 1080 - r, width: 2 * r, height: 2 * r))
                    .composited(over: image)
            }
            let frame = try renderer.compose(image, rotation: .up, profile: .hd30)
            let packet = try markerPacket(index, gain: gain)
            try queue.sync {
                if index > 0 { try recorder.receiveAudio(packet) }
                try recorder.receiveVideo(frame, at: time, duration: CMTime(value: 1, timescale: 30))
                XCTAssertEqual(recorder.segment.pairs, index + 1)
            }
            // Offline input is paced to exercise the real-time AVAssetWriter inputs.
            try await Task.sleep(for: .milliseconds(50))
        }
        let result = await finish(recorder, queue: queue)
        XCTAssertEqual(Set(result.written), Set(VideoSide.allCases))
        XCTAssertEqual(result.pairs, count)
        XCTAssertEqual(result.soundPackets, count)
        XCTAssertTrue(result.issues.isEmpty, result.issues.description)
        XCTAssertEqual(result.duration, Double(count) / 30, accuracy: 1.0 / 60_000)
        var timelines: [[CMTime]] = []
        var offsets = [[Int]]()
        for side in VideoSide.allCases {
            let asset = AVURLAsset(url: folder.appendingPathComponent(key.videoName(side)))
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            XCTAssertEqual(videoTracks.count, 1)
            XCTAssertEqual(audioTracks.count, 1)
            let video = try XCTUnwrap(videoTracks.first)
            let audio = try XCTUnwrap(audioTracks.first)
            let formats = try await audio.load(.formatDescriptions)
            XCTAssertEqual(CMFormatDescriptionGetMediaSubType(try XCTUnwrap(formats.first)), kAudioFormatLinearPCM)
            let size = try await video.load(.naturalSize)
            let target = side.size(for: .hd30)
            XCTAssertEqual(size, CGSize(width: target.width, height: target.height))
            let sound = try await audio.load(.timeRange)
            let picture = try await video.load(.timeRange)
            XCTAssertEqual(picture.start.seconds, 0, accuracy: 0.001)
            XCTAssertEqual(sound.start.seconds, picture.start.seconds, accuracy: 1.0 / 30)
            XCTAssertEqual(sound.end.seconds, picture.end.seconds, accuracy: 1.0 / 30)
            let framing = try Framing(sensor: Size2(3840, 2160), rotation: .up, profile: .hd30)
            let times = try decodedTimes(asset: asset, track: video, side: side, plan: framing[side],
                                         pitch: 32, fps: 30, stride: 1)
            XCTAssertEqual(times.count, count)
            timelines.append(times)
            offsets.append(try verifySound(asset: asset, track: audio, side: side, ticks: count, fps: 30,
                                           originalGain: enhance ? nil : gain))
        }
        try compareAudio(offsets, ticks: count)
        XCTAssertEqual(timelines.first, timelines.last)
        let originals = VideoSide.allCases.map { folder.appendingPathComponent(key.videoName($0)) }
        if count == 32 {
            let measured = try await VerifiedAudioExport.calibrationPeak(originals[0], originals[1]) { false }
            XCTAssertGreaterThan(measured, 0)
            do {
                _ = try await VerifiedAudioExport.calibrationPeak(originals[0], originals[1]) { true }
                XCTFail("Cancelled checks must not return a peak")
            } catch is CancellationError {}
            let scratch = folder.appendingPathComponent("FailedDelivery")
            let fm = FileManager.default
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            let keep = scratch.appendingPathComponent("existing.mov")
            let marker = Data("preserve".utf8)
            try marker.write(to: keep)
            let broken = folder.appendingPathComponent("broken.mov")
            try Data([0, 1, 2]).write(to: broken)
            do {
                _ = try await VerifiedAudioExport.export([originals[0], broken], in: scratch)
                XCTFail("An unreadable second input must not yield a partial export")
            } catch {
                XCTAssertFalse(error is CancellationError)
            }
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await VerifiedAudioExport.export(originals, in: scratch)
            }
            do {
                _ = try await cancelled.value
                XCTFail("A cancelled export must not deliver files")
            } catch is CancellationError {}
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: scratch.path), ["existing.mov"])
            XCTAssertEqual(try Data(contentsOf: keep), marker)
            try fm.removeItem(at: broken)
        }
        let copies = try await VerifiedAudioExport.export(originals, in: folder.appendingPathComponent("Delivery"))
        XCTAssertEqual(copies.count, 2)
        var exported = [[Int]]()
        for (side, url) in zip(VideoSide.allCases, copies) {
            let copy = AVURLAsset(url: url)
            let tracks = try await copy.loadTracks(withMediaType: .audio)
            let audio = try XCTUnwrap(tracks.first)
            let formats = try await audio.load(.formatDescriptions)
            XCTAssertEqual(CMFormatDescriptionGetMediaSubType(try XCTUnwrap(formats.first)), kAudioFormatMPEG4AAC)
            exported.append(try verifySound(asset: copy, track: audio, side: side, ticks: count, fps: 30))
            let videos = try await copy.loadTracks(withMediaType: .video)
            let framing = try Framing(sensor: Size2(3840, 2160), rotation: .up, profile: .hd30)
            let times = try decodedTimes(asset: copy, track: XCTUnwrap(videos.first), side: side,
                                         plan: framing[side], pitch: 32, fps: 30, stride: 1)
            XCTAssertEqual(times, timelines[exported.count - 1])
        }
        try compareAudio(exported, ticks: count)
        XCTAssertTrue(originals.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #if os(iOS)
        // Simulate an interrupted write with real MOVs and an unfinished index.
        // The entire folder is isolated from the owner's actual recordings.
        var provisional = Segment(id: key, created: Date(), profile: .hd30)
        provisional.reason = "Interrompida"
        provisional.exported[.horizontal] = .pending
        try SegmentFiles.persist(provisional, in: folder)
        let recovered = try await SegmentStore.shared.load(in: folder)
        let pair = try XCTUnwrap(recovered.first)
        XCTAssertEqual(pair.id, key)
        XCTAssertEqual(Set(pair.playable), Set(VideoSide.allCases))
        XCTAssertEqual(pair.exported[.horizontal], .uncertain)
        XCTAssertEqual(pair.duration, Double(count) / 30, accuracy: 1.0 / 30)
        XCTAssertTrue(pair.issues.isEmpty, pair.issues.description)
        XCTAssertFalse(pair.isComplete)
        let canExport = await SegmentStore.shared.autoExport(pair)
        XCTAssertFalse(canExport)

        let verticalURL = folder.appendingPathComponent(key.videoName(.vertical))
        let backup = folder.appendingPathComponent("vertical.tmp")
        try FileManager.default.moveItem(at: verticalURL, to: backup)
        let missing = try await SegmentStore.shared.load(in: folder)
        XCTAssertEqual(missing.first?.playable, [.horizontal])
        try Data([0, 1, 2]).write(to: verticalURL)
        let invalid = try await SegmentStore.shared.load(in: folder, rechecking: key)
        XCTAssertEqual(invalid.first?.playable, [.horizontal])
        try FileManager.default.removeItem(at: verticalURL)
        try FileManager.default.moveItem(at: backup, to: verticalURL)
        for retry in [true, false, false] {
            let reopened = try await SegmentStore.shared.load(in: folder, rechecking: retry ? key : nil)
            let restored = try XCTUnwrap(reopened.first)
            XCTAssertEqual(Set(restored.playable), Set(VideoSide.allCases))
            XCTAssertEqual(restored.exported, pair.exported)
            XCTAssertTrue(restored.issues.contains("Falta o ficheiro \(VideoSide.vertical.ratio)."))
        }
        #endif
    }

    /// Sample the 16 concentric bands along the horizontal radius. A quarter turn
    /// leaves their order intact, including in the narrow central portrait crop.
    private func decodedTimes(asset: AVAsset, track: AVAssetTrack, side: VideoSide,
                              plan: CropPlan, pitch: Double, fps: Int, stride: Int) throws -> [CMTime] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard reader.canAdd(output) else { throw RecordingError.camera("Sem leitor de vídeo.") }
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var times: [CMTime] = []
        while let sample = output.copyNextSampleBuffer() {
            let pixels = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
            guard CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else {
                throw RecordingError.camera("Sem acesso aos píxeis.")
            }
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels))
            let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
            let row = base.advanced(by: (height / 2) * CVPixelBufferGetBytesPerRow(pixels))
            var cells: [UInt8] = []
            for bit in 0..<16 {
                let x = width / 2 + Int((Double(bit) + 0.5) * pitch * plan.scale)
                guard x < width else { throw RecordingError.camera("Marcador fora do recorte.") }
                cells.append(row.load(fromByteOffset: 4 * x + 1, as: UInt8.self))
            }
            let tick = times.count * stride
            XCTAssertEqual(SyncProbe.identity(cells), tick, "\(side.label), imagem \(times.count)")
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            XCTAssertEqual(pts.seconds, Double(tick) / Double(fps), accuracy: 1.0 / 60_000, side.label)
            times.append(pts)
        }
        XCTAssertEqual(reader.status, .completed)
        return times
    }

    private func verifySound(asset: AVAsset, track: AVAssetTrack, side: VideoSide,
                             ticks: Int, fps: Int, originalGain: Float? = nil) throws -> [Int] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        guard reader.canAdd(output) else { throw RecordingError.audio("Sem leitor de som.") }
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var pcm: [Float] = []
        var first: Int?
        while let packet = output.copyNextSampleBuffer() {
            let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(packet))
            let asbd = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
            guard asbd.mSampleRate == 48_000, asbd.mChannelsPerFrame == 1, asbd.mBytesPerFrame == 4,
                  asbd.mFormatID == kAudioFormatLinearPCM, asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
            else { throw RecordingError.audio("PCM inesperado em \(side.label).") }
            let pts = CMSampleBufferGetPresentationTimeStamp(packet)
            guard pts.isNumeric else { throw RecordingError.audio("PTS de áudio inválido.") }
            let start = Int((pts.seconds * 48_000).rounded())
            if first == nil { first = start }
            XCTAssertEqual(start, (first ?? 0) + pcm.count, "\(side.label) · lacuna ou sobreposição PCM")
            let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(packet))
            let count = CMSampleBufferGetNumSamples(packet)
            guard count > 0, CMBlockBufferGetDataLength(block) == count * 4 else {
                throw RecordingError.audio("Contagem PCM inválida.")
            }
            var part = [Float](repeating: 0, count: count)
            let code = part.withUnsafeMutableBytes { region in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: region.count, destination: region.baseAddress!)
            }
            XCTAssertEqual(code, noErr)
            pcm.append(contentsOf: part)
        }
        XCTAssertEqual(reader.status, .completed)
        let origin = try XCTUnwrap(first)
        let step = SyncProbe.rate / fps
        let expected = ticks * step
        // Do not mistake AAC priming or tail padding for useful microphone content.
        XCTAssertLessThanOrEqual(origin, 0, side.label)
        XCTAssertGreaterThanOrEqual(origin + pcm.count, expected, side.label)
        XCTAssertTrue(pcm.allSatisfy(\.isFinite), "\(side.label) · PCM inválido")
        let over = pcm.reduce(0) { $0 + (abs($1) >= 1 ? 1 : 0) }
        if let originalGain {
            // A full-scale source sample must survive original mode without limiting.
            XCTAssertEqual(origin, 0)
            XCTAssertEqual(pcm.count, expected)
            let changed = pcm.indices.first { pcm[$0] != originalGain * SyncProbe.sample($0) }
            XCTAssertNil(changed, "\(side.label) · PCM original alterado")
        } else {
            XCTAssertEqual(over, 0, "\(side.label) · amostras no limite ou acima")
        }
        var offsets = [Int]()
        for tick in 0..<ticks {
            let center = tick * step + step / 2
            let lag = try XCTUnwrap(SyncProbe.lag(in: pcm, at: center, firstSample: origin),
                                    "\(side.label) · marcador ausente no tick \(tick)")
            XCTAssertLessThanOrEqual(abs(lag), SyncProbe.tolerance, "\(side.label) · tick \(tick)")
            offsets.append(lag)
        }
        let low = try XCTUnwrap(offsets.min()), high = try XCTUnwrap(offsets.max())
        XCTAssertLessThanOrEqual(high - low, SyncProbe.tolerance, side.label)
        let peak = pcm.reduce(Float.zero) { max($0, abs($1)) }
        XCTAssertGreaterThan(peak, Float(1000) / 32768, side.label)
        print("\(side.label) 48000 Hz mono · PCM \(pcm.count) · início \(origin) · cauda \(origin + pcm.count - expected) · desvio \(low)...\(high) · pico \(peak) · no limite ou acima \(over)")
        return offsets
    }

    private func compareAudio(_ offsets: [[Int]], ticks: Int) throws {
        XCTAssertEqual(offsets.count, 2)
        let h = try XCTUnwrap(offsets.first), v = try XCTUnwrap(offsets.last)
        XCTAssertEqual(h.count, ticks)
        XCTAssertEqual(v.count, ticks)
        let worst = zip(h, v).map { abs($0 - $1) }.max()
        XCTAssertLessThanOrEqual(try XCTUnwrap(worst), SyncProbe.tolerance, "Desvio entre H e V")
    }

    private func finish(_ recorder: PairRecorder, queue: DispatchQueue) async -> Segment {
        await withCheckedContinuation { continuation in
            queue.sync {
                recorder.finish(reason: nil, problem: nil) { continuation.resume(returning: $0) }
            }
        }
    }

    private func makeDirectory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

extension PairRecorderTests {
    func testPCMContinuityAfterTrimmingOneSampleOverlap() throws {
        for second in [1600, 1599] {
            let starts = [0, second, 3200]
            let packets = try starts.map { try audioPacket(start: 4_800_000 + $0, sampleOffset: $0, marked: true) }
            var input = SyncProbe.Coverage()
            var output = SyncProbe.Coverage()
            var pipeline = try AudioPipeline(format: MicrophoneFormat(packets[0]))
            for packet in packets {
                let relative = Int(CMSampleBufferGetPresentationTimeStamp(packet).value) - 4_800_000
                input.add(start: relative, count: CMSampleBufferGetNumSamples(packet))
                try pipeline.enqueue(packet)
            }
            let begin = CMTime(value: 4_800_000, timescale: 48_000)
            let end = CMTime(value: 4_804_800, timescale: 48_000)
            let drained = try pipeline.drain(from: begin, through: end, final: true, ready: { true }) { packet in
                let time = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(packet), begin)
                let offset = CMTimeConvertScale(time, timescale: 48_000, method: .roundTowardNegativeInfinity)
                output.add(start: Int(offset.value), count: CMSampleBufferGetNumSamples(packet))
            }
            XCTAssertTrue(drained)
            let delta = 1600 - second
            XCTAssertEqual(input.overlaps, delta)
            XCTAssertEqual(input.gaps, delta)
            XCTAssertEqual(output.overlaps, 0)
            XCTAssertEqual(output.gaps, delta)
            XCTAssertEqual(output.frames, 4800 - delta)
            XCTAssertEqual(pipeline.writtenUntil, end)
        }
    }

    func testOverlappingPacketSplitsAtPreviousExclusiveEnd() throws {
        let first = try audioPacket(pts: 100, index: 0)
        let second = try audioPacket(pts: 100 + 1552.0 / 48_000, index: 1)
        var audio = try AudioPipeline(format: MicrophoneFormat(first))
        try audio.enqueue(first)
        try audio.enqueue(second)
        var sizes = [Int]()
        let begin = CMTime(value: 4_800_000, timescale: 48_000)
        let end = CMTime(value: 4_803_152, timescale: 48_000)
        XCTAssertTrue(try audio.drain(from: begin, through: end, final: true,
                                      ready: { true }, write: { sizes.append(CMSampleBufferGetNumSamples($0)) }))
        XCTAssertEqual(sizes, [1600, 1552])
        XCTAssertEqual(audio.writtenUntil, end)
        XCTAssertThrowsError(try audio.enqueue(second))
    }

    func testQuadrantsSurviveAllOrientationsInBothCrops() throws {
        let renderer = try makeRenderer()
        let input = pattern(width: 3840, height: 2160)
        // Lower left, lower right, upper left, upper right. No preview mirroring.
        let colors: [[UInt8]] = [[230, 26, 26], [26, 204, 51], [26, 51, 230], [230, 204, 26]]
        let permutations: [SensorRotation: [Int]] = [
            .up: [0, 1, 2, 3], .right: [1, 3, 0, 2], .down: [3, 2, 1, 0], .left: [2, 0, 3, 1]
        ]
        for (rotation, order) in permutations {
            let frame = try renderer.compose(input, rotation: rotation, profile: .hd30)
            for side in VideoSide.allCases {
                let output = frame[side]
                let size = side.size(for: .hd30)
                XCTAssertEqual(output.extent, CGRect(x: 0, y: 0, width: size.width, height: size.height))
                for i in 0..<4 {
                    let p = Point2(size.width * (i % 2 == 0 ? 0.25 : 0.75), size.height * (i < 2 ? 0.25 : 0.75))
                    let actual = pixel(output, p, renderer: renderer)
                    for component in 0..<3 {
                        XCTAssertEqual(Double(actual[component]), Double(colors[order[i]][component]), accuracy: 10)
                    }
                }
            }
        }
    }

    func testRepeatedFinishDeliversSameResultOncePerCaller() async throws {
        let renderer = try makeRenderer()
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = DispatchQueue(label: "appcam.tests.finish")
        let key = SegmentKey()
        let recorder = try PairRecorder(key: key, directory: folder, profile: .hd30,
                                        firstAudio: audioPacket(pts: 100, index: 0), renderer: renderer, queue: queue)
        let callbacks = expectation(description: "Both callers receive a result")
        callbacks.expectedFulfillmentCount = 2
        callbacks.assertForOverFulfill = true
        queue.sync {
            for _ in 0..<2 {
                recorder.finish(reason: "Teste", problem: nil) { receipt in
                    XCTAssertEqual(receipt.id, key)
                    XCTAssertFalse(receipt.isComplete)
                    callbacks.fulfill()
                }
            }
        }
        await fulfillment(of: [callbacks], timeout: 5)
    }
}

extension PairRecorderTests {
    private func surface(_ width: Int, _ height: Int, tenBit: Bool = false) throws -> CVPixelBuffer {
        let type = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, type, attrs as CFDictionary, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        return try XCTUnwrap(buffer)
    }

    private func fill(_ buffer: CVPixelBuffer) throws {
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        let chroma = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        memset(chroma, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * (h / 2))
        for y in 0..<h {
            memset(base.advanced(by: y * stride), y < h / 2 ? 40 : 150, w / 2)
            memset(base.advanced(by: y * stride + w / 2), y < h / 2 ? 85 : 210, w / 2)
        }
    }

    /// One immutable source per tick. Reusing the same surface while Metal is
    /// working would introduce a duplicate in the fixture itself.
    private func markedSurface(_ width: Int, _ height: Int, tick: Int, pitch: Int) throws -> CVPixelBuffer {
        let buffer = try surface(width, height)
        try fill(buffer)
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw RecordingError.camera("Sem acesso ao padrão de teste.")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        let bytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let code = SyncProbe.word(tick)
        precondition(16 * pitch <= min(width, height) / 2)
        for bit in (0..<16).reversed() {
            let radius = (bit + 1) * pitch
            let value: Int32 = code & (1 << bit) == 0 ? 16 : 235
            for y in (height / 2 - radius)..<(height / 2 + radius) {
                memset(base.advanced(by: y * bytes + width / 2 - radius), value, 2 * radius)
            }
        }
        return buffer
    }

    #if os(macOS)
    func testProResStartupBurstPreservesEveryPTSThroughImmediateStop() async throws {
        try await checkProResBurst(.proRes4K)
    }

    func testVerticalHQPortraitBurst() async throws {
        try await checkProResBurst(.portraitHQ)
    }

    func testDualLTLandscapeAndPortraitBurst() async throws {
        try await checkProResBurst(.landscapeLT)
        try await checkProResBurst(.portraitLT)
    }

    func testDualLTResumesWithMicrophonePacketsAcrossBothBoundaries() async throws {
        for profile in [CaptureProfile.landscapeLT, .portraitLT] {
            try await checkProResBurst(profile, resumeGaps: [1, 97, 900])
        }
    }

    private func checkProResBurst(_ profile: CaptureProfile, resumeGaps: [Int] = []) async throws {
        let renderer = try makeRenderer()
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = DispatchQueue(label: "appcam.tests.prores-burst")
        let key = SegmentKey()
        let sources = try (0..<5).map { try markedSurface(3840, 2160, tick: $0, pitch: 32) }
        let packets = try (0..<5).map { try markerPacket($0) }
        let rotation: SensorRotation = profile == .landscapeLT ? .down : .right
        let recorder = try PairRecorder(key: key, directory: folder, profile: profile,
            firstAudio: packets[0], renderer: renderer, queue: queue, live: true, useCompression: false)
        queue.sync { recorder.observePressure(system: .elevated, camera: .normal) }
        // The entire burst runs in one serial block. No Metal completion can
        // reach the recorder until frames four and five have arrived.
        try queue.sync {
            for i in 0..<5 {
                if i > 0 { try recorder.receiveAudio(packets[i]) }
                let time = CMTime(value: Int64(3000 + i), timescale: 30)
                let input = SensorFrame(pixel: sources[i], pts: time, rotation: rotation)
                try recorder.receiveSensors(SensorPair(first: input, second: nil))
            }
            XCTAssertEqual(recorder.segment.rejectedPairs, 0)
        }
        let count = sources.count + resumeGaps.count
        var skipped = 0
        for (i, gap) in resumeGaps.enumerated() {
            let tick = sources.count + i
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while queue.sync(execute: { recorder.segment.pairs < tick }) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(queue.sync { recorder.segment.pairs }, tick)
            let paused = expectation(description: "LT pause \(i)")
            queue.sync { recorder.pause { paused.fulfill() } }
            await fulfillment(of: [paused], timeout: 4)
            skipped += gap
            let raw = 3000 + tick + skipped
            let surface = try markedSurface(3840, 2160, tick: tick, pitch: 32)
            let frame = SensorFrame(pixel: surface, pts: CMTime(value: Int64(raw), timescale: 30),
                                    rotation: rotation)
            // Only 1600 of these 3200 samples should survive the two cuts.
            let lead = [1, 713, 1599][i % 3]
            let straddling = try [-lead, 1600 - lead].map { delta in
                try audioPacket(start: raw * 1600 + delta, sampleOffset: tick * 1600 + delta, marked: true)
            }
            try queue.sync {
                recorder.resume()
                for packet in straddling { try recorder.receiveAudio(packet) }
                try recorder.receiveSensors(SensorPair(first: frame, second: nil))
            }
        }
        let item = await finish(recorder, queue: queue)
        XCTAssertEqual(item.lossCount, 0)
        XCTAssertEqual(item.pauses ?? 0, resumeGaps.count)
        XCTAssertEqual(item.pairs, count)
        XCTAssertEqual(item.soundPackets, sources.count + resumeGaps.count * 2)
        XCTAssertEqual(item.pressureHistory?.peakSystem, LoadLevel.elevated.rawValue)
        XCTAssertEqual(item.pressureHistory?.peakCamera, 0)
        XCTAssertTrue(item.issues.isEmpty, item.issues.description)
        var offsets = [[Int]]()
        for side in VideoSide.allCases {
            let asset = AVURLAsset(url: folder.appendingPathComponent(key.videoName(side)))
            let video = try await asset.loadTracks(withMediaType: .video)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            XCTAssertEqual(audio.count, 1)
            let track = try XCTUnwrap(video.first)
            let size = try await track.load(.naturalSize)
            let expected = side.size(for: profile)
            XCTAssertEqual(size, CGSize(width: expected.width, height: expected.height))
            let formats = try await track.load(.formatDescriptions)
            let codec = profile.dualLT ? kCMVideoCodecType_AppleProRes422LT : kCMVideoCodecType_AppleProRes422HQ
            XCTAssertEqual(CMFormatDescriptionGetMediaSubType(try XCTUnwrap(formats.first)), codec)
            if profile.dualLT { XCTAssertNil(item.scaledSide) }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            XCTAssertTrue(reader.startReading())
            var times = [Double]()
            while let sample = output.copyNextSampleBuffer() {
                if sample.numSamples > 0 { times.append(sample.presentationTimeStamp.seconds) }
            }
            XCTAssertEqual(reader.status, .completed)
            XCTAssertEqual(times.count, count)
            for (i, time) in times.enumerated() {
                XCTAssertEqual(time, Double(i) / 30, accuracy: 1.0 / 60000)
            }
            let framing = try Framing(sensor: Size2(3840, 2160), rotation: rotation, profile: profile)
            let decoded = try decodedTimes(asset: asset, track: track, side: side, plan: framing[side],
                                           pitch: 32, fps: 30, stride: 1)
            XCTAssertEqual(decoded.count, count)
            offsets.append(try verifySound(asset: asset, track: XCTUnwrap(audio.first), side: side,
                                           ticks: count, fps: 30, originalGain: resumeGaps.isEmpty ? nil : 1))
        }
        try compareAudio(offsets, ticks: count)
    }
    #endif

    func testNativeMetalPlanesForAllQuarterTurnsAndOutputShapes() async throws {
        let renderer = try makeRenderer()
        let planes = try XCTUnwrap(renderer.planes)
        let source = try surface(384, 216)
        try fill(source)
        let reference: [SensorRotation: [UInt8]] = [
            .up: [40, 85, 150, 210], .right: [150, 40, 210, 85],
            .down: [210, 150, 85, 40], .left: [85, 210, 40, 150]
        ]
        for rotation in SensorRotation.allCases {
            let frame = SensorFrame(pixel: source, pts: .zero, rotation: rotation)
            let exact = rotation.orientedSize(frame.size)
            let targets = try [surface(192, 108), surface(108, 192),
                               surface(Int(exact.width), Int(exact.height))]
            let done = expectation(description: "Duas superfícies Metal")
            try planes.submit(targets.map { (frame, $0) }, log: false) { ok in
                XCTAssertTrue(ok)
                done.fulfill()
            }
            await fulfillment(of: [done], timeout: 5)
            for out in targets {
                XCTAssertEqual(CVPixelBufferLockBaseAddress(out, .readOnly), kCVReturnSuccess)
                defer { CVPixelBufferUnlockBaseAddress(out, .readOnly) }
                let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(out, 0)).assumingMemoryBound(to: UInt8.self)
                let w = CVPixelBufferGetWidth(out)
                let h = CVPixelBufferGetHeight(out)
                let stride = CVPixelBufferGetBytesPerRowOfPlane(out, 0)
                let values = [h / 4, h * 3 / 4].flatMap { y in [w / 4, w * 3 / 4].map { x in base[y * stride + x] } }
                XCTAssertEqual(values, reference[rotation])
            }
        }
    }

    func testLiveWriterMaintainsIndependentRealSamplesAndSharedAudio() async throws {
        try await checkLiveWriter(compressed: false)
    }

    func testVideoToolboxPassthroughPreservesIndependentTimestampsAndAudio() async throws {
        try await checkLiveWriter(compressed: true)
    }

    func testPauseCompensatesBothTimestampsAndSharedPCM() async throws {
        try await checkLiveWriter(compressed: false, pauses: [12: 300])
    }

    func testPauseAfterOddTickPreservesEncoderPhaseAndVoice() async throws {
        try await checkLiveWriter(compressed: true, pauses: [13: 300])
    }

    func testRepeatedPausesPreserveMixedCadenceAndAudio() async throws {
        try await checkLiveWriter(compressed: false, pauses: [5: 60, 12: 1800, 17: 3, 21: 301])
    }

    func testStopWhilePausedUsesLastCommittedBoundary() async throws {
        try await checkLiveWriter(compressed: false, pauses: [12: 300], stopAtPause: true)
    }

    func testShiftedVoicePCMPreservesSamplesClockAndInput() throws {
        let signal = try audioPacket(pts: 105, index: 0)
        let level = try XCTUnwrap(AudioMeter.decibels(signal))
        let shifted = try AudioPipeline.shifted(signal, by: CMTime(seconds: 5, preferredTimescale: 48000))
        let output = try VoiceProcessor(MicrophoneFormat(shifted)).apply(shifted)
        XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(signal).seconds, 105)
        XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(output).seconds, 100)
        XCTAssertEqual(CMSampleBufferGetNumSamples(output), 1600)
        XCTAssertEqual(CMSampleBufferGetDuration(output), CMSampleBufferGetDuration(signal))
        XCTAssertEqual(AudioMeter.decibels(signal), level)
        XCTAssertNotEqual(AudioMeter.decibels(output), level)
    }

    @MainActor
    func testPreviewCoalescesDrawsWithoutHoldingStaleFrames() async throws {
        let renderer = try makeRenderer()
        let feed = PreviewFeed()
        let frame = try renderer.compose(pattern(width: 384, height: 216), rotation: .up, profile: .hd30)
        var draws = 0
        let live = feed.observe { draws += 1 }
        let removed = feed.observe { XCTFail("Detached monitor received a redraw") }
        for _ in 0..<90 { feed.publish(frame) }
        feed.remove(removed)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(draws, 1)
        XCTAssertTrue(feed.snapshot()?.horizontal === frame.horizontal)
        feed.publish(nil)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(draws, 2)
        XCTAssertNil(feed.snapshot())
        feed.remove(live)
    }

    func testPairPreviewKeepsContextOutsideRecordedCrop() throws {
        let renderer = try makeRenderer()
        let sensor = try surface(384, 216)
        try fill(sensor)
        let a = SensorFrame(pixel: sensor, pts: .zero, rotation: .right)
        let pair = try renderer.preview(SensorPair(first: a, second: a), profile: .hd30)
        let single = try renderer.preview(SensorPair(first: a, second: nil), profile: .hd30)
        XCTAssertTrue(single.surroundings.isEmpty)
        XCTAssertEqual(pair.horizontal.extent, CGRect(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(pair.vertical.extent, single.vertical.extent)
        let outside = try XCTUnwrap(pair.surroundings[.horizontal])
        XCTAssertGreaterThan(outside.extent.height, pair.horizontal.extent.height)
        XCTAssertEqual(outside.extent.midY, pair.horizontal.extent.midY, accuracy: 0.001)
        XCTAssertEqual(outside.extent.width, 1920, accuracy: 0.001)
    }

    func testHDLandscapeFromUprightSensorHasNoBlackColumns() async throws {
        let renderer = try makeRenderer()
        let planes = try XCTUnwrap(renderer.planes)
        let sensor = try surface(1920, 1080)
        try fill(sensor)
        let out = try surface(1920, 1080)
        var sample = SensorFrame(pixel: sensor, pts: .zero, rotation: .right)
        var settings = FrameAdjustments()
        settings.horizontal.zoom = 0.31640625
        settings.fillOutputs()
        sample.plan = try settings.horizontal.plan(source: sample.rotation.orientedSize(sample.size),
                                                   output: Size2(1920, 1080))
        let done = expectation(description: "Landscape fills the movie")
        try planes.submit([(sample, out)], log: false) { ok in
            XCTAssertTrue(ok)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        guard CVPixelBufferLockBaseAddress(out, .readOnly) == kCVReturnSuccess else {
            return XCTFail("Could not read landscape plane")
        }
        defer { CVPixelBufferUnlockBaseAddress(out, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(out, 0)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(out, 0)
        for y in [0, 540, 1079] {
            for x in [0, 1, 655, 656, 1263, 1264, 1918, 1919] {
                XCTAssertGreaterThan(base[y * stride + x], 16)
            }
        }
    }

    func testMetalIndependentZoomAndBlackMatte() async throws {
        let renderer = try makeRenderer()
        let planes = try XCTUnwrap(renderer.planes)
        let sensor = try surface(384, 216)
        try fill(sensor)
        let h = try surface(192, 108)
        let v = try surface(108, 192)
        var a = SensorFrame(pixel: sensor, pts: .zero, rotation: .up)
        var b = a
        a.plan = try ViewCrop(zoom: 2, center: Point2(0.25, 0.75)).plan(source: a.size, output: Size2(192, 108))
        b.plan = try ViewCrop(zoom: 0.1).plan(source: b.size, output: Size2(108, 192))
        let done = expectation(description: "Duas geometrias")
        try planes.submit([(a, h), (b, v)], log: false) { ok in
            XCTAssertTrue(ok)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        func value(_ out: CVPixelBuffer, _ x: Int, _ y: Int) throws -> UInt8 {
            XCTAssertEqual(CVPixelBufferLockBaseAddress(out, .readOnly), kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(out, .readOnly) }
            let p = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(out, 0)).assumingMemoryBound(to: UInt8.self)
            return p[y * CVPixelBufferGetBytesPerRowOfPlane(out, 0) + x]
        }
        XCTAssertEqual(try value(h, 150, 90), 40)
        XCTAssertEqual(try value(v, 20, 10), 16)
        XCTAssertEqual(try value(v, 20, 82), 40)
        XCTAssertEqual(try value(v, 80, 110), 210)
    }

    private func checkLiveWriter(compressed: Bool, pauses: [Int: Int] = [:], stopAtPause: Bool = false) async throws {
        let renderer = try makeRenderer()
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = DispatchQueue(label: "appcam.tests.native")
        let key = SegmentKey()
        let profile = CaptureProfile(.hd, 60, .hd, 30)
        let recorder = try PairRecorder(key: key, directory: folder, profile: profile,
            firstAudio: markerPacket(0, fps: 60), renderer: renderer, queue: queue, live: true, useCompression: compressed,
            enhanceVoice: !pauses.isEmpty, onFailure: { error in XCTFail(error.localizedDescription) })
        let ticks = stopAtPause ? try XCTUnwrap(pauses.keys.min()) : 24
        var intervalStart = 0
        var offset = 0
        for index in 0..<24 {
            if let gap = pauses[index] {
                let ready = expectation(description: "Writers paused after paired commit")
                queue.sync { recorder.pause { ready.fulfill() } }
                await fulfillment(of: [ready], timeout: 4)
                try queue.sync {
                    try recorder.receiveAudio(markerPacket(index, fps: 60, pause: offset))
                    recorder.cameraDrop(discontinuity: true)
                }
                if stopAtPause { break }
                queue.sync { recorder.resume() }
                offset += gap
                intervalStart = index
            }
            let pts = CMTime(value: Int64(6000 + index + offset), timescale: 60)
            let source = try markedSurface(1920, 1080, tick: index, pitch: 16)
            let frame = SensorFrame(pixel: source, pts: pts, rotation: .right)
            try queue.sync {
                let local = index - intervalStart
                if index > 0 && local % 2 == 0 {
                    try recorder.receiveAudio(markerPacket(index, fps: 60, pause: offset))
                }
                try recorder.receiveSensors(SensorPair(first: frame, second: nil))
            }
            // Wait for the first uncompressed pair to reach both actual writers.
            // A simulator's cold GPU startup can outlast an arbitrary fixed delay.
            if index == 0 && !compressed {
                let deadline = ContinuousClock.now.advanced(by: .seconds(3))
                while !queue.sync(execute: { recorder.hasVideo }) && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertTrue(queue.sync { recorder.hasVideo })
            }
            // Source times remain 60 / 30 regardless of the host's scheduling.
            // A shared CI simulator can stall Metal for longer than any fixed delay,
            // and the live recorder then drops frames by design. Pace on completion.
            try await Task.sleep(for: .milliseconds(index == 0 ? 500 : 90))
            let idle = ContinuousClock.now.advanced(by: .seconds(3))
            while !queue.sync(execute: { recorder.gpuIdle }) && ContinuousClock.now < idle {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let segment = await finish(recorder, queue: queue)
        XCTAssertEqual(segment.written.count, 2)
        XCTAssertEqual(segment.pauses ?? 0, stopAtPause ? 0 : pauses.count)
        XCTAssertEqual(segment.duration, Double(ticks) / 60, accuracy: 0.0001)
        // Each 1600-sample packet spans two ticks. A cut at an odd
        // interval length trims the last packet before the next resume.
        let bounds = [0] + pauses.keys.filter { $0 < ticks }.sorted() + [ticks]
        let packets = zip(bounds, bounds.dropFirst()).reduce(0) { $0 + ($1.1 - $1.0 + 1) / 2 }
        XCTAssertEqual(segment.soundPackets, packets)
        XCTAssertEqual(segment.horizontalFrames, ticks)
        XCTAssertEqual(segment.verticalFrames, ticks / 2)
        XCTAssertEqual(segment.encoding?.direct, compressed)
        XCTAssertEqual(segment.encoding?.compressionErrors, 0)
        if compressed {
            XCTAssertTrue((1...RealtimeEncoder.maxPending).contains(segment.encoding?.peakPending ?? 0))
        }
        XCTAssertEqual(segment.lossCount, 0, "GPU \(segment.droppedByGPU ?? 0), encoder \(segment.droppedByEncoder ?? 0), \(String(describing: segment.encoding))")
        XCTAssertTrue(segment.issues.isEmpty, segment.issues.joined())
        var offsets = [[Int]]()
        for side in VideoSide.allCases {
            let asset = AVURLAsset(url: folder.appendingPathComponent(key.videoName(side)))
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            let video = try XCTUnwrap(videoTracks.first)
            let audio = try XCTUnwrap(audioTracks.first)
            let range = try await audio.load(.timeRange)
            let vRange = try await video.load(.timeRange)
            XCTAssertEqual(range.start.seconds, vRange.start.seconds, accuracy: 1.0 / 30)
            XCTAssertEqual(range.end.seconds, vRange.end.seconds, accuracy: 1.0 / 30)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
            reader.add(output)
            XCTAssertTrue(reader.startReading())
            var pts = [Double]()
            while let sample = output.copyNextSampleBuffer() {
                try VideoSampleTimes.forEach(in: sample) { pts.append($0) }
            }
            XCTAssertEqual(reader.status, .completed)
            XCTAssertEqual(pts.count, side == .horizontal ? ticks : ticks / 2)
            XCTAssertEqual(pts.count, Set(pts).count)
            for (index, time) in pts.enumerated() {
                XCTAssertEqual(time, Double(index) / Double(profile[side].fps), accuracy: 0.0001)
            }
            let framing = try Framing(sensor: Size2(1920, 1080), rotation: .right, profile: profile)
            let step = 60 / profile[side].fps
            let decoded = try decodedTimes(asset: asset, track: video, side: side, plan: framing[side],
                                           pitch: 16, fps: 60, stride: step)
            XCTAssertEqual(decoded.count, ticks / step)
            offsets.append(try verifySound(asset: asset, track: audio, side: side, ticks: ticks, fps: 60))
        }
        try compareAudio(offsets, ticks: ticks)
    }

    func testCalibrationCompatibilityDoesNotEnableUnknownBuildsOrOldLT() {
        XCTAssertTrue(EncoderSurvey.accepts(build: "6", current: "9", pro: false))
        XCTAssertFalse(EncoderSurvey.accepts(build: "6", current: "9", pro: true))
        for old in ["7", "8", "9"] {
            XCTAssertTrue(EncoderSurvey.accepts(build: old, current: "9", pro: true))
        }
        XCTAssertFalse(EncoderSurvey.accepts(build: "9", current: "8", pro: true))
        XCTAssertFalse(EncoderSurvey.accepts(build: "9", current: "10", pro: false))
        XCTAssertFalse(EncoderSurvey.accepts(build: "5", current: "9", pro: false))
    }

    func testLTNeedsHeadroomAndASeparatePacedResult() {
        var survey = EncoderSurvey()
        var fast = EncoderRun(plan: .hevcLT422, dual: false, status: "complete", hardware: true,
                              framesH: 120, framesV: 120, seconds: 1.65, paced: false)
        var paced = fast
        paced.paced = true
        paced.seconds = 2.01
        survey.runs = [fast]
        XCTAssertNil(survey.proPlan)
        survey.runs.append(paced)
        XCTAssertEqual(survey.proPlan, .hevcLT422)
        XCTAssertNil(survey.choice(dual: false))
        fast.seconds = 1.95
        survey.runs = [fast, paced]
        XCTAssertNil(survey.proPlan)
        fast.seconds = 1.45
        paced.hardware = false
        survey.runs = [fast, paced]
        XCTAssertNil(survey.proPlan)
        XCTAssertEqual(EncoderPlan.hevcLT422.codec(.vertical), kCMVideoCodecType_AppleProRes422LT)
        XCTAssertEqual(MovieChannel.codec(.mixedPro, side: .horizontal), .hevc)
        XCTAssertNil(MovieChannel.settings(.mixedPro, side: .vertical)[AVVideoCompressionPropertiesKey])
    }

    func testMetalConvertsSDRTo422WithoutChangingVideoRange() async throws {
        let renderer = try makeRenderer()
        let planes = try XCTUnwrap(renderer.planes)
        let source = try surface(192, 108)
        try fill(source)
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        var pixel: CVPixelBuffer?
        let code = CVPixelBufferCreate(kCFAllocatorDefault, 108, 192, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
                                       attrs as CFDictionary, &pixel)
        XCTAssertEqual(code, kCVReturnSuccess)
        let dst = try XCTUnwrap(pixel)
        let done = expectation(description: "SDR 4:2:0 to 4:2:2")
        try planes.submit([(SensorFrame(pixel: source, pts: .zero, rotation: .right), dst)], log: false) { ok in
            XCTAssertTrue(ok)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertFalse(PlaneRenderer.hasLog(dst))
        XCTAssertEqual(CVPixelBufferLockBaseAddress(dst, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(dst, .readOnly) }
        let y = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(dst, 0)).assumingMemoryBound(to: UInt16.self)
        let uv = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(dst, 1)).assumingMemoryBound(to: UInt16.self)
        XCTAssertEqual(Int(y[18] >> 6), 150 * 4, accuracy: 1)
        XCTAssertEqual(Int(y[90] >> 6), 40 * 4, accuracy: 1)
        XCTAssertEqual(Int(uv[23] >> 6), 128 * 4, accuracy: 1)
        XCTAssertEqual(CVPixelBufferGetHeightOfPlane(dst, 1), 192)
    }

    func testCalibrationRejectsSoftwarePartialAndOverheatedRuns() {
        var survey = EncoderSurvey()
        func record(_ plan: EncoderPlan, _ seconds: Double) -> EncoderRun {
            EncoderRun(plan: plan, dual: false, status: "complete", hardware: true, framesH: 120,
                       framesV: 120, seconds: seconds)
        }
        var software = record(.avcPeak, 0.6)
        software.hardware = false
        var partial = record(.hevcAVC, 1)
        partial.framesV = 107
        var hot = record(.avcHEVC, 0.8)
        hot.thermal = 2
        survey.runs = [software, partial, hot, record(.original, 2.4)]
        XCTAssertNil(survey.choice(dual: false))
        XCTAssertTrue(survey.overloaded.isEmpty)
        survey.runs.append(record(.hevcAVC, 2.2))
        XCTAssertEqual(survey.overloaded, [CaptureProfile(.uhd, 60, .hd, 60).label])
        survey.runs.append(record(.hevcPeak, 1.65))
        XCTAssertTrue(survey.overloaded.isEmpty)
        survey.runs.append(record(.lowAVC, 1.6))
        XCTAssertEqual(survey.choice(dual: false), .hevcPeak)
        survey.runs.append(record(.avcPeak, 1.2))
        XCTAssertEqual(survey.choice(dual: false), .avcPeak)
        XCTAssertNil(survey.choice(dual: true))
    }

    func testMeasuredPlansKeepTheCodecForEachSide() {
        XCTAssertEqual(EncoderPlan.hevcAVC.codec(.horizontal), kCMVideoCodecType_HEVC)
        XCTAssertEqual(EncoderPlan.hevcAVC.codec(.vertical), kCMVideoCodecType_H264)
        XCTAssertEqual(EncoderPlan.avcHEVC.codec(.horizontal), kCMVideoCodecType_H264)
        XCTAssertEqual(EncoderPlan.avcHEVC.codec(.vertical), kCMVideoCodecType_HEVC)
        XCTAssertTrue(EncoderPlan.lowHEVC.lowLatency)
        XCTAssertFalse(EncoderPlan.hevcPeak.lowLatency)
    }

    func testOnlySustainedMeasuredRejectionsRestrictAProfile() {
        let track = TrialTrack(width: 3840, height: 2160, frames: 180, fps: 45, seconds: 4,
                               startDeltaMs: 0, endDeltaMs: 0, maxFrameGapMs: 50, timestampsIncrease: true)
        var result = TrialResult(profile: "4K", status: "review", primary: track, secondary: track)
        result.sensorIntervalsMissing = 1
        XCTAssertFalse(result.sustainedOverload)
        result.writerDrops = 60
        XCTAssertTrue(result.sustainedOverload)
        result.thermal = LoadLevel.serious.rawValue
        XCTAssertFalse(result.sustainedOverload)
        result.thermal = 0
        result.secondary = nil
        XCTAssertFalse(result.sustainedOverload)
    }

    func testEncoderSelectionUsesOneCodecFamilyForFastUHD() {
        let mixed = CaptureProfile(.uhd, 60, .hd, 60)
        XCTAssertTrue(RealtimeEncoder.preferred(mixed))
        XCTAssertEqual(MovieChannel.codec(mixed, side: .horizontal), .hevc)
        XCTAssertEqual(MovieChannel.codec(mixed, side: .vertical), .hevc)
        XCTAssertFalse(RealtimeEncoder.preferred(.mixed30))
        XCTAssertFalse(RealtimeEncoder.preferred(CaptureProfile(.uhd, 50, .hd, 50)))
        XCTAssertFalse(RealtimeEncoder.preferred(.hd60))
        XCTAssertTrue(RealtimeEncoder.preferred(.uhd60))
    }

    func testLogRequiresRealTenBitSignalAndTag() throws {
        let eight = try surface(192, 108)
        let ten = try surface(192, 108, tenBit: true)
        XCTAssertFalse(PlaneRenderer.hasLog(eight))
        XCTAssertFalse(PlaneRenderer.hasLog(ten))
        XCTAssertThrowsError(try PlaneRenderer.tag(ten, like: eight, log: true))
        if #available(iOS 17.2, *) {
            CVBufferSetAttachment(ten, kCVImageBufferLogTransferFunctionKey,
                                  kCVImageBufferLogTransferFunction_AppleLog, .shouldPropagate)
            XCTAssertTrue(PlaneRenderer.hasLog(ten))
            let out = try surface(108, 192, tenBit: true)
            try PlaneRenderer.tag(out, like: ten, log: true)
            XCTAssertTrue(PlaneRenderer.hasLog(out))
        }
    }

    func test422LogTagRequiresTenBitsAndIsPreservedByMetal() async throws {
        guard #available(iOS 17.2, *) else { return }
        let renderer = try makeRenderer()
        let planes = try XCTUnwrap(renderer.planes)
        var pixel: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        let code = CVPixelBufferCreate(kCFAllocatorDefault, 192, 108, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
                                       attrs as CFDictionary, &pixel)
        XCTAssertEqual(code, kCVReturnSuccess)
        let src = try XCTUnwrap(pixel)
        XCTAssertFalse(PlaneRenderer.hasLog(src))
        CVBufferSetAttachment(src, kCVImageBufferLogTransferFunctionKey,
                              kCVImageBufferLogTransferFunction_AppleLog, .shouldPropagate)
        XCTAssertTrue(PlaneRenderer.hasLog(src))
        XCTAssertEqual(CVPixelBufferLockBaseAddress(src, []), kCVReturnSuccess)
        for plane in 0...1 {
            let start = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(src, plane))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(src, plane)
            let height = CVPixelBufferGetHeightOfPlane(src, plane)
            for row in 0..<height {
                let values = start.advanced(by: row * stride).assumingMemoryBound(to: UInt16.self)
                for x in 0..<192 { values[x] = UInt16(plane == 0 ? 384 : (row % 2 == 0 ? 128 : 896)) << 6 }
            }
        }
        CVPixelBufferUnlockBaseAddress(src, [])
        let out = try surface(192, 108, tenBit: true)
        let done = expectation(description: "10-bit 4:2:2 to 4:2:0")
        try planes.submit([(SensorFrame(pixel: src, pts: .zero, rotation: .up), out)], log: true) { success in
            XCTAssertTrue(success)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertTrue(PlaneRenderer.hasLog(out))
        XCTAssertEqual(CVPixelBufferLockBaseAddress(out, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(out, .readOnly) }
        let luma = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(out, 0)).assumingMemoryBound(to: UInt16.self)
        let chroma = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(out, 1)).assumingMemoryBound(to: UInt16.self)
        XCTAssertEqual(Int(luma[34] >> 6), 384, accuracy: 1)
        XCTAssertEqual(Int(chroma[34] >> 6), 512, accuracy: 2)
        XCTAssertEqual(Int(chroma[35] >> 6), 512, accuracy: 2)
    }

    func testMicMeterUsesSignalAndMixedEncoderSettings() throws {
        let level = try XCTUnwrap(AudioMeter.decibels(audioPacket(pts: 10, index: 0)))
        XCTAssertEqual(level, -13.98, accuracy: 0.1)
        let p = CaptureProfile(.uhd, 50, .hd, 25, quality: .high)
        for side in VideoSide.allCases {
            let settings = MovieChannel.settings(p, side: side)
            let c = try XCTUnwrap(settings[AVVideoCompressionPropertiesKey] as? [String: Any])
            XCTAssertEqual(c[AVVideoExpectedSourceFrameRateKey] as? Int, p[side].fps)
            XCTAssertEqual(c[AVVideoAverageBitRateKey] as? Int, p[side].bitRate(.high))
            XCTAssertEqual(settings[AVVideoWidthKey] as? Int, side == .horizontal ? 3840 : 1080)
            XCTAssertEqual(settings[AVVideoHeightKey] as? Int, side == .horizontal ? 2160 : 1920)
        }
    }
}

extension PairRecorderTests {
    func testCapacityResearchCannotEnableProductionFromProxyOrDualUHD() {
        var survey = EncoderSurvey()
        for (plan, dual) in [(EncoderPlan.hevcProxy, false), (.hevcLT, true)] {
            for paced in [true, false] {
                survey.runs.append(EncoderRun(plan: plan, dual: dual, status: "complete", hardware: true,
                    framesH: 120, framesV: 120, seconds: paced ? 2 : 1.4, paced: paced))
            }
        }
        XCTAssertNil(survey.proPlan)
        XCTAssertNil(survey.choice(dual: true))
        XCTAssertTrue(survey.overloaded.isEmpty)
        XCTAssertEqual(EncoderPlan.hevcProxy.codec(.vertical), kCMVideoCodecType_AppleProRes422Proxy)
    }
}

#if os(iOS)
extension PairRecorderTests {
    func testMotionPolicyHonorsFormatAndAvoidsCinematicLatencyOnFastAndDualModes() {
        var available: [AVCaptureVideoStabilizationMode] = [.standard, .cinematic, .cinematicExtended]
        func select(_ p: CaptureProfile, _ intensity: MotionIntensity, multi: Bool = false) -> AVCaptureVideoStabilizationMode {
            CameraHardware.preferredStabilizer(available, profile: p, multi: multi, motion: intensity)
        }
        XCTAssertEqual(select(.mixed30, .calm), .standard)
        XCTAssertEqual(select(.mixed30, .moving), .cinematic)
        XCTAssertEqual(select(.mixed30, .strong), .cinematicExtended)
        XCTAssertEqual(select(.hd30, .strong, multi: true), .standard)
        XCTAssertEqual(select(.mixedPro, .strong), .standard)
        XCTAssertEqual(select(CaptureProfile(.uhd, 30, .hd, 30, log: true), .strong), .standard)
        if #available(iOS 26, *) {
            available.append(.lowLatency)
            XCTAssertEqual(select(.hd30, .calm), .lowLatency)
            XCTAssertEqual(select(.hd30, .strong), .lowLatency)
            XCTAssertEqual(select(.mixed30, .moving), .lowLatency)
            XCTAssertEqual(select(.mixedPro, .strong), .lowLatency)
            XCTAssertEqual(select(.hd30, .strong, multi: true), .lowLatency)
        }
        available = []
        XCTAssertEqual(select(.mixed30, .strong), .off)
    }

    func testSoundOptionsMixWithoutForcingHeadsetVoiceProfile() {
        for input in MicrophoneChoice.allCases {
            let options = input.options
            XCTAssertTrue(options.contains(.mixWithOthers))
            XCTAssertTrue(options.contains(.allowBluetoothA2DP))
            XCTAssertTrue(options.contains(.defaultToSpeaker))
            if #available(iOS 26, *) {
                XCTAssertEqual(options.contains(.bluetoothHighQualityRecording), input == .bluetooth)
                XCTAssertEqual(input.mode, input == .bluetooth ? .default : .videoRecording)
            }
            XCTAssertFalse(options.contains(.duckOthers))
            XCTAssertFalse(options.contains(.interruptSpokenAudioAndMixWithOthers))
            XCTAssertEqual(options.contains(.allowBluetoothHFP), input == .bluetooth)
        }
        XCTAssertEqual(MicrophoneChoice.classify(.usbAudio), .external)
        XCTAssertEqual(MicrophoneChoice.classify(.headsetMic), .external)
        XCTAssertEqual(MicrophoneChoice.classify(.builtInMic), .builtIn)
        XCTAssertEqual(MicrophoneChoice.classify(.bluetoothHFP), .bluetooth)
    }

    @MainActor
    func testHDRecordsCompareMeasuredFilesAndRejectStaleSuggestions() throws {
        let plan = HDPlan(cameras: .pair, rate: .sixty)
        let step = try XCTUnwrap(plan.steps.first)
        let track = TrialTrack(width: 1920, height: 1080, frames: 3600, fps: 60, seconds: 60,
            startDeltaMs: 0, endDeltaMs: 0, maxFrameGapMs: 16.67, timestampsIncrease: true,
            codec: kCMVideoCodecType_H264, startMs: 0)
        let portrait = TrialTrack(width: 1080, height: 1920, frames: 3600, fps: 60, seconds: 60,
            startDeltaMs: 0, endDeltaMs: 0, maxFrameGapMs: 16.67, timestampsIncrease: true,
            codec: kCMVideoCodecType_H264, startMs: 0)
        var sample = TrialResult(profile: step.profile.label, status: "passed", primary: track, secondary: portrait)
        sample.maxPairSkewMS = 0
        sample.verifiedProfile = true
        sample.matchedPCMPeak = 0.7
        sample.pauseCount = 0
        sample.timeGapsInAudio = 0
        sample.encoding = EncoderMetrics()
        sample.hardwareCost = 0.6
        sample.pressureCost = 0.5
        func row(_ power: Bool = false) -> HDRecord {
            HDRecord(run: UUID(), step: step, measured: sample, cancelled: false, power: power)
        }
        let a = row()
        let b = row()
        XCTAssertTrue(b.confirmed(in: [a]))
        XCTAssertFalse(row(true).confirmed(in: [a]))
        XCTAssertEqual(HDRecord.recommendations([a, b], for: plan).first?.id, b.id)
        sample.secondary?.codec = kCMVideoCodecType_HEVC
        XCTAssertFalse(row().evidence.passed)
        sample.secondary?.codec = kCMVideoCodecType_H264
        sample.maxPairSkewMS = 30
        let bad = row()
        XCTAssertFalse(bad.evidence.passed)
        XCTAssertTrue(HDRecord.recommendations([a, b, bad], for: plan).isEmpty)
        XCTAssertFalse(row().confirmed(in: [a, b, bad]))
    }

    func testHDCalibrationKeepsExactRoutesAndProfiles() {
        for layout in OutputLayout.allCases {
            let plan = HDPlan(seconds: 3600, layout: layout, pause: true)
            let steps = TrialStep.calibration(plan)
            XCTAssertEqual(steps.map(\.profile), plan.steps.map(\.profile))
            XCTAssertEqual(steps.map(\.route.id), ["main-single", "main-front", "main-single", "main-front"])
            XCTAssertTrue(steps.allSatisfy { $0.pause && $0.seconds == 3600 && !$0.exerciseCrop })
            for step in steps {
                for side in VideoSide.allCases {
                    XCTAssertEqual(MovieChannel.codec(step.profile, side: side), .h264)
                }
            }
        }
    }

    func testOnDeviceTrialOnlyUsesRequestedProfilesAndRealDurations() {
        let suite = TrialStep.steps(for: "full")
        XCTAssertTrue(TrialStep.steps(for: "unknown").isEmpty)
        XCTAssertEqual(suite.filter { $0.seconds == 60 }.map(\.profile.fps), [30, 50, 60])
        XCTAssertEqual(suite.filter { $0.seconds > 60 }.map(\.seconds), [300, 900, 1800])
        XCTAssertTrue(suite.filter { $0.seconds > 60 }.allSatisfy { $0.profile == .mixedPro && $0.route == .rear })
        XCTAssertTrue(suite.contains { $0.route.primary == .front && $0.exerciseCrop })
        XCTAssertTrue(suite.contains { $0.route.secondary == .front && $0.exerciseCrop })
        XCTAssertTrue(suite.contains { $0.route.secondary == .ultra && $0.exerciseCrop })
        XCTAssertTrue(suite.contains { $0.pause })
        XCTAssertFalse(suite.contains { $0.profile == .uhd60 })
    }

    func testMeasuredHistogramReadsReal420AndTenBitPlanes() throws {
        for tenBit in [false, true] {
            let buffer = try surface(96, 64, tenBit: tenBit)
            XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            for y in 0..<64 {
                let row = base.advanced(by: y * stride)
                if tenBit {
                    for x in 0..<96 {
                        row.storeBytes(of: UInt16(126 << 8), toByteOffset: x * 2, as: UInt16.self)
                    }
                } else { memset(row, 126, 96) }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let value = try XCTUnwrap(SceneAnalysis.measure(buffer))
            XCTAssertEqual(value.average, 110.0 / 219.0, accuracy: 0.001)
            XCTAssertEqual(value.display.filter { $0 > 0 }.count, 1)
        }
    }

    func testSignalLossOnlyRestoresSDRInIdlePreview() {
        XCTAssertEqual(CameraPhase.ready.signalLoss(hasTake: false, hasRecorder: false, draining: false), .restoreSDR)
        XCTAssertEqual(CameraPhase.ready.signalLoss(hasTake: false, hasRecorder: true, draining: false), .ignore)
        for phase in [CameraPhase.arming, .recording, .pausing, .paused, .resuming] {
            XCTAssertEqual(phase.signalLoss(hasTake: true, hasRecorder: true, draining: false), .stopTake)
            XCTAssertEqual(phase.signalLoss(hasTake: true, hasRecorder: true, draining: true), .ignore)
        }
        for phase in [CameraPhase.closing, .checking, .adapting, .configuring] {
            XCTAssertEqual(phase.signalLoss(hasTake: true, hasRecorder: true, draining: false), .ignore)
        }
    }

    @MainActor
    func testProjectStoreOnlyPublishesDurableChanges() throws {
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let parent = folder.appendingPathComponent("index")
        let file = parent.appendingPathComponent("Projects.json")
        let store = ProjectStore(file: file)
        let take = UUID()
        store.begin(take: take)
        XCTAssertNil(store.book.entry(take))
        XCTAssertNotNil(store.warning)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        store.begin(take: take)
        XCTAssertNil(store.warning)
        XCTAssertNotNil(ProjectStore(file: file).book.entry(take))

        let backup = parent.appendingPathComponent("old.json")
        try FileManager.default.moveItem(at: file, to: backup)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let locked = ProjectStore(file: file)
        XCTAssertTrue(locked.readBlocked)
        locked.change { _ in XCTFail("Editing a locked index") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.path), [])
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: backup, to: file)
        locked.retryRead()
        XCTAssertFalse(locked.readBlocked)
        XCTAssertNotNil(locked.book.entry(take))
    }

    @MainActor
    func testProjectStorePreservesInvalidBytes() throws {
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Projects.json")
        let bytes = Data("invalid index".utf8)
        try bytes.write(to: file)
        let store = ProjectStore(file: file)
        XCTAssertFalse(store.readBlocked)
        XCTAssertNotNil(store.warning)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("Projects-damaged-") })
        store.begin(take: UUID())
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
        XCTAssertNil(store.warning)
    }

    @MainActor
    func testUnreadableReceiptCannotConfirmPhotosOrHideDeletionWarning() async throws {
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = SegmentKey()
        let receipt = SegmentFiles.receipt(key, in: folder)
        try FileManager.default.createDirectory(at: receipt, withIntermediateDirectories: false)
        for side in VideoSide.allCases {
            try Data(side.id.utf8).write(to: folder.appendingPathComponent(key.videoName(side)))
        }

        let parts = try await SegmentStore.shared.load(in: folder)
        let part = try XCTUnwrap(parts.first)
        XCTAssertEqual(part.id, key)
        XCTAssertTrue(part.playable.isEmpty)
        XCTAssertFalse(part.inspected)
        XCTAssertTrue(try XCTUnwrap(TakeDeletion(takes: [key.take], segments: parts)).needsWarning)
        XCTAssertEqual(MediaLibrary.originalSaveMessage(for: key, in: parts),
                       "Vídeos indisponíveis. Não foi possível confirmar a cópia em Fotos.")
        XCTAssertTrue(try receipt.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        for side in VideoSide.allCases {
            XCTAssertEqual(part.exported[side], .uncertain)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(key.videoName(side))),
                           Data(side.id.utf8))
        }
    }

    @MainActor
    func testOriginalSaveMessageUsesOnlyTheCurrentPart() {
        var part = Segment(id: SegmentKey(), created: Date(), profile: .hd30)
        part.playable = [.horizontal]
        part.exported[.horizontal] = .saved
        let partial = MediaLibrary.originalSaveMessage(for: part.id, in: [part])
        XCTAssertTrue(partial.contains("1 de 2"))
        part.playable.append(.vertical)
        part.exported[.vertical] = .saved
        let saved = MediaLibrary.originalSaveMessage(for: part.id, in: [part])
        XCTAssertTrue(saved.contains("dois vídeos"))
        XCTAssertNotEqual(saved, MediaLibrary.originalSaveMessage(for: part.id.next, in: [part]))
        part.exported[.horizontal] = .pending
        part.exported[.vertical] = .uncertain
        XCTAssertNotEqual(saved, MediaLibrary.originalSaveMessage(for: part.id, in: [part]))
    }

    func testLibraryIsolatesCorruptLegacyIndexAndKeepsOrphan() async throws {
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let legacy = try XCTUnwrap(SegmentKey(name: "AppCam_\(UUID().uuidString)_1"))
        let orphan = SegmentKey()
        let corrupt = Data("invalid index".utf8)
        try corrupt.write(to: SegmentFiles.receipt(legacy, in: folder))
        for id in [legacy, orphan] {
            try Data().write(to: folder.appendingPathComponent(id.videoName(.vertical)))
        }
        let records = try await SegmentStore.shared.load(in: folder)
        XCTAssertEqual(Set(records.map(\.id)), [legacy, orphan])
        XCTAssertTrue(records.allSatisfy { !$0.isComplete && $0.playable.isEmpty && $0.exported[.vertical] == .uncertain })
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("backup-") })
        XCTAssertEqual(try Data(contentsOf: backup), corrupt)
        let again = try await SegmentStore.shared.load(in: folder)
        XCTAssertEqual(again.count, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("backup-") }.count, 1)
    }
}
#endif
