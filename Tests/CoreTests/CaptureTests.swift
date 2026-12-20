import XCTest
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

final class CaptureTests: XCTestCase {
    func testDualLTFramingAndBudget() throws {
        for rotation in SensorRotation.allCases {
            let profile = CaptureProfile.alignedProRes(rotation, quality: .proResLT)
            XCTAssertTrue(profile.dualLT && profile.dualProRes && profile.isExact)
            XCTAssertEqual(profile.totalBitRate, 512_000_000)
            let frame = try Framing(sensor: Size2(3840, 2160), rotation: rotation, profile: profile)
            XCTAssertFalse(frame.horizontal.upscales || frame.vertical.upscales)
            XCTAssertLessThan(StorageBudget(profile: profile).minimum, StorageBudget(profile: .proRes4K).minimum)
            for tick: Int64 in [0, 29, 30, 31, 1950, 108_000] {
                XCTAssertTrue(StartupBuffer<Int>().protects(profile, tick: tick))
            }
            XCTAssertEqual(try JSONDecoder().decode(CaptureProfile.self, from: JSONEncoder().encode(profile)), profile)
        }
        XCTAssertFalse(CaptureProfile.mixedPro.dualLT)
        XCTAssertFalse(CaptureProfile(.uhd, 30, .uhd, 30, quality: .proResLT).isExact)
        XCTAssertFalse(CaptureProfile(.uhd, 30, .hd, 30, quality: .proResLT, hdr: true).isExact)
        XCTAssertEqual(CaptureProfile.landscapeLT.nextLower(in: [.mixed30, .economy]), .mixed30)
    }

