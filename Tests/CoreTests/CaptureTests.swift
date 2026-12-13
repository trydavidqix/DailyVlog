import XCTest
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

final class CaptureTests: XCTestCase {
    func testNativeHDPairForAllRotations() throws {
        for rotation in SensorRotation.allCases {
            let frame = try Framing(sensor: Size2(3840, 2160), rotation: rotation, profile: .hd30)
            XCTAssertNil(frame.enlargedSide)
            for side in VideoSide.allCases {
                let plan = frame[side]
                XCTAssertEqual(plan.output, side.size(for: .hd30))
                XCTAssertEqual(frame.devicePoint(for: Point2(0.5, 0.5), side: side), Point2(0.5, 0.5))
                XCTAssertNil(frame.devicePoint(for: Point2(1.02, 0.5), side: side))
                for x in [0.0, 1.0] {
                    for y in [0.0, 1.0] {
                        let corner = try XCTUnwrap(frame.devicePoint(for: Point2(x, y), side: side))
                        XCTAssertTrue((0...1).contains(corner.x) && (0...1).contains(corner.y))
                    }
                }
            }
        }
    }

    func testUHDReportsActualUpscaledSide() throws {
        let sensor = Size2(3840, 2160)
        let h = try Framing(sensor: sensor, rotation: .up, profile: .uhd60)
        let v = try Framing(sensor: sensor, rotation: .right, profile: .uhd30)
        XCTAssertEqual(h.enlargedSide, .vertical)
        XCTAssertEqual(v.enlargedSide, .horizontal)
        XCTAssertEqual(h.vertical.sourceDetail.width, 1215, accuracy: 1e-6)
        XCTAssertEqual(v.horizontal.output, Size2(3840, 2160))
        XCTAssertEqual(v.vertical.output, Size2(2160, 3840))
    }

    func testFocusRespectsCropAndRotation() throws {
        let f = try Framing(sensor: Size2(3840, 2160), rotation: .right, profile: .hd30)
        XCTAssertEqual(f.devicePoint(for: Point2(0, 0), side: .vertical), Point2(0, 1))
        let top = try XCTUnwrap(f.devicePoint(for: Point2(0.5, 0), side: .horizontal))
        XCTAssertEqual(top.x, (3840 - 1215) / 7680.0, accuracy: 1e-7)
        XCTAssertEqual(top.y, 0.5, accuracy: 1e-7)
        XCTAssertEqual(SensorRotation(degrees: -90), .left)
        XCTAssertEqual(SensorRotation(degrees: 450), .right)
    }

    func testSourceEligibilityChecksEdgesAndPower() throws {
        func candidate(_ width: Int, _ height: Int) -> SensorCandidate {
            SensorCandidate(width: width, height: height, fullRange: true,
                            binned: false, supportsStandardStabilization: true)
        }
        let hd = candidate(1920, 1080)
        let uhd = candidate(3840, 2160)
        XCTAssertNil(candidate(4096, 2025).rank(for: .uhd30, stabilize: true))
        XCTAssertNil(uhd.rank(for: .economy, stabilize: false))
        XCTAssertNotNil(hd.rank(for: .economy, stabilize: false))
        XCTAssertGreaterThan(try XCTUnwrap(uhd.rank(for: .hd30, stabilize: true)),
                             try XCTUnwrap(hd.rank(for: .hd30, stabilize: true)))
    }

    func testFallbackNeverIncreasesQualityOrLoops() {
        let supported: [CaptureProfile] = [.economy, .hd30, .hd60, .uhd60]
        XCTAssertEqual(CaptureProfile.uhd30.bestAvailable(in: supported), .hd30)
        XCTAssertEqual(CaptureProfile.uhd30.nextLower(in: CaptureProfile.allCases), .hd30)
        XCTAssertEqual(CaptureProfile.uhd60.nextLower(in: supported), .hd60)
        XCTAssertNil(CaptureProfile.economy.nextLower(in: supported))
        for mode in CaptureProfile.allCases {
            for pressure in [LoadLevel.normal, .serious, .critical] {
                let decision = QualityPolicy.evaluate(current: mode, supported: supported,
                                                      load: pressure, overloaded: true, lowSpace: false)
                if case .reduce(let next) = decision {
                    XCTAssertLessThan(next, mode)
                    XCTAssertLessThanOrEqual(next.fps, mode.fps)
                    XCTAssertTrue(supported.contains(next))
                } else { XCTAssertEqual(decision, .stop) }
            }
        }
    }

