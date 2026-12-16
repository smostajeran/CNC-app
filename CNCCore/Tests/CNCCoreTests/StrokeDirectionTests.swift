import XCTest
@testable import CNCCore

final class StrokeDirectionTests: XCTestCase {
    private func job(_ strokes: [[(Double, Double)]]) -> PlotJob {
        var commands: [PlotCommand] = []
        for stroke in strokes {
            for (i, p) in stroke.enumerated() {
                let point = PlotPoint(x: p.0, y: p.1)
                commands.append(i == 0 ? .move(point) : .line(point))
            }
        }
        return PlotJob(commands: commands)
    }

    private func strokes(_ job: PlotJob) -> [[[Double]]] {
        PathOptimizer.extractDrawPaths(from: job).map { $0.points.map { [$0.x, $0.y] } }
    }

    private func inkLength(_ job: PlotJob) -> Double {
        PathOptimizer.extractDrawPaths(from: job).map(\.lengthMm).reduce(0, +)
    }

    /// Millimetres drawn against the pull, counting only segments that are not sideways.
    private func pushedMm(_ job: PlotJob, pull: PullDirection) -> Double {
        var total = 0.0
        for path in PathOptimizer.extractDrawPaths(from: job) {
            for (a, b) in zip(path.points, path.points.dropFirst()) {
                let dx = b.x - a.x, dy = b.y - a.y
                let length = hypot(dx, dy)
                guard length > 0 else { continue }
                let along = dx * pull.dx + dy * pull.dy
                if along / length < -0.2 { total += -along }
            }
        }
        return total
    }

    private func circle(radius: Double = 10, steps: Int = 48) -> [(Double, Double)] {
        (0...steps).map { i in
            let t = Double(i) / Double(steps) * 2 * .pi
            return (20 + radius * cos(t), 20 + radius * sin(t))
        }
    }

    // MARK: Any

    func testAnyLeavesTheJobExactlyAsItWas() {
        let original = job([[(10, 0), (0, 0)], [(0, 5), (10, 5), (0, 9)]])
        XCTAssertEqual(StrokeDirector.direct(original, mode: .any, pull: .right), original)
    }

    // MARK: Consistent

    func testConsistentTurnsRoundAStrokeDrawnAgainstThePull() {
        let directed = StrokeDirector.direct(job([[(10, 0), (0, 0)]]), mode: .consistent, pull: .right)
        XCTAssertEqual(strokes(directed), [[[0, 0], [10, 0]]])
    }

    func testConsistentKeepsAStrokeAlreadyDrawnWithThePull() {
        let original = job([[(0, 0), (10, 0)]])
        XCTAssertEqual(StrokeDirector.direct(original, mode: .consistent, pull: .right), original)
    }

    func testConsistentLeavesASidewaysStrokeAlone() {
        let original = job([[(5, 10), (5, 0)]])
        XCTAssertEqual(StrokeDirector.direct(original, mode: .consistent, pull: .right), original)
    }

    func testConsistentFollowsEachOfTheFourPullDirections() {
        let diagonal = job([[(0, 0), (10, 10)]])
        let expected: [(PullDirection, [[Double]])] = [
            (.right, [[0, 0], [10, 10]]),
            (.up, [[0, 0], [10, 10]]),
            (.left, [[10, 10], [0, 0]]),
            (.down, [[10, 10], [0, 0]]),
        ]
        for (pull, want) in expected {
            XCTAssertEqual(strokes(StrokeDirector.direct(diagonal, mode: .consistent, pull: pull)), [want], "\(pull)")
        }
    }

    func testConsistentNeverSplitsAStroke() {
        // Out to the right and most of the way back: still one stroke, started from its left end.
        let original = job([[(0, 0), (10, 0), (10, 4), (3, 4)]])
        let directed = StrokeDirector.direct(original, mode: .consistent, pull: .right)
        XCTAssertEqual(strokes(directed), strokes(original))
        let backwards = job([[(3, 4), (10, 4), (10, 0), (0, 0)]])
        XCTAssertEqual(
            strokes(StrokeDirector.direct(backwards, mode: .consistent, pull: .right)),
            [[[0, 0], [10, 0], [10, 4], [3, 4]]]
        )
    }

