import XCTest
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

final class TakeTests: XCTestCase {
    @MainActor
    func testOriginalExportRequiresConsentAndPreservesUncertainty() async {
        var part = Segment(id: SegmentKey(), created: Date(), profile: nil)
        part.playable = [.horizontal, .vertical]
        part.exported = [.horizontal: .uncertain, .vertical: .saved]
        let request = OriginalExport(part)
        XCTAssertEqual(request.sides, [.horizontal])
        XCTAssertEqual(request.uncertain, [.horizontal])
        let denied = await request.deliver(confirmUncertain: false, update: { _, _ in XCTFail() },
                                           copy: { _ in XCTFail() })
        XCTAssertTrue(denied.isEmpty)
        var calls = [VideoSide]()
        let retry = await request.deliver(confirmUncertain: true) { side, state in
            part.exported[side] = state
        } copy: { side in
            calls.append(side)
            throw CocoaError(.fileWriteUnknown)
        }
        XCTAssertEqual(calls, [.horizontal])
        XCTAssertEqual(retry, [.horizontal: .uncertain])
        XCTAssertEqual(part.exported[.horizontal], .uncertain)
        part.exported[.horizontal] = .pending
        XCTAssertTrue(OriginalExport(part).sides.isEmpty)
        part.playable = []
        part.exported = [:]
        XCTAssertTrue(OriginalExport(part).sides.isEmpty)
    }

    @MainActor
    func testOriginalExportKeepsEachResultAndNeverRepeatsSuccess() async {
        for failure in VideoSide.allCases {
            for failReceipt in [false, true] {
                var part = Segment(id: SegmentKey(), created: Date(), profile: nil)
                part.playable = VideoSide.allCases
                let other: VideoSide = failure == .horizontal ? .vertical : .horizontal
                var copies = [VideoSide]()
                let results = await OriginalExport(part).deliver(confirmUncertain: false) { side, state in
                    if side == failure && state == .saved && failReceipt { throw CocoaError(.fileWriteUnknown) }
                    part.exported[side] = state
                } copy: { side in
                    XCTAssertEqual(part.exported[side], .pending)
                    copies.append(side)
                    if side == failure && !failReceipt { throw CocoaError(.fileWriteUnknown) }
                }
                XCTAssertEqual(copies, VideoSide.allCases)
                XCTAssertEqual(results, [failure: failReceipt ? .uncertain : .local, other: .saved])
                XCTAssertEqual(part.exported, results)
                XCTAssertEqual(OriginalExport(part).sides, [failure])
                XCTAssertEqual(OriginalExport(part).uncertain, failReceipt ? [failure] : [])
                XCTAssertTrue(OriginalExport(part, side: other).sides.isEmpty)
            }
        }
    }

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

    func testFailedProResStartDoesNotOpenALowerPart() {
        for profile in [CaptureProfile.landscapeLT, .portraitLT, .proRes4K, .portraitHQ, .mixedPro] {
            var take = TakeSequence(orientation: .up)
            take.requestLower(.hd30, current: profile, hasVideo: false)
            XCTAssertTrue(take.stopRequested)
            XCTAssertNil(take.advance(after: nil))
            XCTAssertEqual(take.key.number, 1)

            var live = TakeSequence(orientation: .up)
            var part = Segment(id: live.key, created: Date(), profile: profile)
            part.pairs = 1
            live.requestLower(.hd30, current: profile, hasVideo: true)
            XCTAssertEqual(live.advance(after: part), .hd30)
            XCTAssertEqual(live.key.number, 2)
        }
        var normal = TakeSequence(orientation: .up)
        normal.requestLower(.hd30, current: .uhd30, hasVideo: false)
        XCTAssertEqual(normal.advance(after: nil), .hd30)
    }

    func testManualStopCancelsAutomaticRestart() {
        var take = TakeSequence(orientation: .left)
        take.requestLower(.hd30, current: .uhd60, hasVideo: true)
        take.stop()
        take.requestLower(.economy, current: .hd30, hasVideo: true)
        XCTAssertNil(take.advance(after: nil))
        XCTAssertTrue(take.stopRequested)
        XCTAssertEqual(take.key.number, 1)
    }

