import XCTest
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

final class IntelligenceTests: XCTestCase {
    let source = Size2(3840, 2160)

    func testMotionRejectsSpikesButRespondsToSustainedMovementAndRests() {
        var filter = MotionWindow()
        _ = filter.update(acceleration: 0.9, time: 0)
        var changed = false
        for i in 1...60 {
            changed = changed || filter.update(acceleration: i == 30 ? 1 : 0, time: Double(i) / 30) != .calm
        }
        XCTAssertFalse(changed)
        var slow = MotionWindow()
        for i in 0...45 {
            let reading = slow.update(acceleration: i == 2 ? 1 : 0, time: Double(i) / 12)
            XCTAssertEqual(reading, .calm)
        }
        for i in 61...120 { _ = filter.update(acceleration: 0.13, time: Double(i) / 30) }
        XCTAssertEqual(filter.value, .moving)
        for i in 121...180 { _ = filter.update(acceleration: 0.4, time: Double(i) / 30) }
        XCTAssertEqual(filter.value, .strong)
        for i in 181...240 { _ = filter.update(acceleration: 0, time: Double(i) / 30) }
        XCTAssertEqual(filter.value, .strong)
        for i in 241...390 { _ = filter.update(acceleration: 0, time: Double(i) / 30) }
        XCTAssertEqual(filter.value, .calm)
        XCTAssertEqual(filter.update(acceleration: .infinity, time: 14), .calm)
        XCTAssertEqual(filter.update(acceleration: 1, time: 1), .calm)
    }

    func testManualReleaseEasesBackToExactSensorCenter() {
        var follower = SubjectFollower()
        follower.select(SubjectBox(kind: .face, center: Point2(0.13, 0.5), size: Size2(0.1, 0.1)), time: 0)
        for i in 0...45 { _ = follower.advance(time: Double(i) / 60) }
        let start = follower.position
        follower.release()
        XCTAssertNil(follower.target)
        XCTAssertNil(follower.status)
        let next = follower.advance(time: 46.0 / 60)
        XCTAssertLessThan((next - start).length, 0.02)
        XCTAssertLessThan(next.x, 0.4)
        for i in 47...230 { _ = follower.advance(time: Double(i) / 60) }
        XCTAssertEqual(follower.position, Point2(0.5, 0.5))
    }

    func testEnduranceBudgetIncludesHeadroomWithoutDoublingTemporaryCopies() throws {
        let lt = StorageBudget(profile: .mixedPro)
        XCTAssertNil(lt.trialBytes(seconds: 0))
        XCTAssertNil(lt.trialBytes(seconds: 999_999))
        let values = try [10, 60, 300, 900, 1800].map { try XCTUnwrap(lt.trialBytes(seconds: $0)) }
        XCTAssertEqual(values, values.sorted())
        let last = try XCTUnwrap(values.last)
        XCTAssertGreaterThan(last, 70_000_000_000)
        XCTAssertLessThan(last, 80_000_000_000)
        XCTAssertGreaterThan(try XCTUnwrap(lt.trialBytes(seconds: 900)),
                             try XCTUnwrap(StorageBudget(profile: .mixed30).trialBytes(seconds: 900)))
    }

    func testWidenOnlyVerticalViewLeavesHorizontalNative() throws {
        var request = FrameAdjustments()
        request.vertical.zoom = 0.1
        let plans = try Framing(sensor: source, rotation: .up, profile: .mixed30, adjustments: request)
        XCTAssertTrue(plans.horizontal.isIdentity)
        XCTAssertEqual(plans.vertical.zoom, 0.31640625, accuracy: 1e-8)
        XCTAssertEqual(plans.vertical.sourceDetail.width, 3840, accuracy: 1e-8)
        XCTAssertNil(plans.devicePoint(for: Point2(0.5, 0.05), side: .vertical))
        XCTAssertEqual(plans.devicePoint(for: Point2(0.5, 0.5), side: .vertical), Point2(0.5, 0.5))
    }

    func testPortraitAndSecondCameraHaveDifferentZoomLimits() throws {
        var request = FrameAdjustments()
        request.vertical.zoom = 0.5
        let horizontalSensor = try Framing(sensor: source, rotation: .down, profile: .mixed30, adjustments: request)
        let portraitSensor = try Framing(sensor: Size2(1920, 1080), rotation: .left, profile: .mixed30, adjustments: request)
        XCTAssertEqual(horizontalSensor.vertical.zoom, 0.5, accuracy: 0.00001)
        XCTAssertEqual(portraitSensor.vertical.zoom, 1, accuracy: 0.00001)
        XCTAssertTrue(portraitSensor.horizontal.upscales)
        XCTAssertFalse(portraitSensor.vertical.upscales)
    }

    func testMetalAndTouchTransformsAgreeWithRotationTrackingAndRoll() throws {
        for rotation in SensorRotation.allCases {
            for zoom in [0.45, 1, 1.75, 4] {
                let view = ViewCrop(zoom: zoom, center: Point2(0.63, 0.37), roll: 0.067)
                let plans = try Framing(sensor: source, rotation: rotation, profile: .mixed30,
                    adjustments: FrameAdjustments(horizontal: view, vertical: view))
                for side in VideoSide.allCases {
                    let p = plans[side]
                    let (x, y) = p.textureRows
                    for tap in [Point2(0.3, 0.4), Point2(0.55, 0.61)] {
                        let dx = Float(tap.x - 0.5), dy = Float(tap.y - 0.5)
                        let q = Point2(Double(x.x * dx + x.y * dy + x.z), Double(y.x * dx + y.y * dy + y.z))
                        let device = try XCTUnwrap(plans.devicePoint(for: tap, side: side))
                        XCTAssertLessThan((device - rotation.devicePoint(q)).length, 0.00001)
                    }
                }
            }
        }
    }

