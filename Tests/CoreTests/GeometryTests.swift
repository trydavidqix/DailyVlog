// HorizonCamera · Eabusham2 · MIT · ce39bdee44. Selected geometry tests.
import XCTest
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

final class GeometryTests: XCTestCase {
    func testCameraFillOnEveryOrientationAndOutput() throws {
        for layout in OutputLayout.allCases {
            for turn in SensorRotation.allCases {
                var changes = FrameAdjustments()
                changes.horizontal.zoom = 0.31640625
                changes.vertical.zoom = 0.1
                changes.fillOutputs()
                let frame = try Framing(sensor: Size2(1920, 1080), rotation: turn,
                                        profile: CaptureProfile.economy.withLayout(layout), adjustments: changes)
                for side in VideoSide.allCases {
                    let plan = frame[side]
                    XCTAssertEqual(plan.zoom, 1)
                    XCTAssertEqual(plan.textureRows.0.w, 0)
                    for x in [0.0, 1.0] {
                        for y in [0.0, 1.0] { XCTAssertNotNil(plan.normalizedSource(Point2(x, y))) }
                    }
                }
                changes.vertical.zoom = 1.5
                changes.fillOutputs()
                XCTAssertEqual(changes.vertical.zoom, 1.5)
            }
        }
    }

    func testMonitorTracksStallsButIgnoresPausesAndInvalidTimes() throws {
        var report = PreviewTiming()
        for value in [1.0, 1.033, 1.100, 1.255, 1.255, 1.1, .nan] { report.accept(value) }
        report.pause()
        for i in 0...3600 { report.accept(100 + Double(i) / 30) }
        XCTAssertEqual(report.frames, 3605)
        XCTAssertEqual(report.intervals, 3603)
        XCTAssertEqual(report.seconds, 120.255, accuracy: 0.00001)
        XCTAssertEqual(report.maxMS, 155, accuracy: 0.00001)
        XCTAssertEqual(report.peakAtSeconds, 0.100, accuracy: 0.00001)
        XCTAssertEqual(report.over50ms, 2)
        XCTAssertEqual(report.over100ms, 1)
        XCTAssertEqual(report.firstGapsMS.count, 180)
        let encoded = try JSONEncoder().encode(report)
        var resumed = try JSONDecoder().decode(PreviewTiming.self, from: encoded)
        resumed.accept(300)
        XCTAssertEqual(resumed.intervals, 3603)
        XCTAssertLessThan(encoded.count, 8192)
    }

    func testPreviewUsesSourceTimeAndRestartsWithoutBurst() {
        for (rate, limit) in [(30, 30), (60, 30), (30, 12), (60, 15), (30, 20)] {
            var gate = PreviewCadence()
            let chosen = (0..<(rate * 30)).filter { i in
                let t = 1500 + Double(i) / Double(rate) + (i.isMultiple(of: 2) ? 0.00002 : 0)
                return gate.accepts(pts: t, sourceRate: rate, limit: limit)
            }
            XCTAssertEqual(chosen.count, limit * 30)
            XCTAssertTrue(gate.accepts(pts: 1600, sourceRate: rate, limit: limit))
            XCTAssertTrue(gate.accepts(pts: 0, sourceRate: rate, limit: limit))
        }
    }

    func testHDPreviewScalesBeforeReducingCadence() {
        for multi in [true, false] {
            for eco in [true, false] {
                for load in [LoadLevel.normal, .elevated, .serious, .critical] {
                    let monitor = HDPreviewBudget(load: load, eco: eco, busy: true, multi: multi)
                    XCTAssertEqual(monitor.fps, load == .critical ? 12 : 30)
                    if load >= .serious { XCTAssertEqual(monitor.scale, 1.0 / 3) }
                    if eco { XCTAssertLessThanOrEqual(monitor.scale, 0.5) }
                }
            }
        }
    }