    func testConsistentKeepsAClosedShapeAsDrawn() {
        let square = job([[(0, 0), (10, 0), (10, 10), (0, 10), (0, 0)]])
        XCTAssertEqual(StrokeDirector.direct(square, mode: .consistent, pull: .left), square)
    }

    // MARK: Pull only

    func testPullOnlySplitsAStrokeWhereItTurnsBack() {
        let original = job([[(0, 0), (10, 0), (10, 5), (0, 5)]])
        let directed = StrokeDirector.direct(original, mode: .pullOnly, pull: .right)
        XCTAssertEqual(strokes(directed), [
            [[0, 0], [10, 0], [10, 5]],
            [[0, 5], [10, 5]],
        ])
    }

    func testPullOnlyDrawsACircleAsTwoPulledArcsWhicheverWayThePenLeans() {
        let original = job([circle()])
        for pull in PullDirection.allCases {
            let directed = StrokeDirector.direct(original, mode: .pullOnly, pull: pull)
            XCTAssertEqual(strokes(directed).count, 2, "\(pull)")
            XCTAssertEqual(pushedMm(directed, pull: pull), 0, accuracy: 0.001, "\(pull)")
            XCTAssertEqual(inkLength(directed), inkLength(original), accuracy: 0.001, "\(pull)")
        }
    }

    func testPullOnlyLeavesNoInkOut() {
        let zigzag = job([[(0, 0), (8, 3), (1, 6), (9, 9), (2, 12)]])
        let directed = StrokeDirector.direct(zigzag, mode: .pullOnly, pull: .right)
        XCTAssertEqual(strokes(directed).count, 4)
        XCTAssertEqual(inkLength(directed), inkLength(zigzag), accuracy: 0.001)
        XCTAssertEqual(pushedMm(directed, pull: .right), 0, accuracy: 0.001)
    }

    func testPullOnlyDoesNotSplitOverASmallWobble() {
        // A line to the right that steps back 0.3 mm on the way.
        let wobbly = job([[(0, 0), (5, 0), (4.7, 0.2), (10, 0)]])
        XCTAssertEqual(strokes(StrokeDirector.direct(wobbly, mode: .pullOnly, pull: .right)).count, 1)
        // A hand-drawn vertical line that wanders left and right as it goes.
        let wandering = job([[(5, 0), (5.3, 2), (4.9, 4), (5.4, 6), (5, 8)]])
        XCTAssertEqual(StrokeDirector.direct(wandering, mode: .pullOnly, pull: .right), wandering)
    }

    func testPullOnlyTurnsRoundAStrokeThatOnlyPushes() {
        let directed = StrokeDirector.direct(job([[(10, 2), (6, 1), (0, 0)]]), mode: .pullOnly, pull: .right)
        XCTAssertEqual(strokes(directed), [[[0, 0], [6, 1], [10, 2]]])
    }

    // MARK: What must survive

    func testPenChangesStayWhereTheyWere() {
        let original = PlotJob(commands: [
            .move(PlotPoint(x: 10, y: 0)), .line(PlotPoint(x: 0, y: 0)),
            .penChange("Load red"),
            .move(PlotPoint(x: 10, y: 5)), .line(PlotPoint(x: 0, y: 5)),
        ])
        let directed = StrokeDirector.direct(original, mode: .consistent, pull: .right)
        XCTAssertEqual(directed.commands, [
            .move(PlotPoint(x: 0, y: 0)), .line(PlotPoint(x: 10, y: 0)),
            .penChange("Load red"),
            .move(PlotPoint(x: 0, y: 5)), .line(PlotPoint(x: 10, y: 5)),
        ])
    }

    func testPressureStaysWithItsPoint() {
        let original = PlotJob(commands: [
            .move(PlotPoint(x: 10, y: 0, pressure: 0.9)),
            .line(PlotPoint(x: 0, y: 0, pressure: 0.1)),
        ])
        let directed = StrokeDirector.direct(original, mode: .consistent, pull: .right)
        XCTAssertEqual(directed.commands, [
            .move(PlotPoint(x: 0, y: 0, pressure: 0.1)),
            .line(PlotPoint(x: 10, y: 0, pressure: 0.9)),
        ])
    }

    // MARK: The pen's setting

