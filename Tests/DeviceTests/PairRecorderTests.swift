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
            let sampleIndex = index * count + sample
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
            presentationTimeStamp:CMTime(seconds:pts,preferredTimescale:48000),decodeTimeStamp:.invalid)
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
        let renderer = try makeRenderer()
        let queue = DispatchQueue(label: "appcam.tests.pair")
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = SegmentKey()
        let recorder = try PairRecorder(key: key, directory: folder, profile: .hd30,
                                        firstAudio: audioPacket(pts: 100, index: 0), renderer: renderer, queue: queue)
        let base = pattern(width: 3840, height: 2160)
        // A stabilized callback can deliver a pre-take picture after audio.
        let early = try renderer.compose(base, rotation: .up, profile: .hd30)
        try queue.sync {
            try recorder.receiveVideo(early, at: CMTime(value: 2999, timescale: 30),
                                      duration: CMTime(value: 1, timescale: 30))
            XCTAssertFalse(recorder.hasVideo)
        }
        let count = 18
        for index in 0..<count {
            let time = CMTime(value: Int64(3000 + index), timescale: 30)
            let mark = CIImage(color: index.isMultiple(of: 2) ? .white : .black)
                .cropped(to: CGRect(x: 1800, y: 960, width: 240, height: 240))
            let frame = try renderer.compose(mark.composited(over: base), rotation: .up, profile: .hd30)
            let packet = try audioPacket(pts: time.seconds, index: index)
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
        XCTAssertEqual(result.duration, 0.6, accuracy: 1.0 / 60_000)
        var timelines: [[CMTime]] = []
        for side in VideoSide.allCases {
            let asset = AVURLAsset(url: folder.appendingPathComponent(key.videoName(side)))
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            XCTAssertEqual(videoTracks.count, 1)
            XCTAssertEqual(audioTracks.count, 1)
            let video = try XCTUnwrap(videoTracks.first)
            let audio = try XCTUnwrap(audioTracks.first)
            let size = try await video.load(.naturalSize)
            let target = side.size(for: .hd30)
            XCTAssertEqual(size, CGSize(width: target.width, height: target.height))
            let sound = try await audio.load(.timeRange)
            let picture = try await video.load(.timeRange)
            XCTAssertEqual(picture.start.seconds, 0, accuracy: 0.001)
            XCTAssertEqual(sound.start.seconds, picture.start.seconds, accuracy: 1.0 / 30)
            XCTAssertEqual(sound.end.seconds, picture.end.seconds, accuracy: 1.0 / 30)
            let times = try decodedTimes(asset: asset, track: video, side: side, renderer: renderer)
            XCTAssertEqual(times.count, count)
            timelines.append(times)
            try verifySound(asset: asset, track: audio)
        }
        XCTAssertEqual(timelines.first, timelines.last)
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
        XCTAssertEqual(pair.duration, 0.6, accuracy: 1.0 / 30)
        XCTAssertTrue(pair.issues.isEmpty, pair.issues.description)
        XCTAssertFalse(pair.isComplete)
        let canExport = await SegmentStore.shared.autoExport(pair)
        XCTAssertFalse(canExport)
        #endif
    }

    private func decodedTimes(asset: AVAsset, track: AVAssetTrack, side: VideoSide,
                              renderer: ImageRenderer) throws -> [CMTime] {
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
            let image = CIImage(cvPixelBuffer: pixels)
            let center = side.size(for: .hd30).center
            let rgba = pixel(image, center, renderer: renderer)
            if times.count.isMultiple(of: 2) { XCTAssertGreaterThan(rgba[0], 200) }
            else { XCTAssertLessThan(rgba[0], 45) }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            XCTAssertEqual(pts.seconds, Double(times.count) / 30, accuracy: 1.0 / 60_000)
            times.append(pts)
        }
        XCTAssertEqual(reader.status, .completed)
        return times
    }

    private func verifySound(asset: AVAsset, track: AVAssetTrack) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw RecordingError.audio("Sem leitor de som.") }
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var peak = 0
        var sampleCount = 0
        while let packet = output.copyNextSampleBuffer() {
            let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(packet))
            let bytes = CMBlockBufferGetDataLength(block)
            var pcm = [Int16](repeating: 0, count: bytes / 2)
            let code = pcm.withUnsafeMutableBytes { region in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: region.baseAddress!)
            }
            XCTAssertEqual(code, noErr)
            peak = max(peak, pcm.map { abs(Int($0)) }.max() ?? 0)
            sampleCount += pcm.count
        }
        XCTAssertGreaterThan(peak, 1_000)
        XCTAssertEqual(Double(sampleCount) / 48_000, 0.6, accuracy: 1.0 / 30)
        XCTAssertEqual(reader.status, .completed)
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
            let targets = try [surface(192, 108), surface(108, 192)]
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

    func testPauseCompensatesBothTimestampsAndSharedAAC() async throws {
        try await checkLiveWriter(compressed: false, pauseAt: 12)
    }

    func testPauseAfterOddTickPreservesEncoderPhaseAndVoice() async throws {
        try await checkLiveWriter(compressed: true, pauseAt: 13)
    }

    func testStopWhilePausedUsesLastCommittedBoundary() async throws {
        try await checkLiveWriter(compressed: false, pauseAt: 12, stopAtPause: true)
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

    private func checkLiveWriter(compressed: Bool, pauseAt: Int? = nil, stopAtPause: Bool = false) async throws {
        let renderer = try makeRenderer()
        let folder = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = DispatchQueue(label: "appcam.tests.native")
        let key = SegmentKey()
        let profile = CaptureProfile(.hd, 60, .hd, 30)
        let recorder = try PairRecorder(key: key, directory: folder, profile: profile,
            firstAudio: audioPacket(pts: 100, index: 0), renderer: renderer, queue: queue, live: true, useCompression: compressed,
            enhanceVoice: pauseAt != nil, onFailure: { error in XCTFail(error.localizedDescription) })
        let source = try surface(1920, 1080)
        try fill(source)
        let ticks = stopAtPause ? 12 : 24
        var offset = 0
        for index in 0..<24 {
            if index == pauseAt {
                let ready = expectation(description: "Writers paused after paired commit")
                queue.sync { recorder.pause { ready.fulfill() } }
                await fulfillment(of: [ready], timeout: 4)
                try queue.sync {
                    try recorder.receiveAudio(audioPacket(pts: 102, index: index))
                    recorder.cameraDrop(discontinuity: true)
                }
                if stopAtPause { break }
                queue.sync { recorder.resume() }
                offset = 300
            }
            let pts = CMTime(value: Int64(6000 + index + offset), timescale: 60)
            let frame = SensorFrame(pixel: source, pts: pts, rotation: .right)
            try queue.sync {
                let local = offset == 0 ? index : index - (pauseAt ?? 0)
                if index > 0 && local % 2 == 0 { try recorder.receiveAudio(audioPacket(pts: pts.seconds, index: index / 2)) }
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
        XCTAssertEqual(segment.pauses ?? 0, pauseAt != nil && !stopAtPause ? 1 : 0)
        XCTAssertEqual(segment.duration, Double(ticks) / 60, accuracy: 0.0001)
        XCTAssertEqual(segment.soundPackets, ticks / 2 + (pauseAt == 13 ? 1 : 0))
        XCTAssertEqual(segment.horizontalFrames, ticks)
        XCTAssertEqual(segment.verticalFrames, ticks / 2)
        XCTAssertEqual(segment.encoding?.direct, compressed)
        XCTAssertEqual(segment.encoding?.compressionErrors, 0)
        if compressed {
            XCTAssertTrue((1...RealtimeEncoder.maxPending).contains(segment.encoding?.peakPending ?? 0))
        }
        XCTAssertEqual(segment.lossCount, 0, "GPU \(segment.droppedByGPU ?? 0), encoder \(segment.droppedByEncoder ?? 0), \(String(describing: segment.encoding))")
        XCTAssertTrue(segment.issues.isEmpty, segment.issues.joined())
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
        }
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