    func testDowngradeCarriesClockAndRejectsLateCallbacks() {
        var take = TakeSequence(orientation: .up)
        let original = take.key
        take.requestLower(.uhd60, current: .uhd30, hasVideo: true)
        XCTAssertNil(take.pending)
        take.requestLower(.hd60, current: .uhd30, hasVideo: true)
        XCTAssertNil(take.pending)
        take.requestLower(.hd30, current: .uhd30, hasVideo: true)
        var segment = Segment(id: original, created: Date(), profile: .uhd30)
        segment.duration = 17.25
        segment.rejectedPairs = 2
        segment.cameraLosses = 3
        XCTAssertEqual(take.advance(after: segment), .hd30)
        XCTAssertEqual(take.previousSeconds, 17.25)
        XCTAssertEqual(take.previousLosses, 5)
        XCTAssertEqual(take.orientation, .up)
        XCTAssertEqual(take.key, original.next)
        take.requestLower(.economy, current: .hd30, hasVideo: true)
        XCTAssertNil(take.advance(after: segment))
        XCTAssertEqual(take.key, original.next)
        XCTAssertEqual(take.advance(after: nil), .economy)
        XCTAssertEqual(take.previousSeconds, 17.25)
    }

    func testOriginalsNeedBothPhotoReceiptsEvenIfOnlyOneSidePlays() throws {
        var part = Segment(id: SegmentKey(), created: Date(), profile: .hd30)
        part.playable = [.horizontal]
        part.exported[.horizontal] = .saved
        let takes: Set<UUID> = [part.id.take]
        for state: PhotoState? in [nil, .local, .pending, .uncertain] {
            part.exported[.vertical] = state
            XCTAssertFalse(part.originalsSaved)
            XCTAssertTrue(try XCTUnwrap(TakeDeletion(takes: takes, segments: [part])).needsWarning)
        }
        part.playable.append(.vertical)
        part.exported[.vertical] = .saved
        XCTAssertTrue(part.originalsSaved)
        XCTAssertFalse(try XCTUnwrap(TakeDeletion(takes: takes, segments: [part])).needsWarning)
        XCTAssertFalse(part.isComplete, "Photos delivery is independent of capture integrity")
    }

    func testDeletionRequiresTheSameSelectionPartsAndCopyStatus() throws {
        var first = Segment(id: SegmentKey(), created: Date(), profile: .hd30)
        first.playable = VideoSide.allCases
        first.exported = [.horizontal: .saved, .vertical: .saved]
        var second = Segment(id: first.id.next, created: Date(), profile: nil)
        let other = Segment(id: SegmentKey(), created: Date(), profile: nil)
        let takes: Set<UUID> = [first.id.take]
        XCTAssertNil(TakeDeletion(takes: [], segments: [first]))
        XCTAssertNil(TakeDeletion(takes: takes, segments: []))
        XCTAssertNil(TakeDeletion(takes: takes.union([other.id.take]), segments: [first]))
        let initial = try XCTUnwrap(TakeDeletion(takes: takes, segments: [first, other]))
        XCTAssertFalse(initial.needsWarning)
        let changed = try XCTUnwrap(TakeDeletion(takes: takes, segments: [first, second]))
        XCTAssertTrue(changed.needsWarning)
        XCTAssertNotEqual(initial, changed)
        XCTAssertNotEqual(initial, TakeDeletion(takes: [other.id.take], segments: [first, other]))
        second.playable = VideoSide.allCases
        second.exported = first.exported
        let saved = try XCTUnwrap(TakeDeletion(takes: takes, segments: [second, first]))
        XCTAssertFalse(saved.needsWarning)
        XCTAssertNotEqual(saved, changed)
        XCTAssertNotEqual(saved, initial)
        XCTAssertEqual(saved, TakeDeletion(takes: takes, segments: [first, second]))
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
