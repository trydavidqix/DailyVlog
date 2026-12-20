import XCTest
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

private final class FakeSink: RecordingSink {
    final class Surface { var side: VideoSide? }
    final class Packet {
        let start: Int
        let count: Int

        init(start: Int = 0, count: Int = 0) {
            self.start = start
            self.count = count
        }
    }
    enum SimulatedFailure: Error { case rejection }

    var hasSpace = true
    var acceptingVideo = true
    var acceptingAudio = true
    var failAppend = false
    var failAudio = false
    var frames: [(Int, VideoSide?)] = []
    var sound: [Packet] = []

    func reserve() throws -> Surface? { hasSpace ? Surface() : nil }
    func readyForVideo() throws -> Bool { acceptingVideo }
    func readyForAudio() throws -> Bool { acceptingAudio }

    func append(_ buffer: Surface, at time: Int) throws {
        if failAppend { throw SimulatedFailure.rejection }
        frames.append((time, buffer.side))
    }

    func appendAudio(_ packet: Packet) throws {
        if failAudio { throw SimulatedFailure.rejection }
        sound.append(packet)
    }
}

final class ChannelPairTests: XCTestCase {
    private func render(_ side: VideoSide, _ surface: FakeSink.Surface) { surface.side = side }

    func testSameTimeAndPCMForBothDestinations() throws {
        let pair = ChannelPair(horizontal: FakeSink(), vertical: FakeSink())
        for pts in [1_000, 1_001, 1_002, 2_500] {
            XCTAssertTrue(try pair.submit(at: pts, render: render))
            XCTAssertTrue(try pair.readyForAudio())
            try pair.distribute(FakeSink.Packet())
        }
        XCTAssertEqual(pair.horizontal.frames.map(\.0), [1_000, 1_001, 1_002, 2_500])
        XCTAssertEqual(pair.horizontal.frames.map(\.0), pair.vertical.frames.map(\.0))
        XCTAssertTrue(pair.horizontal.frames.allSatisfy { $0.1 == .horizontal })
        XCTAssertTrue(pair.vertical.frames.allSatisfy { $0.1 == .vertical })
        XCTAssertEqual(pair.vertical.sound.count, 4)
        XCTAssertEqual(pair.horizontal.sound.count, 4)
        for (h, v) in zip(pair.horizontal.sound, pair.vertical.sound) { XCTAssertTrue(h === v) }
        XCTAssertFalse(pair.asymmetricVideo || pair.asymmetricAudio)
    }

    func testLongLTPairsKeepPCMAlignedAcrossTemporaryBackpressure() throws {
        for seconds in [65, 66, 600] {
            for blocked in VideoSide.allCases {
                let h = FakeSink(), v = FakeSink()
                let pair = ChannelPair(horizontal: h, vertical: v)
                let slow = blocked == .horizontal ? h : v
                var buffer = StartupBuffer<Int>()
                var window = PairWindow<Int>()
                let origin = 4_800_000
                let count = seconds * 30

                // Use the real buffer and two-channel commit, with fake destinations.
                // A failed reservation must leave the head and the audio clock untouched.
                func pump() throws {
                    while let item = buffer.next(inFlight: 0) {
                        let time = item.frame
                        let end = time + 1600
                        XCTAssertEqual(window.admission(pts: time, finish: end, epoch: 0), .accept)
                        guard try pair.submit(at: time, render: render) else { return }
                        window.confirm(pts: time, finish: end, epoch: 0)
                        buffer.submitted()
                        XCTAssertTrue(try pair.readyForAudio())
                        try pair.distribute(FakeSink.Packet(start: time, count: 1600))
                    }
                }

                for tick in 0..<count {
                    let profile: CaptureProfile = blocked == .horizontal ? .landscapeLT : .portraitLT
                    XCTAssertTrue(buffer.protects(profile, tick: Int64(tick)))
                    XCTAssertTrue(buffer.enqueue(origin + tick * 1600, tick: Int64(tick)))
                    // Also hold two frames at every minute boundary.
                    let minute = tick % 1800
                    slow.hasSpace = minute > 1 && tick != 29 && tick != 30 && tick != count - 1
                    let before = window.end
                    try pump()
                    if !slow.hasSpace {
                        XCTAssertEqual(window.end, before)
                        XCTAssertEqual(h.sound.count, v.sound.count)
                        XCTAssertEqual(h.frames.count, v.frames.count)
                        XCTAssertEqual(h.sound.count, h.frames.count)
                    }
                }
                slow.hasSpace = true
                try pump()
                XCTAssertTrue(buffer.isEmpty)
                XCTAssertEqual(window.end, origin + seconds * 48_000)
                for sink in [h, v] {
                    XCTAssertEqual(sink.frames.count, count)
                    XCTAssertEqual(sink.sound.count, count)
                    var coverage = SyncProbe.Coverage()
                    for (i, packet) in sink.sound.enumerated() {
                        coverage.add(start: packet.start - origin, count: packet.count)
                        XCTAssertEqual(packet.start, origin + i * 48_000 / 30)
                    }
                    XCTAssertEqual(coverage.frames, seconds * 48_000)
                    XCTAssertEqual(coverage.gaps + coverage.overlaps, 0)
                    XCTAssertEqual(sink.frames.map(\.0), sink.sound.map(\.start))
                }
                XCTAssertTrue(zip(h.sound, v.sound).allSatisfy { $0 === $1 })
            }
        }
    }

