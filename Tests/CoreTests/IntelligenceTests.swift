import XCTest
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

final class IntelligenceTests: XCTestCase {
    let source = Size2(3840, 2160)

    func testBlackPreviewRequiresContinuousSamplesAndClearsWithLight() {
        var monitor = BlackPreviewMonitor()
        var light = LumaStats()
        XCTAssertFalse(light.allBlack)
        light.add(0)
        XCTAssertFalse(monitor.update(light, at: 0))
        XCTAssertFalse(monitor.update(light, at: 1))
        XCTAssertTrue(monitor.update(light, at: 2))
        XCTAssertFalse(monitor.update(light, at: 7))
        XCTAssertFalse(monitor.update(light, at: 8))
        XCTAssertTrue(monitor.update(light, at: 9))
        light.add(0.001)
        XCTAssertFalse(monitor.update(light, at: 10))
        XCTAssertFalse(monitor.update(light, at: 13))
    }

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

final class AudioHeadroomTests: XCTestCase {
    func testSilenceAndLowSignalHaveUnityGain() throws {
        for peak: Float in [0, 0.1, 0.5] {
            var policy = try AudioHeadroom(peak: peak)
            XCTAssertEqual(policy.gain, 1)
            XCTAssertTrue(try policy.accept(decodedPeak: peak))
            XCTAssertEqual(policy.attempt, 1)
        }
    }

    func testRetryUsesAbsoluteGainAndFailsClosed() throws {
        var policy = try AudioHeadroom(peak: 1)
        XCTAssertEqual(policy.gainDB, -1.2, accuracy: 1e-6)
        for index in 1...3 {
            XCTAssertFalse(try policy.accept(decodedPeak: 1))
            XCTAssertEqual(policy.gainDB, -1.2 - Double(index) * 1.4, accuracy: 1e-6)
        }
        XCTAssertEqual(policy.attempt, 4)
        XCTAssertThrowsError(try policy.accept(decodedPeak: 1))
        XCTAssertThrowsError(try AudioHeadroom(peak: .nan))
        XCTAssertThrowsError(try policy.accept(decodedPeak: .infinity))
    }

    func testStereoInterSamplePeakAcrossPacketsAndTail() throws {
        let signal: [Float] = (0..<64).flatMap { _ in [0, 0.8, 0, 0.8, 0, -0.8, 0, -0.8] }
        var whole = try AudioPeak(channels: 2)
        var split = try AudioPeak(channels: 2)
        try whole.append(signal)
        for i in stride(from: 0, to: signal.count, by: 2) {
            try split.append(Array(signal[i...i + 1]))
        }
        XCTAssertEqual(split.frames, 256)
        XCTAssertEqual(try split.finish(), try whole.finish())
        XCTAssertGreaterThan(try whole.finish(), 1)
        var tail = try AudioPeak(channels: 1)
        try tail.append([0, 0, 0.98, 0.98])
        XCTAssertGreaterThan(try tail.finish(), 1)
        var policy = try AudioHeadroom(peak: split.finish())
        XCTAssertLessThan(policy.gain, 0.8)
        XCTAssertFalse(try policy.accept(decodedPeak: 0.9))
        XCTAssertTrue(try policy.accept(decodedPeak: 0.85))
    }

    func testPresentationTrimsPrimingAndPaddingAcrossMultiplePackets() throws {
        var window = try AudioPresentation(total: 1600)
        XCTAssertNil(try window.accept(index: -2112, count: 1024))
        XCTAssertNil(try window.accept(index: -1088, count: 1024))
        XCTAssertEqual(try window.accept(index: -64, count: 1024), 64..<1024)
        XCTAssertEqual(try window.accept(index: 960, count: 1024), 0..<640)
        XCTAssertNil(try window.accept(index: 1984, count: 1024))
        XCTAssertEqual(window.cursor, 1600)
        XCTAssertNoThrow(try window.finish())
    }

    func testPresentationRejectsHolesOverlapAndEarlyEnd() throws {
        var window = try AudioPresentation(total: 1600)
        _ = try window.accept(index: 0, count: 800)
        XCTAssertThrowsError(try window.accept(index: 801, count: 799))
        XCTAssertThrowsError(try window.accept(index: 799, count: 801))
        XCTAssertThrowsError(try window.finish())
        XCTAssertEqual(window.cursor, 800)
    }

