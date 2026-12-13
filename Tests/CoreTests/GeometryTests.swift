// HorizonCamera · Eabusham2 · MIT · ce39bdee44. Selected geometry tests.
import XCTest
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

final class GeometryTests: XCTestCase {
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