    func testRepeatedPausesKeepBothClocksContinuousForThirtyAndSixtyMinutes() throws {
        let origin = 4_800_000
        let step = 1600 // 48 kHz, 30 fps
        let gaps = [1, 15, 97, 30, 211, 900, 2, 450, 31, 5]
        for seconds in [1800, 3600] {
            let count = seconds * 30
            let cuts = Set([1, 29, 31, count / 2, count - 3] +
                Array(stride(from: 1807, to: count - 30, by: 5401)))
            let h = FakeSink(), v = FakeSink()
            let pair = ChannelPair(horizontal: h, vertical: v)
            var window = PairWindow<Int>()
            var cadence = SensorCadence()
            var raw = origin, offset = 0, resumes = 0
            var cursor = origin
            for tick in 0..<count {
                if cuts.contains(tick) {
                    raw += gaps[resumes % gaps.count] * step
                    // A mic packet may start between ticks. Wait for both views.
                    let mic = raw - (resumes * 137 % 1024)
                    XCTAssertNil(window.resumeOffset(primary: raw, secondary: mic - 1,
                                                     firstAudio: mic, subtract: -))
                    offset = try XCTUnwrap(window.resumeOffset(primary: raw, secondary: raw,
                                                              firstAudio: mic, subtract: -))
                    XCTAssertEqual(max(mic - offset, try XCTUnwrap(window.end)), cursor)
                    resumes += 1
                }
                let time = raw - offset
                if let last = window.last {
                    XCTAssertEqual(cadence.advance(elapsed: Double(time - last) / 48_000, fps: 30), 0)
                }
                XCTAssertEqual(window.admission(pts: time, finish: time + step, epoch: 0), .accept)
                guard try pair.submit(at: time, render: render) else { return XCTFail("Pair rejected") }
                window.confirm(pts: time, finish: time + step, epoch: 0)
                XCTAssertEqual(time, cursor)
                try pair.distribute(FakeSink.Packet(start: time, count: step))
                cursor += step
                raw += step
            }
            XCTAssertEqual(resumes, seconds == 1800 ? 15 : 25)
            XCTAssertEqual(window.end, origin + seconds * 48_000)
            for sink in [h, v] {
                XCTAssertEqual(sink.frames.count, count)
                XCTAssertEqual(sink.frames.map(\.0), sink.sound.map(\.start))
                XCTAssertEqual(sink.sound.reduce(0) { $0 + $1.count }, seconds * 48_000)
            }
            XCTAssertTrue(zip(h.sound, v.sound).allSatisfy { $0 === $1 })
        }
    }

    func testTenMinuteMixedCadenceKeepsPhaseAfterLossAndDuplicates() {
        let missing: Set<Int> = [2, 3, 29, 30, 4095, 4096, 17999, 18000, 35998]
        let duplicate: Set<Int> = [1, 31, 4097, 18001, 35999]
        var cadence = SensorCadence()
        let slow = FrameCadence(sourceRate: 60, targetRate: 30)
        var fullRate = [0], halfRate = [0]
        var previous = 0, lost = 0, rejected = 0
        for index in 1..<36000 where !missing.contains(index) {
            let time = index * 800 + (index.isMultiple(of: 3) ? 1 : -1)
            let delta = Double(time - previous) / 48_000
            guard let gap = cadence.advance(elapsed: delta, fps: 60) else {
                return XCTFail("Unexpected rejection at \(index)")
            }
            lost += gap
            previous = time
            if duplicate.contains(index), cadence.advance(elapsed: 0, fps: 60) == nil { rejected += 1 }
            fullRate.append(Int(cadence.tick))
            if slow.accepts(cadence.tick) { halfRate.append(Int(cadence.tick)) }
        }
        XCTAssertEqual(lost, missing.count)
        XCTAssertEqual(rejected, duplicate.count)
        XCTAssertEqual(fullRate, (0..<36000).filter { !missing.contains($0) })
        XCTAssertEqual(halfRate, stride(from: 0, to: 36000, by: 2).filter { !missing.contains($0) })
    }

