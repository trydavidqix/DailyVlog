import XCTest
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

final class TakeTests: XCTestCase {
    func testLossesIncludeSilentSensorGapsWithoutCountingTheSameDropTwice() {
        var segment = Segment(id: SegmentKey(), created: Date(), profile: .mixed30)
        segment.rejectedPairs = 2
        segment.cameraLosses = 3
        XCTAssertEqual(segment.lossCount, 5)
        segment.sourceGaps = 3
        XCTAssertEqual(segment.lossCount, 5)
        segment.sourceGaps = 5
        XCTAssertEqual(segment.lossCount, 7)
    }

    func testLegacyRecordingPathsSurviveDecodeAndResave() throws {
        let take = UUID()
        let oldData = Data(#"{"number":3,"take":"\#(take.uuidString)"}"#.utf8)
        let old = try JSONDecoder().decode(SegmentKey.self, from: oldData)
        let new = SegmentKey(take: take, number: 3)
        XCTAssertNotEqual(old, new)
        XCTAssertEqual(old.name, "AppCam_\(take)_3")
        XCTAssertEqual(old.next.videoName(.vertical), "AppCam_\(take)_4_V.mov")
        XCTAssertEqual(new.videoName(.horizontal), "DailyVlog_\(take)_3_H.mov")
        for key in [new, old] {
            XCTAssertEqual(SegmentKey(name: key.name), key)
            let data = try JSONEncoder().encode(key)
            XCTAssertEqual(try JSONDecoder().decode(SegmentKey.self, from: data), key)
        }
        XCTAssertNil(SegmentKey(name: "DailyVlog_\(take)_03"))
        XCTAssertNil(SegmentKey(name: "DailyVlog_\(take)_3/.."))
    }

    func testPartNamesNeverCollide() throws {
        let start = SegmentKey()
        let next = start.next
        XCTAssertEqual(start.take, next.take)
        XCTAssertEqual(next.number, 2)
        XCTAssertEqual(SegmentKey(name: start.name), start)
        let names = [start, next].flatMap { id in VideoSide.allCases.map { id.videoName($0) } }
        XCTAssertEqual(Set(names).count, 4)
        XCTAssertTrue(names.allSatisfy { $0.hasSuffix(".mov") })
        for invalid in ["../../bad", "", "AppCam_../_1", "\(start.name)_H", start.name + "/../../a",
                        "AppCam_\(start.take)_0", "AppCam_\(start.take)_-1"] {
            XCTAssertNil(SegmentKey(name: invalid))
        }
    }

    func testManualStopCancelsAutomaticRestart() {
        var take = TakeSequence(orientation: .left)
        take.requestLower(.hd30, current: .uhd60)
        take.stop()
        take.requestLower(.economy, current: .hd30)
        XCTAssertNil(take.advance(after: nil))
        XCTAssertTrue(take.stopRequested)
        XCTAssertEqual(take.key.number, 1)
    }

    func testDowngradeCarriesClockAndRejectsLateCallbacks() {
        var take = TakeSequence(orientation: .up)
        let original = take.key
        take.requestLower(.uhd60, current: .uhd30)
        XCTAssertNil(take.pending)
        take.requestLower(.hd60, current: .uhd30)
        XCTAssertNil(take.pending)
        take.requestLower(.hd30, current: .uhd30)
        var segment = Segment(id: original, created: Date(), profile: .uhd30)
        segment.duration = 17.25
        segment.rejectedPairs = 2
        segment.cameraLosses = 3
        XCTAssertEqual(take.advance(after: segment), .hd30)
        XCTAssertEqual(take.previousSeconds, 17.25)
        XCTAssertEqual(take.previousLosses, 5)
        XCTAssertEqual(take.orientation, .up)
        XCTAssertEqual(take.key, original.next)
        take.requestLower(.economy, current: .hd30)
        XCTAssertNil(take.advance(after: segment))
        XCTAssertEqual(take.key, original.next)
        XCTAssertEqual(take.advance(after: nil), .economy)
        XCTAssertEqual(take.previousSeconds, 17.25)
    }

    func testCompleteRequiresTwoFilesBothTracksAndInspection() throws {
        var item = Segment(id: SegmentKey(), created: Date(), profile: .hd30)
        item.pairs = 30
        item.duration = 1
        item.written = [.horizontal, .vertical]
        XCTAssertFalse(item.isComplete)
        item.inspected = true
        item.playable = [.horizontal]
        item.soundPackets = 15
        XCTAssertFalse(item.isComplete)
        item.playable.append(.vertical)
        XCTAssertTrue(item.isComplete)
        item.soundPackets = 0
        XCTAssertFalse(item.isComplete)
        item.soundPackets = 15
        item.note("Apenas H aceitou a última imagem.")
        item.note("Apenas H aceitou a última imagem.")
        XCTAssertEqual(item.issues.count, 1)
        XCTAssertFalse(item.isComplete)
        item.exported[.horizontal] = .pending
        let saved = try JSONEncoder().encode(item)
        let recovered = try JSONDecoder().decode(Segment.self, from: saved)
        XCTAssertEqual(recovered.exported[.horizontal], .pending)
        XCTAssertNil(recovered.exported[.vertical])
        XCTAssertEqual(recovered.effectiveFPS, 30)
        XCTAssertFalse(recovered.isComplete)
    }
}

extension TakeTests {
    func testTimeDoesNotAdvanceOnUncommittedFramesOrRewindOnClockChanges() {
        var window = PairWindow<Int64>()
        XCTAssertEqual(window.admission(pts: 9000, finish: 9300, epoch: 5), .accept)
        XCTAssertNil(window.origin)
        XCTAssertNil(window.end)
        window.confirm(pts: 9000, finish: 9300, epoch: 5)
        XCTAssertEqual(window.admission(pts: 9000, finish: 9400, epoch: 5), .stale)
        XCTAssertEqual(window.admission(pts: 0, finish: 100, epoch: 4), .discontinuity)
        XCTAssertEqual(window.admission(pts: 9100, finish: 9200, epoch: 5), .discontinuity)
        XCTAssertEqual(window.admission(pts: 9300, finish: 9400, epoch: 5), .accept)
        XCTAssertEqual(window.end, 9300)
        window.confirm(pts: 9300, finish: 9400, epoch: 5)
        XCTAssertEqual(window.origin, 9000)
        XCTAssertEqual(window.end, 9400)
    }
}