    func testIndependentFrontBackLayoutsAndLegacyGeometry() throws {
        let cases: [(OutputLayout, Bool, Bool)] = [(.hv, true, false), (.vh, false, true),
                                                  (.hh, true, true), (.vv, false, false)]
        var identifiers = Set<String>()
        for (layout, rearWide, frontWide) in cases {
            let profile = CaptureProfile.mixed30.withLayout(layout)
            identifiers.insert(profile.id)
            let data = try JSONEncoder().encode(profile)
            XCTAssertEqual(try JSONDecoder().decode(CaptureProfile.self, from: data), profile)
            let smaller = CaptureProfile.hd30.withLayout(layout)
            XCTAssertEqual(profile.nextLower(in: [smaller, .hd30]), smaller)
            XCTAssertEqual(QualityPolicy.preview(current: profile, supported: [smaller, .hd30], load: .serious),
                           .reduce(smaller))
            for rotation in SensorRotation.allCases {
                let rear = try Framing(sensor: Size2(3840, 2160), rotation: rotation, profile: profile)
                let front = try Framing(sensor: Size2(1920, 1080), rotation: rotation, profile: profile)
                XCTAssertEqual(rear.horizontal.output, rearWide ? Size2(3840, 2160) : Size2(2160, 3840))
                XCTAssertEqual(front.vertical.output, frontWide ? Size2(1920, 1080) : Size2(1080, 1920))
            }
            for channel in VideoSide.allCases {
                let other: VideoSide = channel == .horizontal ? .vertical : .horizontal
                for orientation in VideoSide.allCases {
                    let changed = layout.changing(channel, to: orientation)
                    XCTAssertEqual(changed[channel], orientation)
                    XCTAssertEqual(changed[other], layout[other])
                }
            }
            var segment = Segment(id: SegmentKey(), created: Date(), profile: profile)
            segment.cameraLabels = [.horizontal: "Traseira", .vertical: "Frontal"]
            let receipt = try JSONDecoder().decode(Segment.self, from: JSONEncoder().encode(segment))
            XCTAssertEqual(receipt.outputTitle(.horizontal), "Traseira · \(layout[.horizontal].ratio)")
            XCTAssertEqual(receipt.outputTitle(.vertical), "Frontal · \(layout[.vertical].ratio)")
            XCTAssertNotEqual(receipt.id.videoName(.horizontal), receipt.id.videoName(.vertical))
        }
        XCTAssertEqual(identifiers.count, 4)
        let encoded = try JSONEncoder().encode(CaptureProfile.landscapeLT)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "layout")
        let data = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertEqual(try JSONDecoder().decode(CaptureProfile.self, from: data), .landscapeLT)
    }

    func testSyncMarkersStayInsideBothCropsAtEveryRotation() throws {
        let cases: [(Size2, CaptureProfile, Double)] = [
            (Size2(3840, 2160), .hd30, 32),
            (Size2(3840, 2160), .landscapeLT, 32),
            (Size2(3840, 2160), .portraitLT, 32),
            (Size2(3840, 2160), .proRes4K, 32),
            (Size2(3840, 2160), .portraitHQ, 32),
            (Size2(1920, 1080), CaptureProfile(.hd, 60, .hd, 30), 16)
        ]
        for (sensor, profile, pitch) in cases {
            for rotation in SensorRotation.allCases {
                let framing = try Framing(sensor: sensor, rotation: rotation, profile: profile)
                for side in VideoSide.allCases {
                    let plan = framing[side]
                    for bit in 0..<16 {
                        let x = plan.output.center.x + floor((Double(bit) + 0.5) * pitch * plan.scale)
                        XCTAssertLessThan(x, plan.output.width)
                        let source = plan.outputToSource(Point2(x, plan.output.center.y))
                        XCTAssertEqual(Int(abs(source.x - plan.source.center.x) / pitch), bit)
                    }
                }
            }
        }
    }

    func testFirstPairUsesActual4KCropAndConsentForThatSideOnly() throws {
        for side in VideoSide.allCases {
            let profile: CaptureProfile = side == .horizontal ? .landscapeLT : .portraitLT
            let other: VideoSide = side == .horizontal ? .vertical : .horizontal
            let none = UpscaleConsent(profile: profile, enlarged: [other])
            let approved = UpscaleConsent(profile: profile, enlarged: [side])
            XCTAssertTrue(none.sides.isEmpty)
            for rotation in SensorRotation.allCases {
                let source = rotation.orientedSize(Size2(3840, 2160))
                let plan = try ViewCrop().plan(source: source, output: side.size(for: profile))
                let native = source == side.size(for: profile)
                XCTAssertEqual(none.permits(plan, side: side, active: profile), native)
                XCTAssertTrue(approved.permits(plan, side: side, active: profile))
                let zoom = try ViewCrop(zoom: 2).plan(source: source, output: side.size(for: profile))
                XCTAssertFalse(none.permits(zoom, side: side, active: profile))
                XCTAssertFalse(approved.permits(zoom, side: side, active: .uhd30))
                XCTAssertTrue(none.permits(zoom, side: other, active: profile))
            }
        }
    }

    func testFullTurnNeverExposesCorners() throws {
        for source in [Size2(2160, 3840), Size2(1080, 1920), Size2(3024, 4032)] {
            for output in [Size2(1920, 1080), Size2(1080, 1920), Size2(1080, 1080)] {
                for degree in stride(from: -720.0, through: 720, by: 3) {
                    for target in [Point2(-900, 9999), source.center, Point2(10000, -800)] {
                        let p = try CropGeometry.plan(source: source, output: output,
                            angle: degree * .pi / 180, zoom: 1.4, fullTurn: true,
                            reserve: 0.80, requestedCenter: target)
                        for corner in [Point2(0, 0), Point2(output.width, 0),
                                       Point2(0, output.height), Point2(output.width, output.height)] {
                            let s = p.outputToSource(corner)
                            XCTAssertGreaterThanOrEqual(s.x, -1e-7)
                            XCTAssertGreaterThanOrEqual(s.y, -1e-7)
                            XCTAssertLessThanOrEqual(s.x, source.width + 1e-7)
                            XCTAssertLessThanOrEqual(s.y, source.height + 1e-7)
                        }
                    }
                }
            }
        }
    }
    func testNonHorizonCropAlsoHasNoBlackCorners() throws {
        for degree in stride(from: 0.0, through: 360, by: 5) {
            let p = try CropGeometry.plan(source: Size2(2160,3840), output: Size2(1920,1080),
                angle: degree * .pi / 180, fullTurn: false, requestedCenter: Point2(0,0))
            for c in [Point2(0,0), Point2(1920,0), Point2(0,1080), Point2(1920,1080)] {
                let s = p.outputToSource(c)
                XCTAssertTrue(s.x >= -1e-7 && s.x <= 2160 + 1e-7 && s.y >= -1e-7 && s.y <= 3840 + 1e-7)
            }
        }
    }
    func testNoBreathingOverRotation() throws {
        let scales = try (0...360).map { d in
            try CropGeometry.plan(source: Size2(2160,3840), output: Size2(1920,1080),
                                  angle: Double(d) * .pi / 180, fullTurn: true).scale
        }
        XCTAssertEqual(scales.min()!, scales.max()!, accuracy: 1e-12)
    }
    func testTransformRoundTripAndOffCenterAnchor() throws {
        let p = try CropGeometry.plan(source: Size2(2160,3840), output: Size2(1080,1920),
                                     angle: 1.1, zoom: 3, fullTurn: true)
        let target = Point2(1200,2100), anchor = Point2(0.3,0.7)
        let center = p.centerHolding(target: target, at: anchor)
        let q = try CropGeometry.plan(source: p.source, output: p.output, angle: p.angle,
            zoom: 3, fullTurn: true, requestedCenter: center)
        let mapped = q.sourceToOutput(target)
        XCTAssertEqual(mapped.x, anchor.x * 1080, accuracy: 1e-8)
        XCTAssertEqual(mapped.y, anchor.y * 1920, accuracy: 1e-8)
        let back = q.outputToSource(mapped)
        XCTAssertEqual(back.x, target.x, accuracy: 1e-8)
        XCTAssertEqual(back.y, target.y, accuracy: 1e-8)
    }
    func testClampIsReported() throws {
        let p = try CropGeometry.plan(source: Size2(1080,1920), output: Size2(1920,1080),
                                     angle: .pi/4, fullTurn: true, requestedCenter: Point2(-1,9999))
        XCTAssertTrue(p.wasClamped)
    }
    func testInvalidGeometryIsRejected() {
        XCTAssertThrowsError(try CropGeometry.plan(source: Size2(0,1), output: Size2(1,1), angle: 0, fullTurn: true))
        XCTAssertThrowsError(try CropGeometry.plan(source: Size2(1,1), output: Size2(1,1), angle: .nan, fullTurn: true))
        XCTAssertThrowsError(try CropGeometry.plan(source: Size2(1,1), output: Size2(1,1), angle: 0, zoom: 0, fullTurn: true))
    }
}

