import XCTest
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

private final class FakeSink: RecordingSink {
    final class Surface { var side: VideoSide? }
    final class Packet {}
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