    func testVoiceProcessingKeepsAcousticMarkersOnTheirOriginalTicks() throws {
        var voice = VoiceFilter(sampleRate: 48_000)
        var processed = [Float]()
        for index in 0..<(32 * 1600) {
            let input = SyncProbe.sample(index)
            let sample = VoiceFilter.protect(voice.process(input, input))
            XCTAssertEqual(sample.x, sample.y)
            processed.append(sample.x)
        }
        XCTAssertTrue(processed.allSatisfy { $0.isFinite && abs($0) < 1 })
        for tick in [0, 1, 2, 15, 29, 30, 31] {
            XCTAssertEqual(SyncProbe.lag(in: processed, at: 800 + tick * 1600), 0)
        }
    }

    func testNoWriteIfSecondSurfaceUnavailable() throws {
        let pair = ChannelPair(horizontal: FakeSink(), vertical: FakeSink())
        pair.vertical.hasSpace = false
        XCTAssertFalse(try pair.submit(at: 1) { _, _ in XCTFail("Unnecessary render") })
        XCTAssertTrue(pair.horizontal.frames.isEmpty && pair.vertical.frames.isEmpty)
        pair.vertical.hasSpace = true
        XCTAssertTrue(try pair.submit(at: 2, render: render))
        XCTAssertEqual(pair.horizontal.frames.first?.0, 2)
        XCTAssertEqual(pair.vertical.frames.first?.0, 2)
    }

    func testReadinessLostDuringRenderDropsBoth() throws {
        let pair = ChannelPair(horizontal: FakeSink(), vertical: FakeSink())
        XCTAssertFalse(try pair.submit(at: 1) { _, _ in pair.vertical.acceptingVideo = false })
        XCTAssertTrue(pair.horizontal.frames.isEmpty && pair.vertical.frames.isEmpty)
        XCTAssertFalse(pair.videoFailed)
    }

    func testSecondAppendFailureStopsAllFollowingFrames() {
        let pair = ChannelPair(horizontal: FakeSink(), vertical: FakeSink())
        pair.vertical.failAppend = true
        XCTAssertThrowsError(try pair.submit(at: 1, render: render))
        XCTAssertTrue(pair.videoFailed && pair.asymmetricVideo)
        pair.vertical.failAppend = false
        XCTAssertFalse(try pair.submit(at: 2, render: render))
        XCTAssertEqual(pair.horizontal.frames.count, 1)
        XCTAssertTrue(pair.vertical.frames.isEmpty)
    }

    func testFirstFailureNeverWritesSecond() {
        let pair = ChannelPair(horizontal: FakeSink(), vertical: FakeSink())
        pair.horizontal.failAppend = true
        XCTAssertThrowsError(try pair.submit(at: 1, render: render))
        XCTAssertTrue(pair.videoFailed)
        XCTAssertFalse(pair.asymmetricVideo)
        XCTAssertTrue(pair.vertical.frames.isEmpty)
    }

    func testAudioReadinessAndTerminalFailure() throws {
        let pair = ChannelPair(horizontal: FakeSink(), vertical: FakeSink())
        pair.vertical.acceptingAudio = false
        XCTAssertFalse(try pair.readyForAudio())
        pair.vertical.acceptingAudio = true
        pair.vertical.failAudio = true
        XCTAssertThrowsError(try pair.distribute(FakeSink.Packet()))
        XCTAssertTrue(pair.asymmetricAudio)
        XCTAssertFalse(try pair.readyForAudio())
        XCTAssertThrowsError(try pair.distribute(FakeSink.Packet()))
        XCTAssertEqual(pair.horizontal.sound.count, 1)
        XCTAssertTrue(pair.vertical.sound.isEmpty)
    }
}