final class MonitorGeometryTests: XCTestCase {
    let phones = [CGSize(width: 320, height: 568), CGSize(width: 402, height: 874),
                  CGSize(width: 874, height: 402), CGSize(width: 568, height: 320)]

    func testFrontBackDoesNotZoomLandscapeToFillPhone() {
        let fit = PreviewLayout.fillsBounds(frontBack: true, inset: false, showWhole: false)
        XCTAssertFalse(fit)
        let rect = PreviewLayout.imageRect(image: CGSize(width: 1920, height: 1080), in: phones[1], fill: fit)
        XCTAssertEqual(rect.width, 402, accuracy: 0.001)
        XCTAssertEqual(rect.height, 226.125, accuracy: 0.001)
        XCTAssertTrue(PreviewLayout.fillsBounds(frontBack: false, inset: false, showWhole: false))
        XCTAssertFalse(PreviewLayout.fillsBounds(frontBack: false, inset: true, showWhole: false))
    }

    func testCrossFormatInsetDoesNotCoverSavedArea() {
        for size in phones {
            for layout in OutputLayout.allCases {
                for swapped in [false, true] {
                    let screen = PreviewLayout(size: size, layout: layout, multi: true, frontFirst: false,
                                               floating: true, swapped: swapped, topInset: 62)
                    let horizontal = layout[screen.main] == .horizontal
                    guard horizontal != (size.width > size.height) else { continue }
                    let file = horizontal ? CGSize(width: 16, height: 9) : CGSize(width: 9, height: 16)
                    let saved = PreviewLayout.imageRect(image: file, in: size, fill: false)
                    XCTAssertFalse(saved.intersects(screen.secondary))
                }
            }
        }
    }

