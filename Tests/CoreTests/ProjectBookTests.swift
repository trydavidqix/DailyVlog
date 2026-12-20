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

    func testHiddenTakesLeaveSelectionAndInvalidateDeletion() throws {
        var book = ProjectBook()
        let a = SegmentKey(), b = SegmentKey()
        let parts = [a, b, b.next].map { Segment(id: $0, created: Date(), profile: .hd30) }
        book.begin(take: a.take)
        book.begin(take: b.take)
        book.setFavorite(b.take, true)
        var selected = Set(book.visibleTakes(in: parts, favoritesOnly: false))
        let previous = try XCTUnwrap(TakeDeletion(takes: selected, segments: parts))
        let visible = book.visibleTakes(in: parts, favoritesOnly: true)
        XCTAssertEqual(visible, [b.take])
        selected.formIntersection(visible)
        let request = try XCTUnwrap(TakeDeletion(takes: selected, segments: parts))
        XCTAssertNotEqual(previous, request)
        XCTAssertEqual(request.parts, [b, b.next])
        book.setFavorite(b.take, false)
        selected.formIntersection(book.visibleTakes(in: parts, favoritesOnly: true))
        XCTAssertNil(TakeDeletion(takes: selected, segments: parts))
        selected.formIntersection(book.visibleTakes(in: parts, favoritesOnly: false))
        XCTAssertTrue(selected.isEmpty)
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

    func testResetTrimOnlyChangesTheSelectedPartAfterReopening() throws {
        var book = ProjectBook()
        let take = UUID()
        book.begin(take: take)
        let first = ProjectBook.Trim(start: 1.5, end: 8)
        book.setTrim(take, part: 1, first)
        book.setTrim(take, part: 2, ProjectBook.Trim(start: 2, end: 6))
        book.setTrim(take, part: 2, nil)
        let reopened = try JSONDecoder().decode(ProjectBook.self, from: JSONEncoder().encode(book))
        XCTAssertEqual(reopened.entry(take)?.trims, [1: first])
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

final class TimelapseAndCombineTests: XCTestCase {
    func testTimelapseKeepsOneFramePerSpeedOnAnExactOutputCadence() {
        var clock = TimelapseClock(speed: 30, fps: 30)
        var kept: [Int] = []
        // Ten real seconds at 30 FPS with a little capture jitter.
        for index in 0..<300 {
            let jitter = index % 3 == 0 ? 0.004 : -0.003
            if let output = clock.admit(real: 100 + Double(index) / 30 + jitter) { kept.append(output) }
        }
        XCTAssertEqual(kept, Array(0..<10), "One output frame per real second at 30x")
        XCTAssertEqual(clock.origin ?? 0, 100.004, accuracy: 1e-9)
        XCTAssertEqual(clock.outputEnd ?? 0, 100.004 + 10.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(clock.stallLimit, 5.5, accuracy: 1e-9)
        XCTAssertEqual(clock.startAllowance, 4, accuracy: 1e-9)
        XCTAssertEqual(TimelapseClock.label(30), "TL · 30x")
    }

    func testTimelapseDoesNotDriftOverAnHour() {
        var clock = TimelapseClock(speed: 60, fps: 30)
        var count = 0
        for index in 0..<(3600 * 30) where clock.admit(real: Double(index) / 30) != nil { count += 1 }
        XCTAssertEqual(count, 1800, "One hour at 60x gives one minute at 30 FPS")
    }

    func testTimelapseAudioStopsShortlyAfterTheLastFrame() {
        var clock = TimelapseClock(speed: 10, fps: 30)
        XCTAssertTrue(clock.acceptsAudio(at: 5), "Audio may open the file before the first frame")
        XCTAssertEqual(clock.admit(real: 5.01), 0)
        let end = 5.01 + 1.0 / 30
        XCTAssertTrue(clock.acceptsAudio(at: end + 0.09))
        XCTAssertFalse(clock.acceptsAudio(at: end + 0.1))
        XCTAssertFalse(clock.acceptsAudio(at: .nan))
        XCTAssertNil(clock.admit(real: .infinity))
        XCTAssertEqual(TimelapseClock(speed: 0, fps: 0).speed, 2)
    }

    func testCombineLayoutPlacesTheInsetInsideTheFrame() throws {
        let landscape = CombineLayout(main: Size2(1920, 1080), inset: Size2(1080, 1920))
        let a = try XCTUnwrap(landscape.window)
        XCTAssertEqual(landscape.render, Size2(1920, 1080))
        XCTAssertEqual(a.size.height, 1080 * 0.42, accuracy: 1e-9)
        XCTAssertEqual(a.origin.x + a.size.width, 1920 - 1080 * 0.03, accuracy: 1e-9)
        XCTAssertEqual(a.origin.y, 1080 * 0.03, accuracy: 1e-9)

        let portrait = CombineLayout(main: Size2(1081, 1921), inset: Size2(3840, 2160))
        let b = try XCTUnwrap(portrait.window)
        XCTAssertEqual(portrait.render, Size2(1080, 1920), "Render sizes are even")
        XCTAssertEqual(b.size.width, 1080 * 0.67, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(b.origin.x + b.size.width, 1080)
        XCTAssertGreaterThan(b.origin.x, 0)

        XCTAssertNil(CombineLayout(main: Size2(0, 0), inset: Size2(10, 10)).window)
    }
}