    func testLaunchIsHD30WithoutErasingManualChoice() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for previous in [CaptureProfile.proRes4K, .mixed30, .hd60, .hd30] {
            VideoPreference.save(previous, to: defaults)
            XCTAssertEqual(VideoPreference.launchProfile, .hd30)
            XCTAssertEqual(VideoPreference.read(defaults), previous)
        }
    }

    func testShortcutsAlign4KAndRespectAvailableOutputs() {
        let vertical = CaptureProfile(.hd, 30, .uhd, 30)
        let options: [CaptureProfile] = [.hd30, .hd60, .mixed30, vertical]
        XCTAssertEqual(VideoPreference.shortcuts(available: options, layout: .hv, rotation: .right),
                       [.hd30, .hd60, vertical])
        XCTAssertEqual(VideoPreference.shortcuts(available: options, layout: .hv, rotation: .up),
                       [.hd30, .hd60, .mixed30])
        XCTAssertEqual(VideoPreference.shortcuts(available: [.hd30], layout: .hv, rotation: .left), [.hd30])
        let switched = options.map { $0.withLayout(.vh) }
        XCTAssertEqual(VideoPreference.shortcuts(available: switched, layout: .vh, rotation: .right).last,
                       CaptureProfile.mixed30.withLayout(.vh))
    }

    func testLTSystemHeatShedsPreviewWithoutSplittingHealthyWriters() {
        func decision(_ system: LoadLevel, _ camera: LoadLevel, live: Bool = true,
                      overloaded: Bool = false, lowSpace: Bool = false, profile: CaptureProfile = .landscapeLT) -> QualityDecision {
            QualityPolicy.recording(current: profile, supported: [profile, .economy],
                system: system, camera: camera, live: live, overloaded: overloaded, lowSpace: lowSpace)
        }
        XCTAssertEqual(decision(.serious, .elevated), .keep)
        XCTAssertEqual(decision(.serious, .normal, profile: .portraitLT), .keep)
        XCTAssertEqual(decision(.serious, .elevated, profile: .proRes4K), .reduce(.economy))
        XCTAssertEqual(decision(.serious, .normal, live: false), .reduce(.economy))
        XCTAssertEqual(decision(.serious, .serious), .reduce(.economy))
        XCTAssertEqual(decision(.serious, .elevated, overloaded: true), .reduce(.economy))
        XCTAssertEqual(decision(.serious, .elevated, lowSpace: true), .stop)
        XCTAssertEqual(decision(.critical, .normal), .stop)
        XCTAssertEqual(decision(.normal, .critical), .stop)
        XCTAssertEqual(ProResPreviewBudget(load: .serious, recording: true, longTake: true).fps, 3)
    }

    func testProResPreviewBudgetFallsBeforeRecordingProfileChanges() {
        let normal = ProResPreviewBudget(load: .normal, recording: true)
        let warm = ProResPreviewBudget(load: .elevated, recording: true)
        XCTAssertEqual(normal.fps, 15)
        XCTAssertEqual(warm.fps, 10)
        XCTAssertLessThan(warm.scale, normal.scale)
        XCTAssertGreaterThan(warm.lightInterval, normal.lightInterval)
        XCTAssertEqual(QualityPolicy.evaluate(current: .proRes4K, supported: [.economy, .proRes4K],
            load: .elevated, overloaded: false, lowSpace: false), .keep)
        XCTAssertEqual(QualityPolicy.evaluate(current: .proRes4K, supported: [.economy, .proRes4K],
            load: .serious, overloaded: false, lowSpace: false), .reduce(.economy))
    }

    func testPressureHistorySeparatesCameraAndSystemAndSurvivesSaving() throws {
        var record = PressureHistory()
        record.observe(system: .normal, camera: .elevated, elapsed: 0)
        XCTAssertNil(record.firstSeriousSeconds)
        record.observe(system: .normal, camera: .serious, elapsed: 28.9)
        record.observe(system: .critical, camera: .elevated, elapsed: 32)
        let saved = try JSONDecoder().decode(PressureHistory.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(saved.peakCamera, 2)
        XCTAssertEqual(saved.peakSystem, 3)
        XCTAssertEqual(saved.cameraAtEnd, 1)
        XCTAssertEqual(saved.firstSeriousSeconds, 28.9)
        XCTAssertNotEqual(PressureHistory.cause(system: .serious, camera: .normal),
                          PressureHistory.cause(system: .normal, camera: .serious))
    }

    func testThermalReturnRequiresTenStableSeconds() {
        var recovery = ThermalRecovery()
        recovery.reduced()
        for tick in 0...9 {
            XCTAssertFalse(recovery.shouldRestore(at: Double(tick), load: .normal, eligible: true))
        }
        XCTAssertFalse(recovery.shouldRestore(at: 10, load: .serious, eligible: true))
        for tick in 11...20 {
            XCTAssertFalse(recovery.shouldRestore(at: Double(tick), load: .elevated, eligible: true))
        }
        XCTAssertTrue(recovery.shouldRestore(at: 21, load: .elevated, eligible: true))
        recovery.restored()
        XCTAssertFalse(recovery.pending)
    }

    func testThermalReturnNeverOverridesBusyOrExplicitSelection() {
        var recovery = ThermalRecovery()
        for i in 0...12 {
            XCTAssertFalse(recovery.shouldRestore(at: Double(i), load: .normal, eligible: true))
        }
        recovery.reduced()
        for i in 13...40 {
            XCTAssertFalse(recovery.shouldRestore(at: Double(i), load: .normal, eligible: i < 22))
        }
        XCTAssertFalse(recovery.shouldRestore(at: 41, load: .critical, eligible: true))
        for i in 42...48 {
            XCTAssertFalse(recovery.shouldRestore(at: Double(i), load: .normal, eligible: true))
        }
        XCTAssertFalse(recovery.shouldRestore(at: 70, load: .normal, eligible: true))
        recovery.restored()
        for i in 71...100 {
            XCTAssertFalse(recovery.shouldRestore(at: Double(i), load: .normal, eligible: true))
        }
    }

    func testThermalReturnBacksOffAfterRepeatedPressure() {
        var recovery = ThermalRecovery()
        recovery.reduced()
        var attempts = [Int]()
        for i in 0...75 {
            if recovery.shouldRestore(at: Double(i), load: .normal, eligible: true) {
                attempts.append(i)
                recovery.restored()
                recovery.reduced()
            }
        }
        XCTAssertEqual(attempts, [10, 70])
    }

    func testProResPreferenceSurvivesRestartAndExplicitReset() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(VideoPreference.read(defaults), .hd30)
        VideoPreference.save(.proRes4K, to: defaults)
        XCTAssertEqual(VideoPreference.read(try XCTUnwrap(UserDefaults(suiteName: suite))), .proRes4K)
        VideoPreference.save(.hd30, to: defaults)
        XCTAssertEqual(VideoPreference.read(defaults), .hd30)
    }

    func testProResFallbackRequiresExplicitConfirmation() {
        for active in [CaptureProfile.hd30, .mixed30, .mixedPro] {
            XCTAssertTrue(VideoPreference.blocksStart(requested: .proRes4K, active: active))
        }
        XCTAssertFalse(VideoPreference.blocksStart(requested: .proRes4K, active: .proRes4K))
        XCTAssertFalse(VideoPreference.blocksStart(requested: .mixed30, active: .hd30))
    }

    func testProResStartupPreservesFramesFourAndFiveWhenMetalIsFull() {
        var buffer = StartupBuffer<Int>()
        var sent = [Int]()
        var busy = 0
        for tick in 0..<5 {
            XCTAssertTrue(buffer.protects(.proRes4K, tick: Int64(tick)))
            XCTAssertTrue(buffer.enqueue(tick * 2000, tick: Int64(tick)))
            if let next = buffer.next(inFlight: busy) {
                sent.append(next.frame)
                buffer.submitted()
                busy += 1
            }
        }
        XCTAssertEqual(sent, [0, 2000, 4000])
        XCTAssertNil(buffer.next(inFlight: 3))
        XCTAssertEqual(buffer.next(inFlight: 2)?.tick, 3)
        // Simulate an unavailable writer surface. Retry the very same head.
        XCTAssertEqual(buffer.next(inFlight: 2)?.frame, 6000)
        while let next = buffer.next(inFlight: 2) {
            sent.append(next.frame)
            buffer.submitted()
        }
        XCTAssertEqual(sent, [0, 2000, 4000, 6000, 8000])
        XCTAssertTrue(buffer.isEmpty)
    }

    func testStartupBoundAndDrainAcrossCutoff() {
        var buffer = StartupBuffer<Int>()
        XCTAssertFalse(buffer.protects(.hd30, tick: 0))
        XCTAssertFalse(buffer.protects(.mixedPro, tick: 0))
        XCTAssertFalse(buffer.protects(.proRes4K, tick: 30))
        for tick in 27...29 { XCTAssertTrue(buffer.enqueue(tick, tick: Int64(tick))) }
        XCTAssertTrue(buffer.protects(.proRes4K, tick: 30))
        XCTAssertFalse(buffer.enqueue(30, tick: 30))
        XCTAssertEqual(buffer.next(inFlight: 0)?.frame, 27)
        buffer.cancel()
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertFalse(buffer.protects(.proRes4K, tick: 31))
    }

    func testPeakGuardLeavesNormalLevelsAlone() {
        let input = SIMD2<Float>(0.5, -0.125)
        XCTAssertEqual(VoiceFilter.protect(input), input)
        XCTAssertEqual(VoiceFilter.protect(SIMD2<Float>(.nan, .infinity)), .zero)
    }

    func testPeakGuardKeepsStereoBalanceAndHeadroom() {
        var last: Float = 0
        for i in 0...2000 {
            let level = Float(i) / 1000
            let out = VoiceFilter.protect(SIMD2<Float>(-level, level / 2))
            XCTAssertLessThanOrEqual(abs(out.x), 0.701)
            XCTAssertGreaterThanOrEqual(abs(out.x), last)
            XCTAssertEqual(out.y, -out.x / 2, accuracy: 0.00001)
            last = abs(out.x)
        }
    }

    func testHighVolumeModeIsExplicitAndIncludesBothCopiesInStorage() throws {
        let pro = CaptureProfile.mixedPro
        XCTAssertTrue(pro.isExact)
        XCTAssertFalse(CaptureProfile(.uhd, 60, .uhd, 60, quality: .proResLT).isExact)
        XCTAssertFalse(CaptureProfile(.uhd, 60, .hd, 60, quality: .proResLT, log: true).isExact)
        XCTAssertFalse(CaptureProfile.choices(log: false).contains(pro))
        XCTAssertEqual(pro.totalBitRate, 264_000_000)
        XCTAssertGreaterThan(StorageBudget(profile: pro).minimum, 2_800_000_000)
        let data = try JSONEncoder().encode(pro)
        XCTAssertEqual(try JSONDecoder().decode(CaptureProfile.self, from: data), pro)
        let mixed50 = CaptureProfile(.uhd, 50, .hd, 50)
        XCTAssertEqual(pro.nextLower(in: [pro, mixed50, .mixed30, .hd60]), mixed50)
        XCTAssertFalse(pro.fits(under: .uhd60))
    }

    func testAlignedProResUsesBothCropsWithoutUpscale() throws {
        for rotation in SensorRotation.allCases {
            let profile = CaptureProfile.alignedHQ(rotation)
            let frame = try Framing(sensor: Size2(3840, 2160), rotation: rotation, profile: profile)
            XCTAssertTrue(profile.isExact)
            XCTAssertFalse(frame.horizontal.upscales)
            XCTAssertFalse(frame.vertical.upscales)
            XCTAssertEqual(profile.totalBitRate, CaptureProfile.proRes4K.totalBitRate)
            let dual = try Framing(sensor: Size2(3840, 2160), rotation: rotation, profile: .uhd30)
            XCTAssertNotEqual(dual.horizontal.upscales, dual.vertical.upscales)
        }
        let portrait = CaptureProfile.portraitHQ
        XCTAssertEqual(try JSONDecoder().decode(CaptureProfile.self, from: JSONEncoder().encode(portrait)), portrait)
        let lower = CaptureProfile(.hd, 30, .uhd, 30)
        XCTAssertEqual(portrait.nextLower(in: [.hd30, lower]), lower)
    }

    func testProResHQHorizontalWithHEVCFallback() throws {
        let pro = CaptureProfile.proRes4K
        XCTAssertTrue(pro.isExact)
        XCTAssertTrue(pro.quality.proRes)
        XCTAssertFalse(CaptureProfile(.uhd, 60, .hd, 60, quality: .proResHQ).isExact)
        XCTAssertFalse(CaptureProfile(.uhd, 30, .hd, 30, quality: .proResHQ, hdr: true).isExact)
        XCTAssertFalse(CaptureProfile.choices(log: false).contains { $0.quality.proRes })
        // Apple's 29.97 FPS targets: 884 Mb/s for 4K and 220 Mb/s for 1080p. About 8 GB per minute.
        XCTAssertEqual(pro.totalBitRate, 1_104_000_000)
        XCTAssertEqual(Double(pro.totalBitRate) / 8 * 60 / 1e9, 8.28, accuracy: 0.01)
        XCTAssertGreaterThan(StorageBudget(profile: pro).minimum, 2 * StorageBudget(profile: .mixed30).minimum)
        XCTAssertEqual(try JSONDecoder().decode(CaptureProfile.self, from: JSONEncoder().encode(pro)), pro)
        XCTAssertEqual(pro.nextLower(in: [pro, .uhd30, .mixed30, .hd30]), .mixed30)
        XCTAssertEqual(pro.nextLower(in: [pro, .hd30]), .hd30)
        XCTAssertEqual(pro.label, "H 4K · 30 / V 1080p · 30 ProRes HQ")
    }

    func testHDRIsItsOwnColourFamilyAndOldReceiptsStaySDR() throws {
        let hdr = CaptureProfile(.uhd, 30, .hd, 30, hdr: true)
        XCTAssertTrue(hdr.isExact)
        XCTAssertTrue(hdr.tenBit)
        XCTAssertFalse(CaptureProfile.mixed30.tenBit)
        XCTAssertFalse(CaptureProfile(.uhd, 30, .hd, 30, log: true, hdr: true).isExact)
        XCTAssertTrue(CaptureProfile.choices(log: true, hdr: true).isEmpty)
        let family = CaptureProfile.choices(log: false, hdr: true)
        XCTAssertFalse(family.isEmpty)
        XCTAssertTrue(family.allSatisfy { $0.hdr && !$0.log && !$0.quality.proRes && $0.isExact })
        XCTAssertNotEqual(hdr.id, CaptureProfile.mixed30.id)
        XCTAssertEqual(CaptureProfile.mixed30.id, "2160-30/1080-30/1/false", "SDR ids are unchanged")
        XCTAssertTrue(hdr.label.hasSuffix(" HDR"))
        XCTAssertEqual(hdr.colorTitle, "HDR HLG 10 bits")
        XCTAssertFalse(hdr.fits(under: .uhd60), "No silent fallback from HDR to SDR")
        XCTAssertFalse(CaptureProfile.mixed30.fits(under: CaptureProfile(.uhd, 60, .uhd, 60, hdr: true)))
        let lower = try XCTUnwrap(hdr.nextLower(in: family))
        XCTAssertTrue(lower.hdr && lower < hdr)

        XCTAssertEqual(try JSONDecoder().decode(CaptureProfile.self, from: JSONEncoder().encode(hdr)), hdr)
        // A 0.3 receipt has no "hdr" key.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(CaptureProfile.mixed30)) as? [String: Any])
        old.removeValue(forKey: "hdr")
        let decoded = try JSONDecoder().decode(CaptureProfile.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(decoded, .mixed30)
        XCTAssertFalse(decoded.hdr)
    }

    func testRealClockOffsetsDoNotRejectSamplesOrReverseDivisorPhase() throws {
        for (rate, actual) in [(50, 49.98310856), (60, 59.9768), (60, 59.998), (60, 60.012)] {
            var source = SensorCadence()
            let slow = FrameCadence(sourceRate: rate, targetRate: rate / 2)
            var last = 0.0
            var selected = 1 // The first sample is tick zero.
            for index in 1..<(rate * 1800) {
                // Add a small exposure jitter around the half-tick crossings.
                let jitter = index.isMultiple(of: 2) ? 0.00002 : -0.00002
                let time = (Double(index) / actual + jitter) * 60000
                let timestamp = time.rounded() / 60000
                let gaps = source.advance(elapsed: timestamp - last, fps: rate)
                guard gaps == 0, source.tick == Int64(index) else {
                    return XCTFail("Clock drift changed frame \(index) at \(actual) FPS")
                }
                if slow.accepts(source.tick) { selected += 1 }
                last = timestamp
            }
            XCTAssertEqual(selected, rate * 900)
        }
    }

    func testMissingIntervalsAndDuplicateTimesRemainVisible() {
        var clock = SensorCadence()
        let slow = FrameCadence(sourceRate: 60, targetRate: 30)
        XCTAssertEqual(clock.advance(elapsed: 0.01668, fps: 60), 0)
        XCTAssertFalse(slow.accepts(clock.tick))
        for value in [Double.nan, .infinity, .greatestFiniteMagnitude, -0.02, 0, 0.004] {
            XCTAssertNil(clock.advance(elapsed: value, fps: 60))
            XCTAssertEqual(clock.tick, 1)
        }
        XCTAssertEqual(clock.advance(elapsed: 0.03335, fps: 60), 1)
        XCTAssertEqual(clock.tick, 3)
        XCTAssertFalse(slow.accepts(clock.tick))
        XCTAssertEqual(clock.advance(elapsed: 0.05003, fps: 60), 2)
        XCTAssertEqual(clock.tick, 6)
        XCTAssertTrue(slow.accepts(clock.tick))
        XCTAssertNil(clock.advance(elapsed: 0.1, fps: 0))
    }

    func testIndependentOutputsAndExactRateDivisors() throws {
        for profile in CaptureProfile.choices(log: false) {
            XCTAssertTrue(profile.isExact)
            for side in VideoSide.allCases {
                let mode = profile[side]
                let gate = FrameCadence(sourceRate: profile.fps, targetRate: mode.fps)
                let actual = (0..<Int64(profile.fps * 10)).filter { gate.accepts($0) }
                XCTAssertEqual(actual.count, 10 * mode.fps)
                XCTAssertEqual(Set(actual).count, actual.count)
            }
        }
        let p = CaptureProfile(.uhd, 60, .hd, 30)
        XCTAssertEqual(p.totalBitRate, 72_000_000)
        XCTAssertEqual(VideoSide.horizontal.size(for: p), Size2(3840, 2160))
        XCTAssertEqual(VideoSide.vertical.size(for: p), Size2(1080, 1920))
        XCTAssertTrue(CaptureProfile(.uhd, 50, .hd, 25).isPAL)
        XCTAssertFalse(CaptureProfile(.hd, 60, .uhd, 25).isExact)
        XCTAssertFalse(FrameCadence(sourceRate: 60, targetRate: 24).accepts(5))
        XCTAssertTrue(CaptureProfile(.hd, 24, .hd, 24).isExact)
        let frame = try Framing(sensor: Size2(3840, 2160), rotation: .up, profile: p)
        XCTAssertNil(frame.enlargedSide)
    }

    func testReceiptMigrationAndAsymmetricDowngrades() throws {
        for (index, p) in CaptureProfile.legacy.enumerated() {
            XCTAssertEqual(try JSONDecoder().decode(CaptureProfile.self, from: Data(String(index).utf8)), p)
        }
        let all = CaptureProfile.choices(log: false)
        XCTAssertEqual(CaptureProfile.uhd60.nextLower(in: all), CaptureProfile(.uhd, 60, .hd, 60))
        XCTAssertEqual(CaptureProfile(.uhd, 50, .hd, 50).nextLower(in: all), CaptureProfile(.uhd, 25, .hd, 25))
        for mode in all {
            var current = mode
            var seen = Set<CaptureProfile>()
            while let next = current.nextLower(in: all) {
                XCTAssertTrue(next.fits(under: current))
                XCTAssertTrue(seen.insert(next).inserted)
                XCTAssertLessThan(next, current)
                current = next
            }
            let bytes = try JSONEncoder().encode(mode)
            XCTAssertEqual(try JSONDecoder().decode(CaptureProfile.self, from: bytes), mode)
        }
    }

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
        XCTAssertEqual(CaptureProfile.uhd30.nextLower(in: CaptureProfile.legacy), .hd30)
        XCTAssertEqual(CaptureProfile.uhd60.nextLower(in: supported), .hd60)
        XCTAssertNil(CaptureProfile.economy.nextLower(in: supported))
        for mode in CaptureProfile.legacy {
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
            QualityPolicy.evaluate(current: mode, supported: CaptureProfile.legacy,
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
        let all = CaptureProfile.legacy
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
        for profile in CaptureProfile.legacy {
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
        XCTAssertEqual(StorageBudget.maximumPCMRate, 24_576_000)
        let hd = StorageBudget(profile: .hd30)
        XCTAssertEqual(hd.reserve, 300 * 1024 * 1024)
        XCTAssertEqual(hd.minimum, 600 * 1024 * 1024)
        XCTAssertEqual(hd.estimatedMinutes(available: hd.reserve + 400_752_000), 1)
        XCTAssertEqual(hd.estimatedMinutes(available: hd.reserve + 400_751_999), 0)
        let high = StorageBudget(profile: .uhd60)
        XCTAssertEqual(high.reserve, 496_980_000)
        XCTAssertEqual(high.minimum, 795_168_000)
        XCTAssertEqual(high.estimatedMinutes(available: high.reserve + 1_192_752_000), 1)
    }
}

extension CaptureTests {
    func testMultiCamMatchesOnceWithinHalfPeriodAndBoundsBacklog() {
        var m = FrameMatcher<Int>()
        XCTAssertNil(m.push(0, time: 0.000, secondary: false, fps: 30))
        XCTAssertNil(m.push(1, time: 0.033, secondary: false, fps: 30))
        let a = m.push(2, time: 0.040, secondary: true, fps: 30)
        XCTAssertEqual(a?.0, 1)
        XCTAssertEqual(a?.1, 2)
        XCTAssertEqual(m.discarded, 1)
        XCTAssertNil(m.push(3, time: 0.071, secondary: true, fps: 30))
        XCTAssertEqual(m.push(4, time: 0.067, secondary: false, fps: 30)?.1, 3)
        for n in 5...14 { XCTAssertNil(m.push(n, time: Double(n) / 30, secondary: true, fps: 30)) }
        XCTAssertEqual(m.discarded, 8)
        XCTAssertNil(m.push(15, time: .nan, secondary: false, fps: 30))
        XCTAssertEqual(m.discarded, 9)
    }

    func testOlderSegmentDecodesAndRetainsExportHistory() throws {
        var legacy = Segment(id: SegmentKey(), created: Date(), profile: .uhd30)
        legacy.written = [.horizontal, .vertical]
        legacy.exported[.vertical] = .saved
        let saved = try JSONEncoder().encode(legacy)
        var record = try XCTUnwrap(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
        record["profile"] = 3
        let current = try JSONDecoder().decode(Segment.self, from: JSONSerialization.data(withJSONObject: record))
        XCTAssertEqual(current.id, legacy.id)
        XCTAssertEqual(current.profile, .uhd30)
        XCTAssertEqual(current.exported[.vertical], .saved)
        XCTAssertNil(current.horizontalFrames)
    }

    func testNoSideIsRaisedByEmergencyFallback() {
        let options = CaptureProfile.choices(log: true)
        for mode in options {
            let decision = QualityPolicy.preview(current: mode, supported: options, load: .serious)
            if case let .reduce(next) = decision {
                XCTAssertTrue(next.fits(under: mode))
                XCTAssertEqual(next.quality, .eco)
                XCTAssertEqual(next.log, mode.log)
                XCTAssertFalse(next.isUHD)
                XCTAssertLessThanOrEqual(next.fps, 30)
            }
        }
    }
}
