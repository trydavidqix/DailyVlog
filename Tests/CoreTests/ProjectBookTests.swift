import XCTest
#if SWIFT_PACKAGE
@testable import AppCamCore
#else
@testable import AppCam
#endif

final class ProjectBookTests: XCTestCase {
    func testTakesAreNumberedPerSceneAndNeverReused() {
        var book = ProjectBook()
        let first = UUID(), second = UUID(), third = UUID()
        XCTAssertEqual(book.begin(take: first).number, 1)
        XCTAssertEqual(book.begin(take: second).number, 2)
        // A second part of the same take keeps its number.
        XCTAssertEqual(book.begin(take: first).number, 1)
        book.remove(take: second)
        XCTAssertEqual(book.begin(take: third).number, 3)
        XCTAssertEqual(book.takes(in: book.activeScene).map(\.entry.number), [1, 3])
        XCTAssertEqual(ProjectBook.takeLabel(4), "Take 004")
    }

    func testNewProjectAndSceneBecomeActiveAndRestartNumbering() throws {
        var book = ProjectBook()
        book.begin(take: UUID())
        let scene = book.addProject(named: "  Viagem  ")
        XCTAssertEqual(book.activeScene, scene)
        XCTAssertEqual(book.activeProject?.name, "Viagem")
        let take = UUID()
        XCTAssertEqual(book.begin(take: take).number, 1)
        XCTAssertEqual(book.title(of: take), "Viagem / Sem título / Take 001")
        let project = try XCTUnwrap(book.activeProject?.id)
        let other = try XCTUnwrap(book.addScene(named: "", to: project))
        XCTAssertEqual(book.scene(other)?.name, ProjectBook.defaultScene)
        XCTAssertEqual(book.activeScene, other)
        XCTAssertNil(book.addScene(named: "x", to: UUID()))
    }

    func testOnlyEmptyScenesCanBeRemovedAndTheBookNeverEmpties() throws {
        var book = ProjectBook()
        let only = book.activeScene
        XCTAssertFalse(book.removeScene(only))
        let project = try XCTUnwrap(book.activeProject?.id)
        let second = try XCTUnwrap(book.addScene(named: "B", to: project))
        book.begin(take: UUID())
        XCTAssertFalse(book.removeScene(second), "A scene with takes must stay")
        XCTAssertTrue(book.removeScene(only))
        XCTAssertEqual(book.activeScene, second)
    }

    func testFavoritesTrimsAndRoundTrip() throws {
        // Whole seconds: ISO 8601 storage drops fractional seconds.
        var book = ProjectBook(now: Date(timeIntervalSince1970: 1_800_000_000))
        let take = UUID()
        book.begin(take: take)
        book.setFavorite(take, true)
        book.setTrim(take, part: 1, ProjectBook.Trim(start: 1.5, end: 8))
        book.setFavorite(UUID(), true) // Unknown takes are ignored.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let copy = try decoder.decode(ProjectBook.self, from: encoder.encode(book))
        XCTAssertEqual(copy, book)
        XCTAssertEqual(copy.entry(take)?.favorite, true)
        XCTAssertEqual(copy.entry(take)?.trims[1], ProjectBook.Trim(start: 1.5, end: 8))
        XCTAssertEqual(copy.takes.count, 1)
    }

    func testTrimClampsAndRejectsDegenerateRanges() {
        XCTAssertEqual(ProjectBook.Trim(start: -2, end: 50).clamped(to: 10), ProjectBook.Trim(start: 0, end: 10))
        XCTAssertNil(ProjectBook.Trim(start: 5, end: 5.05).clamped(to: 10))
        XCTAssertNil(ProjectBook.Trim(start: 8, end: 2).clamped(to: 10))
        XCTAssertNil(ProjectBook.Trim(start: .nan, end: 2).clamped(to: 10))
        XCTAssertNil(ProjectBook.Trim(start: 0, end: 2).clamped(to: 0))
        XCTAssertTrue(ProjectBook.Trim(start: 0, end: 10).isFull(10))
        XCTAssertFalse(ProjectBook.Trim(start: 0.5, end: 10).isFull(10))
    }

    func testNormalizeRepairsCountersFromStoredTakes() throws {
        var book = ProjectBook()
        for _ in 0..<3 { book.begin(take: UUID()) }
        // Simulate a counter that lagged behind, as in a damaged file.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(book)) as? [String: Any])
        var projects = try XCTUnwrap(json["projects"] as? [[String: Any]])
        var scenes = try XCTUnwrap(projects[0]["scenes"] as? [[String: Any]])
        scenes[0]["nextTake"] = 1
        projects[0]["scenes"] = scenes
        json["projects"] = projects
        var damaged = try JSONDecoder().decode(ProjectBook.self, from: JSONSerialization.data(withJSONObject: json))
        damaged.normalize()
        XCTAssertEqual(damaged.begin(take: UUID()).number, 4)
    }

    func testMirroredPlanFlipsOutputAndStaysInvertible() throws {
        let source = Size2(1080, 1920)
        let output = Size2(1080, 1920)
        var view = ViewCrop(zoom: 1.5, center: Point2(0.4, 0.6), roll: 0.05)
        let plain = try view.plan(source: source, output: output)
        view.mirror = true
        let mirrored = try view.plan(source: source, output: output)
        XCTAssertTrue(mirrored.mirrored)
        XCTAssertFalse(mirrored.isIdentity)
        let point = Point2(300, 700)
        let a = plain.sourceToOutput(point), b = mirrored.sourceToOutput(point)
        XCTAssertEqual(b.x, output.width - a.x, accuracy: 1e-9)
        XCTAssertEqual(b.y, a.y, accuracy: 1e-9)
        let back = mirrored.outputToSource(b)
        XCTAssertEqual(back.x, point.x, accuracy: 1e-6)
        XCTAssertEqual(back.y, point.y, accuracy: 1e-6)
    }

    func testMirroredTextureRowsMatchTheGeometricMirror() throws {
        let source = Size2(1920, 1080)
        let output = Size2(1080, 1920)
        var view = ViewCrop(zoom: 1.2, center: Point2(0.5, 0.5), roll: 0.1)
        let plain = try view.plan(source: source, output: output)
        view.mirror = true
        let mirrored = try view.plan(source: source, output: output)
        let (px, py) = plain.textureRows
        let (mx, my) = mirrored.textureRows
        // Negated x coefficients sample the plain uv at -d.x.
        XCTAssertEqual(mx.x, -px.x, accuracy: 1e-6)
        XCTAssertEqual(my.x, -py.x, accuracy: 1e-6)
        XCTAssertEqual(mx.y, px.y, accuracy: 1e-6)
        XCTAssertEqual(my.y, py.y, accuracy: 1e-6)
        XCTAssertEqual(mx.z, px.z, accuracy: 1e-6)
        XCTAssertEqual(my.z, py.z, accuracy: 1e-6)
    }
}