    func testThermalAndStorageDecisions() {
        func decision(_ mode: CaptureProfile, _ load: LoadLevel, lowSpace: Bool = false) -> QualityDecision {
            QualityPolicy.evaluate(current: mode, supported: CaptureProfile.allCases,
                                   load: load, overloaded: false, lowSpace: lowSpace)
        }
        XCTAssertEqual(decision(.uhd60, .normal), .keep)
        XCTAssertEqual(decision(.uhd60, .serious), .reduce(.economy))
        XCTAssertEqual(decision(.hd30, .serious), .reduce(.economy))
        XCTAssertEqual(decision(.economy, .serious), .keep)
        XCTAssertEqual(decision(.hd60, .critical), .stop)
        XCTAssertEqual(decision(.hd30, .normal, lowSpace: true), .stop)
    }

    func testRequiresTwoConsecutivePoorWindows() {
        var monitor = ThroughputMonitor()
        for (time, count, lost) in [(0, 0, 0), (2, 45, 15), (4, 105, 15), (6, 152, 28)] {
            XCTAssertFalse(monitor.observe(seconds: Double(time), accepted: count, dropped: lost, fps: 30))
        }
        XCTAssertTrue(monitor.observe(seconds: 8, accepted: 198, dropped: 42, fps: 30))
    }
}

extension CaptureTests {
    func testPreviewThermalCeilingDoesNotLoopOrRaiseQuality() {
        let all = CaptureProfile.allCases
        for profile in all {
            XCTAssertEqual(QualityPolicy.preview(current: profile, supported: all, load: .elevated), .keep)
            XCTAssertEqual(QualityPolicy.preview(current: profile, supported: all, load: .critical), .stop)
            XCTAssertEqual(QualityPolicy.preview(current: profile, supported: all, load: .serious),
                           profile == .economy ? .keep : .reduce(.economy))
        }
        XCTAssertEqual(QualityPolicy.preview(current: .uhd30, supported: [.hd30, .uhd30], load: .serious),
                       .reduce(.hd30))
        XCTAssertEqual(QualityPolicy.preview(current: .uhd60, supported: [.uhd60], load: .serious), .stop)
    }

    func testDiskThresholdsSeparateStartingFromClosing() {
        for profile in CaptureProfile.allCases {
            let budget = StorageBudget(profile: profile)
            XCTAssertGreaterThan(budget.minimum, budget.reserve)
            XCTAssertTrue(budget.canStart(available: budget.minimum))
            XCTAssertFalse(budget.canStart(available: budget.minimum - 1))
            XCTAssertFalse(budget.mustStop(available: budget.reserve))
            XCTAssertTrue(budget.mustStop(available: budget.reserve - 1))
            XCTAssertFalse(budget.canStart(available: nil))
            XCTAssertTrue(budget.mustStop(available: nil))
            XCTAssertNil(budget.estimatedMinutes(available: nil))
            XCTAssertEqual(budget.estimatedMinutes(available: .min), 0)
        }
    }

    func testDiskEstimateIncludesBothVideosAndAudio() {
        let hd = StorageBudget(profile: .hd30)
        XCTAssertEqual(hd.reserve, 300 * 1024 * 1024)
        XCTAssertEqual(hd.minimum, 600 * 1024 * 1024)
        XCTAssertEqual(hd.estimatedMinutes(available: hd.reserve + 201_168_000), 1)
        XCTAssertEqual(hd.estimatedMinutes(available: hd.reserve + 201_167_999), 0)
        let high = StorageBudget(profile: .uhd60)
        XCTAssertEqual(high.reserve, 413_820_000)
        XCTAssertEqual(high.minimum, 662_112_000)
        XCTAssertEqual(high.estimatedMinutes(available: high.reserve + 993_168_000), 1)
    }
}