    func testUpscaleThresholdAndFullSensorLimits() throws {
        let v = Size2(1080, 1920)
        XCTAssertFalse(try ViewCrop(zoom: 1.125).plan(source: source, output: v).upscales)
        XCTAssertTrue(try ViewCrop(zoom: 1.2).plan(source: source, output: v).upscales)
        XCTAssertEqual(try ViewCrop(zoom: 10).plan(source: source, output: v).zoom, 4)
        XCTAssertThrowsError(try ViewCrop(zoom: .nan).plan(source: source, output: v))
    }

    private func face(_ x: Double) -> SubjectBox {
        SubjectBox(kind: .face, center: Point2(x, 0.65), size: Size2(0.12, 0.14))
    }

    func testTapPrefersFaceInsideBody() {
        let body = SubjectBox(kind: .body, center: Point2(0.6, 0.5), size: Size2(0.3, 0.65))
        XCTAssertEqual(SubjectBox.select(at: Point2(0.6, 0.65), from: [body, face(0.6)]), face(0.6))
        XCTAssertEqual(SubjectBox.select(at: Point2(0.6, 0.26), from: [body, face(0.6)]), body)
        XCTAssertNil(SubjectBox.select(at: Point2(0.05, 0.1), from: [body]))
    }

    func testFollowerDoesNotJumpToAnotherSubjectAfterLoss() {
        var tracker = SubjectFollower()
        tracker.select(face(0.7), time: 0)
        let first = tracker.advance(time: 0.01)
        XCTAssertLessThan(first.x, 0.52)
        tracker.update([face(0.09)], time: 0.25)
        XCTAssertEqual(tracker.status, .searching)
        tracker.update([face(0.73)], time: 0.65)
        XCTAssertEqual(tracker.status, .selected)
        tracker.update([face(0.1)], time: 2.8)
        XCTAssertEqual(tracker.status, .lost)
        XCTAssertNil(tracker.target)
    }

    func testAmbiguityHoldsSelection() {
        var tracker = SubjectFollower()
        tracker.select(face(0.6), time: 0)
        tracker.update([face(0.58), face(0.62)], time: 0.12)
        XCTAssertEqual(tracker.status, .searching)
        XCTAssertEqual(tracker.target, face(0.6))
    }

    func testLevelCorrectionBoundedAndFadesWhenGravityUnreliable() {
        var level = LevelFilter()
        for i in 0..<90 {
            let r = level.update(gravity: Point2(0.15, -0.98), now: Double(i)/30, enabled: true)
            XCTAssertLessThanOrEqual(abs(r), 0.085)
        }
        XCTAssertLessThan(level.correction, -0.08)
        for i in 90..<150 { _ = level.update(gravity: .zero, now: Double(i)/30, enabled: true) }
        XCTAssertEqual(level.correction, 0)
    }

    func testLumaNormalizationAndThresholdHysteresis() {
        var stats = LumaStats()
        [Double.nan, -2, 0, 1.3, 1].forEach { stats.add($0) }
        XCTAssertEqual(stats.average, 0.5)
        XCTAssertEqual(stats.display.count, 48)
        XCTAssertEqual(stats.display.first, 1)
        XCTAssertEqual(stats.display.last, 1)
        XCTAssertEqual(SceneLight.balanced.update(luma: 0.53, iso: 1000, exposure: 1/60), .low)
        XCTAssertEqual(SceneLight.low.update(luma: 0.21, iso: 180, exposure: 1/30), .low)
        XCTAssertEqual(SceneLight.low.update(luma: 0.65, iso: 60, exposure: 1/200), .daylight)
    }

    func testLinkedVoiceGainLimitsAndRespectsStereo() {
        var voice = VoiceFilter(sampleRate: 48_000)
        for n in 0..<12_000 {
            let x = Float(1.4 * sin(2 * Double.pi * 440 * Double(n) / 48_000))
            let sample = voice.process(x, x / 2)
            XCTAssertLessThanOrEqual(abs(sample.x), 0.971)
            XCTAssertEqual(sample.x, 2 * sample.y, accuracy: 1e-6)
        }
        XCTAssertTrue(voice.process(.nan, 0).x.isFinite)
    }

    func testWindRumbleAndSilenceAreAttenuated() {
        func rms(_ frequency: Double) -> Double {
            var filter = VoiceFilter(sampleRate: 48_000)
            var sum = 0.0
            for n in 0..<24_000 {
                let x = Float(0.15 * sin(2 * Double.pi * frequency * Double(n) / 48_000))
                let value = filter.process(x, 0).x
                if n >= 12_000 { sum += Double(value * value) }
            }
            return sqrt(sum / 12_000)
        }
        XCTAssertEqual(rms(0), 0)
        XCTAssertLessThan(rms(20), rms(700) * 0.5)
    }
}