    func testMalformedInputNeverVerifies() throws {
        XCTAssertThrowsError(try AudioPeak(channels: 3))
        var meter = try AudioPeak(channels: 2)
        XCTAssertThrowsError(try meter.finish())
        XCTAssertThrowsError(try meter.append([0]))
        XCTAssertThrowsError(try meter.append([0, .nan]))
    }
}

final class AudioAlignmentTests: XCTestCase {
    private func scan(_ signal: [Float], channels: Int = 1, packet: Int = 1024) throws -> AudioLandmarks {
        var meter = try AudioLandmarks(frames: signal.count / channels, channels: channels)
        for start in stride(from: 0, to: signal.count, by: packet * channels) {
            try meter.append(Array(signal[start..<min(start + packet * channels, signal.count)]))
        }
        return meter
    }

    func testOneSampleAtBothMicrophoneRatesIsNotClockRounding() {
        for rate: Int32 in [44_100, 48_000] {
            let step = 1 / Double(rate)
            XCTAssertTrue(AudioClock.sameSample(delta: 0.49 * step, rate: rate))
            XCTAssertTrue(AudioClock.sameSample(delta: -0.49 * step, rate: rate))
            XCTAssertFalse(AudioClock.sameSample(delta: (100 + step) - 100, rate: rate))
            XCTAssertFalse(AudioClock.sameSample(delta: -step, rate: rate))
            XCTAssertFalse(AudioClock.sameSample(delta: 1.0 / 60_000, rate: rate))
            XCTAssertFalse(AudioClock.sameSample(delta: .nan, rate: rate))
        }
    }

    func testContentDelayWithIdenticalDurationAndDifferentPacketSizes() throws {
        let signal = (0..<8192).map(SyncProbe.sample)
        let source = try scan(signal, packet: 1470)
        for lag in [-1024, -1, 0, 1, 1024] {
            let copy: [Float] = signal.indices.map { i in
                signal.indices.contains(i - lag) ? 0.57 * signal[i - lag] : 0
            }
            let shift = try source.detectedShift(in: scan(copy))
            XCTAssertEqual(shift, lag == 0 ? nil : lag)
        }
    }

    func testDriftOnlyOnRightChannelNearEnd() throws {
        let signal = (0..<12_000).map(SyncProbe.sample)
        let stereo = signal.flatMap { [$0, -$0] }
        var copy = stereo
        for i in 9000..<signal.count { copy[i * 2 + 1] = -signal[i - 1] }
        let source = try scan(stereo, channels: 2, packet: 1600)
        XCTAssertEqual(try source.detectedShift(in: scan(copy, channels: 2)), 1)
    }

    func testSilentAndPeriodicWindowsAreInconclusive() throws {
        let zeros = [Float](repeating: 0, count: 8192)
        let silent = try scan(zeros)
        XCTAssertNil(try silent.detectedShift(in: silent))
        let tone = zeros.indices.map { Float(sin(Double($0) * Double.pi / 8)) }
        let shifted = Array(tone.dropFirst(3)) + Array(tone.prefix(3))
        XCTAssertNil(try scan(tone).detectedShift(in: scan(shifted)))
        let brief = try scan(Array(tone.prefix(100)))
        XCTAssertNil(try brief.detectedShift(in: brief))
    }

    func testInterruptedOrMisalignedAudioScanCannotValidate() throws {
        var partial = try AudioLandmarks(frames: 4096, channels: 2)
        try partial.append([0, 0])
        XCTAssertThrowsError(try partial.detectedShift(in: partial))
        XCTAssertThrowsError(try partial.append([0]))
        XCTAssertThrowsError(try partial.append([Float](repeating: 0, count: 8192)))
    }
}

final class HDCalibrationTests: XCTestCase {
    func testTimelineExaminesEveryFrameEvenWhenEndpointsMatch() throws {
        var timeline = HDTimeline()
        XCTAssertNil(timeline.maxDifferenceMS)
        for i in 0..<216_000 { timeline.add(Double(i) / 60, side: .horizontal) }
        XCTAssertNil(timeline.maxDifferenceMS)
        for i in 0..<216_000 {
            timeline.add(Double(i) / 60 + (i == 88_000 ? 0.004 : 0), side: .vertical)
        }
        XCTAssertEqual(try XCTUnwrap(timeline.maxDifferenceMS), 4, accuracy: 0.00001)
        timeline.add(3600, side: .vertical)
        XCTAssertNil(timeline.maxDifferenceMS)
    }