    func testNewPenDrawsInAnyDirection() {
        let pen = PenPreset(name: "Pen")
        XCTAssertEqual(pen.strokeDirection, .any)
        XCTAssertEqual(pen.pullDirection, .right)
    }

    func testProjectSavedBeforeStrokeDirectionOpensAsAny() throws {
        let old = ##"{"name":"Old pen","colorHex":"#111111"}"##
        let pen = try JSONDecoder().decode(PenPreset.self, from: Data(old.utf8))
        XCTAssertEqual(pen.strokeDirection, .any)
        XCTAssertEqual(pen.pullDirection, .right)
    }

    func testStrokeDirectionSurvivesSaveAndOpen() throws {
        var pen = PenPreset.fountain
        pen.strokeDirection = .pullOnly
        pen.pullDirection = .down
        let opened = try JSONDecoder().decode(PenPreset.self, from: JSONEncoder().encode(pen))
        XCTAssertEqual(opened.strokeDirection, .pullOnly)
        XCTAssertEqual(opened.pullDirection, .down)
    }

    func testAnUnknownSavedDirectionOpensAsAny() throws {
        let saved = #"{"name":"Odd","strokeDirection":"spiral","pullDirection":"sideways"}"#
        let pen = try JSONDecoder().decode(PenPreset.self, from: Data(saved.utf8))
        XCTAssertEqual(pen.strokeDirection, .any)
        XCTAssertEqual(pen.pullDirection, .right)
    }

    // MARK: On the page

    private func pageWithLine(rotated degrees: Double = 0) -> PageDocument {
        var page = PageDocument(format: .a5Landscape, bedOriginX: 30, bedOriginY: 20)
        page.elements = [
            PageElement(
                name: "Line", kind: .shape(.line), xMm: 80, yMm: 60, widthMm: 60, heightMm: 10,
                rotationDegrees: degrees, anchor: .center, layerID: page.defaultLayerID
            ),
        ]
        return page
    }

    private func firstStroke(_ page: PageDocument, optimize: Bool) throws -> (start: PlotPoint, end: PlotPoint) {
        let composed = try PageComposer.compose(page, profile: .ta4, optimize: optimize)
        let path = try XCTUnwrap(PathOptimizer.extractDrawPaths(from: composed.job).first)
        return (try XCTUnwrap(path.start), try XCTUnwrap(path.end))
    }

    func testAPageLineIsDrawnTheWayItsPenIsPulled() throws {
        for optimize in [false, true] {
            var page = pageWithLine()
            let asDrawn = try firstStroke(page, optimize: optimize)
            XCTAssertLessThan(asDrawn.start.x, asDrawn.end.x)

            page.layers[0].pen.strokeDirection = .consistent
            page.layers[0].pen.pullDirection = .left
            let pulled = try firstStroke(page, optimize: optimize)
            XCTAssertGreaterThan(pulled.start.x, pulled.end.x, "optimize \(optimize)")
            XCTAssertEqual(pulled.start.x, asDrawn.end.x, accuracy: 0.001)
        }
    }

    func testThePullStaysFixedToTheBedWhenArtworkIsTurned() throws {
        var page = pageWithLine(rotated: 180)
        page.layers[0].pen.strokeDirection = .consistent
        page.layers[0].pen.pullDirection = .right
        let pulled = try firstStroke(page, optimize: true)
        XCTAssertLessThan(pulled.start.x, pulled.end.x)
    }

    func testPullOnlyAddsItsExtraStrokesToTheJobCount() throws {
        var page = PageDocument(format: .a5Landscape, bedOriginX: 30, bedOriginY: 20)
        page.elements = [
            PageElement(
                name: "Box", kind: .shape(.rect), xMm: 20, yMm: 40, widthMm: 60, heightMm: 30,
                layerID: page.defaultLayerID
            ),
        ]
        let before = try PageComposer.compose(page, profile: .ta4)
        page.layers[0].pen.strokeDirection = .pullOnly
        let after = try PageComposer.compose(page, profile: .ta4)
        XCTAssertEqual(before.optimizedMetrics.pathCount, 1)
        XCTAssertEqual(after.optimizedMetrics.pathCount, 2)
        XCTAssertGreaterThan(after.optimizedMetrics.travelDistanceMm, before.optimizedMetrics.travelDistanceMm)
    }
}