    func testFloatingFrontKeepsCameraIdentityAtEveryOrientation() {
        for size in phones {
            for layout in OutputLayout.allCases {
                for frontFirst in [true, false] {
                    for swapped in [true, false] {
                        let screen = PreviewLayout(size: size, layout: layout, multi: true, frontFirst: frontFirst,
                                                   floating: true, swapped: swapped, topInset: 62)
                        let front: VideoSide = frontFirst ? .horizontal : .vertical
                        let small: VideoSide = screen.main == .horizontal ? .vertical : .horizontal
                        XCTAssertEqual(front == small, !swapped)
                        XCTAssertTrue(screen.primary.contains(screen.secondary))
                        let box = screen.rect(for: small)
                        XCTAssertEqual(box.width / box.height, layout[small] == .horizontal ? 16.0/9 : 9.0/16,
                                       accuracy: 0.00001)
                        if size.height > size.width { XCTAssertGreaterThanOrEqual(box.minY, 62 + 44) }
                    }
                }
            }
        }
    }

    func testSplitUsesBothHalvesWithoutOverlap() {
        for size in phones {
            let screen = PreviewLayout(size: size, layout: .vh, multi: true, frontFirst: false,
                                       floating: false, swapped: false, topInset: 0)
            XCTAssertFalse(screen.primary.intersects(screen.secondary))
            XCTAssertEqual(screen.primary.size, screen.secondary.size)
            XCTAssertEqual(screen.main, .horizontal)
            if size.height > size.width {
                XCTAssertEqual(screen.secondary.minY, screen.primary.maxY + 1)
            } else { XCTAssertEqual(screen.secondary.minX, screen.primary.maxX + 1) }
        }
    }

    func testSingleCameraOverlayIsActualSecondOutput() {
        for size in phones {
            let screen = PreviewLayout(size: size, layout: .hv, multi: false, frontFirst: false,
                                       floating: true, swapped: false, topInset: 0)
            XCTAssertEqual(screen.main, size.width > size.height ? .horizontal : .vertical)
            XCTAssertEqual(screen.secondary.midX, size.width / 2, accuracy: 0.00001)
            XCTAssertEqual(screen.secondary.midY, size.height / 2, accuracy: 0.00001)
            XCTAssertEqual(screen.secondary.width / screen.secondary.height,
                           screen.main == .horizontal ? 9.0 / 16 : 16.0 / 9, accuracy: 0.00001)
        }
    }

    func testFillUsesSameTransformForFocusAndDisplay() throws {
        for bounds in phones {
            for side in VideoSide.allCases {
                let pixels = side.size(for: .hd30)
                let image = CGSize(width: pixels.width, height: pixels.height)
                let rect = PreviewLayout.imageRect(image: image, in: bounds, fill: true)
                for pos in [CGPoint(x: 1, y: 1), CGPoint(x: bounds.width - 1, y: bounds.height - 1)] {
                    let p = try XCTUnwrap(PreviewLayout.normalizedUIKitPoint(pos, image: image, in: bounds, fill: true))
                    XCTAssertEqual(rect.minX + p.x * rect.width, pos.x, accuracy: 0.001)
                    XCTAssertEqual(rect.minY + p.y * rect.height, pos.y, accuracy: 0.001)
                }
                XCTAssertNil(PreviewLayout.normalizedUIKitPoint(CGPoint(x: -1, y: 0), image: image, in: bounds, fill: true))
            }
        }
        let wide = CGSize(width: 1920, height: 1080)
        XCTAssertNil(PreviewLayout.normalizedUIKitPoint(.zero, image: wide, in: phones[0]))
    }
}