    func testDefaultMatrixNeverRequestsUHDOrChangesRate() {
        let steps = HDPlan().steps
        XCTAssertEqual(steps.map(\.multi), [false, true, false, true])
        XCTAssertEqual(steps.map(\.profile.fps), [30, 30, 60, 60])
        for step in steps {
            XCTAssertTrue(step.profile.isExact)
            XCTAssertFalse(step.profile.isUHD || step.profile.tenBit)
            XCTAssertEqual(step.profile.minimumFPS, step.profile.fps)
            XCTAssertEqual(step.profile.quality, .high)
            XCTAssertEqual(step.seconds, 60)
            XCTAssertFalse(step.pause)
        }
    }

    func testOrientationsOnlyAffectPairedCameras() throws {
        for layout in OutputLayout.allCases {
            var plan = HDPlan(rate: .sixty, seconds: 3600, quality: .standard, layout: layout, pause: true)
            XCTAssertEqual(plan.steps.map(\.profile.layout), [.hv, layout])
            plan.cameras = .pair
            XCTAssertEqual(plan.steps.count, 1)
            XCTAssertEqual(plan.steps.first?.profile, CaptureProfile.hd60.withLayout(layout))
            XCTAssertTrue(try XCTUnwrap(plan.steps.first).pause)
            plan.cameras = .rear
            plan.rate = .thirty
            XCTAssertEqual(plan.steps.map(\.profile), [.hd30])
        }
    }

    func testBudgetUsesLargestPairAndRejectsUnplannedDurations() throws {
        for seconds in HDPlan.durations {
            let plan = HDPlan(seconds: seconds)
            let largest = try XCTUnwrap(plan.steps.last)
            let expected = try XCTUnwrap(StorageBudget(profile: largest.profile).trialBytes(seconds: seconds))
            XCTAssertEqual(plan.requiredSpace, expected)
            XCTAssertGreaterThan(expected, Int64(largest.profile.totalBitRate / 8 * seconds))
        }
        XCTAssertNil(HDPlan(seconds: 0).requiredSpace)
        XCTAssertTrue(HDPlan(quality: .eco).steps.isEmpty)
        XCTAssertTrue(HDPlan(quality: .proResLT).steps.isEmpty)
    }

    private var clean: HDMeasurement {
        HDMeasurement(fpsA: 59.975, fpsB: 59.975, framesA: 3599, framesB: 3599,
                      duration: 60.01, maxOffsetMS: 0.1, losses: 0, audioGaps: 0,
                      peak: 0.7, load: .elevated, pauseCount: 0, filesOK: true)
    }

    func testRefusesFallbackGapsShortTakesAndThermalEvents() throws {
        let target = try XCTUnwrap(HDPlan().steps.last)
        XCTAssertNil(clean.problem(for: target))
        let failures: [(inout HDMeasurement) -> Void] = [
            { $0.fpsB = 30 }, { $0.fpsA = 59.0 }, { $0.framesB -= 1 },
            { $0.losses = 1 }, { $0.audioGaps = 1 }, { $0.audioGaps = nil },
            { $0.maxOffsetMS = 17 }, { $0.peak = 1 }, { $0.peak = nil },
            { $0.peak = 0 }, { $0.peak = .nan }, { $0.duration = 59.6 },
            { $0.load = .serious }, { $0.filesOK = false }, { $0.pauseCount = 1 }
        ]
        for change in failures {
            var measurement = clean
            change(&measurement)
            XCTAssertNotNil(measurement.problem(for: target))
        }
        let paused = try XCTUnwrap(HDPlan(pause: true).steps.last)
        XCTAssertNotNil(clean.problem(for: paused))
        var resumed = clean
        resumed.pauseCount = 1
        XCTAssertNil(resumed.problem(for: paused))
    }

    func testTwoSeparatePassesWithMatchingConditionsAndNoInterveningFailure() throws {
        let first = HDEvidence(run: UUID(), scenario: "pair60", passed: true)
        let other = HDEvidence(run: UUID(), scenario: "rear60", passed: true)
        let failed = HDEvidence(run: UUID(), scenario: "pair60", passed: false)
        let next = HDEvidence(run: UUID(), scenario: "pair60", passed: true)
        XCTAssertFalse(HDEvidence.confirmed(first, previous: [first, other]))
        XCTAssertFalse(HDEvidence.confirmed(next, previous: [first, failed]))
        XCTAssertFalse(HDEvidence.confirmed(failed, previous: [first]))
        XCTAssertTrue(HDEvidence.confirmed(next, previous: [first, other]))
        XCTAssertEqual(try JSONDecoder().decode(HDEvidence.self, from: JSONEncoder().encode(first)), first)
    }
}
