import XCTest
@testable import CNCCore

final class DragKnifeTests: XCTestCase {
    private func path(_ points: [(Double, Double)]) -> PathSegment {
        PathSegment(points: points.map { PlotPoint(x: $0.0, y: $0.1) }, isTravel: false)
    }

    private func square(_ x: Double, _ y: Double, _ side: Double) -> PathSegment {
        path([(x, y), (x + side, y), (x + side, y + side), (x, y + side), (x, y)])
    }

    /// Where a trailing blade's tip goes when the holder's centre follows `centres`.
    ///
    /// The tip is dragged: it stays `offset` behind the centre, on the line from where it
    /// was. Long moves are taken in small steps, as the drag is continuous.
    private func tipTrack(
        centres: [PlotPoint], offset: Double, tip start: (Double, Double)
    ) -> [(Double, Double)] {
        var tip = start
        var track = [tip]
        var last = centres[0]
        for centre in centres {
            let span = hypot(centre.x - last.x, centre.y - last.y)
            let steps = max(1, Int((span / 0.01).rounded(.up)))
            for step in 1...steps {
                let t = Double(step) / Double(steps)
                let cx = last.x + (centre.x - last.x) * t
                let cy = last.y + (centre.y - last.y) * t
                let dx = tip.0 - cx, dy = tip.1 - cy
                let length = hypot(dx, dy)
                if length > 1e-12 {
                    tip = (cx + dx / length * offset, cy + dy / length * offset)
                }
                track.append(tip)
            }
            last = centre
        }
        return track
    }

    /// The furthest any point of `track` lies from the polyline `wanted`.
    private func worstMiss(_ track: [(Double, Double)], from wanted: PathSegment) -> Double {
        func distance(_ p: (Double, Double), _ a: PlotPoint, _ b: PlotPoint) -> Double {
            let vx = b.x - a.x, vy = b.y - a.y
            let lengthSquared = vx * vx + vy * vy
            guard lengthSquared > 0 else { return hypot(p.0 - a.x, p.1 - a.y) }
            let t = min(max(((p.0 - a.x) * vx + (p.1 - a.y) * vy) / lengthSquared, 0), 1)
            return hypot(p.0 - (a.x + vx * t), p.1 - (a.y + vy * t))
        }
        var worst = 0.0
        for point in track {
            var nearest = Double.infinity
            for i in 1..<wanted.points.count {
                nearest = min(nearest, distance(point, wanted.points[i - 1], wanted.points[i]))
            }
            worst = max(worst, nearest)
        }
        return worst
    }

    // MARK: The holder's path

    func testOnAStraightCutTheHolderLeadsTheBladeByItsOffset() {
        var heading: DragKnife.Heading?
        let tool = DragKnife.toolPath(for: path([(0, 0), (10, 0)]), offsetMm: 0.25, heading: &heading)
        XCTAssertEqual(tool.points.first?.x ?? .nan, 0.25, accuracy: 1e-9)
        XCTAssertEqual(tool.points.last?.x ?? .nan, 10.25, accuracy: 1e-9)
        XCTAssertTrue(tool.points.allSatisfy { abs($0.y) < 1e-9 })
        XCTAssertEqual(heading?.x ?? .nan, 1, accuracy: 1e-9)
        XCTAssertEqual(heading?.y ?? .nan, 0, accuracy: 1e-9)
    }

    func testAtACornerTheHolderSwingsRoundThePoint() {
        var heading: DragKnife.Heading?
        let wanted = path([(0, 0), (10, 0), (10, 10)])
        let tool = DragKnife.toolPath(for: wanted, offsetMm: 0.25, heading: &heading)
        XCTAssertEqual(tool.points.last?.x ?? .nan, 10, accuracy: 1e-9)
        XCTAssertEqual(tool.points.last?.y ?? .nan, 10.25, accuracy: 1e-9)
        // Between the two edges every holder position is one offset from the corner.
        let swing = tool.points.filter { $0.x > 10 + 1e-9 && $0.y > 1e-9 }
        XCTAssertGreaterThanOrEqual(swing.count, 3, "a quarter turn is taken in steps")
        for point in swing {
            XCTAssertEqual(hypot(point.x - 10, point.y - 0), 0.25, accuracy: 1e-9)
        }
    }

    func testTheBladeTipStaysOnACorneredPath() {
        var heading: DragKnife.Heading?
        let wanted = path([(0, 0), (10, 0), (10, 10), (3, 14), (3, 2)])
        let tool = DragKnife.toolPath(for: wanted, offsetMm: 0.4, heading: &heading)
        let compensated = tipTrack(centres: tool.points, offset: 0.4, tip: (0, 0))
        XCTAssertLessThan(worstMiss(compensated, from: wanted), 0.01)
        XCTAssertEqual(compensated.last?.0 ?? .nan, 3, accuracy: 0.01)
        XCTAssertEqual(compensated.last?.1 ?? .nan, 2, accuracy: 0.01)

        // What the same blade does when the holder just follows the drawing.
        let naive = tipTrack(centres: wanted.points, offset: 0.4, tip: (-0.4, 0))
        XCTAssertGreaterThan(worstMiss(naive, from: wanted), 0.1, "uncompensated corners are cut short")
    }

    func testTheBladeTipStaysOnACurve() {
        var heading: DragKnife.Heading?
        let circle = PathSegment(points: (0...72).map { step in
            let angle = Double(step) / 72 * 2 * .pi
            return PlotPoint(x: 20 + 8 * cos(angle), y: 20 + 8 * sin(angle))
        }, isTravel: false)
        let tool = DragKnife.toolPath(for: circle, offsetMm: 0.5, heading: &heading)
        let tip = tipTrack(centres: tool.points, offset: 0.5, tip: (28, 20))
        XCTAssertLessThan(worstMiss(tip, from: circle), 0.01)
    }

    func testANewCutStartsWhereTheBladeWasLeftPointing() {
        // The last cut ended heading right; this one goes up from (0, 20).
        var heading: DragKnife.Heading? = DragKnife.Heading(x: 1, y: 0)
        let wanted = path([(0, 20), (0, 30)])
        let tool = DragKnife.toolPath(for: wanted, offsetMm: 0.25, heading: &heading)
        // Lowered with the tip on the start, then swung to face the cut.
        XCTAssertEqual(tool.points.first?.x ?? .nan, 0.25, accuracy: 1e-9)
        XCTAssertEqual(tool.points.first?.y ?? .nan, 20, accuracy: 1e-9)
        XCTAssertEqual(tool.points.last?.x ?? .nan, 0, accuracy: 1e-9)
        XCTAssertEqual(tool.points.last?.y ?? .nan, 30.25, accuracy: 1e-9)
        let tip = tipTrack(centres: tool.points, offset: 0.25, tip: (0, 20))
        XCTAssertLessThan(worstMiss(tip, from: wanted), 0.01)
        XCTAssertEqual(heading?.y ?? .nan, 1, accuracy: 1e-9)
    }

    func testADoublingBackCutTurnsTheBladeRightRound() {
        var heading: DragKnife.Heading?
        let tool = DragKnife.toolPath(for: path([(0, 0), (10, 0), (0, 0)]), offsetMm: 0.25, heading: &heading)
        XCTAssertTrue(tool.points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        XCTAssertEqual(tool.points.last?.x ?? .nan, -0.25, accuracy: 1e-9)
        XCTAssertEqual(tool.points.last?.y ?? .nan, 0, accuracy: 1e-9)
        let swing = tool.points.filter { abs(hypot($0.x - 10, $0.y) - 0.25) < 1e-9 }
        XCTAssertGreaterThanOrEqual(swing.count, 7, "half a turn is taken in steps")
    }

    func testWithNoOffsetThePathIsUntouched() {
        var heading: DragKnife.Heading?
        let wanted = path([(0, 0), (10, 0), (10, 10)])
        XCTAssertEqual(DragKnife.toolPath(for: wanted, offsetMm: 0, heading: &heading).points, wanted.points)
    }

    func testRepeatedPointsAndDotsAreSurvived() {
        var heading: DragKnife.Heading?
        let stuttered = path([(0, 0), (0, 0), (10, 0), (10, 0), (10, 10)])
        let tool = DragKnife.toolPath(for: stuttered, offsetMm: 0.25, heading: &heading)
        XCTAssertTrue(tool.points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        XCTAssertEqual(tool.points.last?.y ?? .nan, 10.25, accuracy: 1e-9)

        var none: DragKnife.Heading?
        XCTAssertTrue(DragKnife.toolPath(for: path([(4, 4), (4, 4)]), offsetMm: 0.25, heading: &none).points.isEmpty)
        XCTAssertNil(none, "a dot does not turn the blade")
    }

    // MARK: Overcut

    func testAClosedShapeIsCutPastItsStart() {
        let cut = DragKnife.withOvercut(square(0, 0, 10), overcutMm: 1)
        XCTAssertEqual(cut.points.count, 6)
        XCTAssertEqual(cut.points.last?.x ?? .nan, 1, accuracy: 1e-9)
        XCTAssertEqual(cut.points.last?.y ?? .nan, 0, accuracy: 1e-9)
        XCTAssertEqual(cut.lengthMm, 41, accuracy: 1e-9)
    }

    func testALongOvercutFollowsTheShapeRoundItsCorners() {
        let cut = DragKnife.withOvercut(square(0, 0, 2), overcutMm: 3)
        XCTAssertEqual(cut.lengthMm, 11, accuracy: 1e-9)
        XCTAssertEqual(cut.points.last?.x ?? .nan, 2, accuracy: 1e-9)
        XCTAssertEqual(cut.points.last?.y ?? .nan, 1, accuracy: 1e-9)
    }

    func testAnOpenCutIsNotExtended() {
        let line = path([(0, 0), (10, 0), (10, 10)])
        XCTAssertEqual(DragKnife.withOvercut(line, overcutMm: 1), line)
        XCTAssertEqual(DragKnife.withOvercut(square(0, 0, 10), overcutMm: 0), square(0, 0, 10))
    }

    // MARK: Order

    func testWhatIsInsideIsCutBeforeWhatHoldsIt() {
        let outer = square(0, 0, 40)
        let hole = square(10, 10, 20)
        let island = square(15, 15, 5)
        let apart = square(60, 0, 10)
        let slit = path([(62, 5), (68, 5)])
        let ordered = DragKnife.cutOrder([outer, apart, hole, island, slit])
        func index(_ wanted: PathSegment) -> Int { ordered.firstIndex(of: wanted) ?? -1 }
        XCTAssertEqual(ordered.count, 5)
        XCTAssertLessThan(index(island), index(hole))
        XCTAssertLessThan(index(hole), index(outer))
        XCTAssertLessThan(index(slit), index(apart))
    }

    func testShapesThatHoldNothingKeepTheirOrder() {
        let shapes = [square(0, 0, 5), square(10, 0, 5), square(20, 0, 5)]
        XCTAssertEqual(DragKnife.cutOrder(shapes), shapes)
    }

    // MARK: A whole job

    private func job(_ paths: [PathSegment]) -> PlotJob {
        PlotJob(commands: paths.flatMap { path in
            [PlotCommand.move(path.points[0])] + path.points.dropFirst().map(PlotCommand.line)
        })
    }

    func testAJobIsOrderedExtendedAndCompensated() {
        let outer = square(0, 0, 40)
        let hole = square(10, 10, 20)
        let settings = KnifeSettings(bladeOffsetMm: 0.25, overcutMm: 1)
        let planned = DragKnife.plan(job([outer, hole]), settings: settings, passes: 1)
        let cuts = PathOptimizer.extractDrawPaths(from: planned)
        XCTAssertEqual(cuts.count, 2)
        // The hole first: its holder path starts one offset ahead of (10, 10).
        XCTAssertEqual(cuts[0].points.first?.x ?? .nan, 10.25, accuracy: 1e-9)
        XCTAssertEqual(cuts[0].points.first?.y ?? .nan, 10, accuracy: 1e-9)
        // Past its start by the overcut, with the holder one offset ahead again.
        XCTAssertEqual(cuts[0].points.last?.x ?? .nan, 11.25, accuracy: 1e-9)
        XCTAssertEqual(cuts[0].points.last?.y ?? .nan, 10, accuracy: 1e-9)
        // The blade was left heading right, as the outer cut starts: lowered one offset ahead.
        XCTAssertEqual(cuts[1].points.first?.x ?? .nan, 0.25, accuracy: 1e-9)
        XCTAssertEqual(cuts[1].points.first?.y ?? .nan, 0, accuracy: 1e-9)
    }

    func testEachShapeGetsAllItsPassesBeforeTheNext() {
        let outer = square(0, 0, 40)
        let hole = square(10, 10, 20)
        let planned = DragKnife.plan(job([outer, hole]), settings: KnifeSettings(bladeOffsetMm: 0, overcutMm: 0), passes: 3)
        let cuts = PathOptimizer.extractDrawPaths(from: planned)
        XCTAssertEqual(cuts.map { $0.points.first?.x ?? .nan }, [10, 10, 10, 0, 0, 0])
    }

    func testAPauseStaysBetweenTheCutsItSeparated() {
        var commands = job([square(0, 0, 10)]).commands
        commands.append(.penChange("Pause before the rest"))
        commands.append(contentsOf: job([square(20, 0, 10)]).commands)
        let planned = DragKnife.plan(PlotJob(commands: commands), settings: KnifeSettings(), passes: 1)
        let pauses = planned.commands.enumerated().filter { if case .penChange = $0.element { return true } else { return false } }
        XCTAssertEqual(pauses.count, 1)
        let before = PlotJob(commands: Array(planned.commands[..<pauses[0].offset]))
        XCTAssertEqual(PathOptimizer.extractDrawPaths(from: before).count, 1)
    }

    // MARK: Settings

    func testSettingsStayWithinWhatABladeCanBe() {
        XCTAssertEqual(KnifeSettings(bladeOffsetMm: -1, overcutMm: -1), KnifeSettings(bladeOffsetMm: 0, overcutMm: 0))
        XCTAssertEqual(KnifeSettings(bladeOffsetMm: 9, overcutMm: 99).bladeOffsetMm, KnifeSettings.maxBladeOffsetMm)
        XCTAssertEqual(KnifeSettings(bladeOffsetMm: 9, overcutMm: 99).overcutMm, KnifeSettings.maxOvercutMm)
        var settings = KnifeSettings()
        settings.bladeOffsetMm = .nan
        XCTAssertEqual(settings.bladeOffsetMm, KnifeSettings.defaultBladeOffsetMm)
    }

    func testAPenSavedBeforeKnivesOpensAsAPen() throws {
        let saved = #"{"name":"Old pen","drawFeed":1200}"#
        let pen = try JSONDecoder().decode(PenPreset.self, from: Data(saved.utf8))
        XCTAssertEqual(pen.tool, .pen)
        XCTAssertEqual(pen.knife, KnifeSettings())
    }

    func testAKnifeIsSavedWithItsSettings() throws {
        var knife = PenPreset(name: "Knife")
        knife.tool = .knife
        knife.knife = KnifeSettings(bladeOffsetMm: 0.5, overcutMm: 2, material: .vinyl)
        let opened = try JSONDecoder().decode(PenPreset.self, from: JSONEncoder().encode(knife))
        XCTAssertEqual(opened.tool, .knife)
        XCTAssertEqual(opened.knife, knife.knife)
    }

    func testAToolFromANewerVersionOpensAsAPen() throws {
        let saved = #"{"name":"Odd","tool":"laser","knife":{"material":"granite"}}"#
        let pen = try JSONDecoder().decode(PenPreset.self, from: Data(saved.utf8))
        XCTAssertEqual(pen.tool, .pen)
        XCTAssertNil(pen.knife.material)
    }

    func testAMaterialSetsTheKnifeUpForIt() {
        var pen = PenPreset.fineliner
        pen.useKnife(for: .card)
        XCTAssertEqual(pen.tool, .knife)
        XCTAssertEqual(pen.knife.material, .card)
        XCTAssertEqual(pen.drawFeed, KnifeMaterial.card.cutFeed)
        XCTAssertEqual(pen.passes, KnifeMaterial.card.passes)
        XCTAssertEqual(pen.pressure, KnifeMaterial.card.pressure)
        XCTAssertFalse(pen.handwritingMotion)
        XCTAssertEqual(pen.strokeDirection, .any)
        // Thicker, tougher stock is cut slower and in more passes.
        XCTAssertLessThan(KnifeMaterial.leather.cutFeed, KnifeMaterial.paper.cutFeed)
        XCTAssertGreaterThan(KnifeMaterial.leather.passes, KnifeMaterial.paper.passes)
    }

    func testAKnifeIsNamedForThePauseThatAsksForIt() {
        var pen = PenPreset(name: "Knife")
        pen.useKnife(for: .card)
        XCTAssertEqual(pen.summary, "Knife for card")
        pen.knife.material = nil
        XCTAssertEqual(pen.summary, "Knife")
        XCTAssertEqual(PenChangeNote.instruction(for: "Knife for card"), "Load Knife for card, then Resume")
    }

    // MARK: The test cut

    func testTheTestCutIsASmallSquareWithATriangleInside() throws {
        let art = KnifeTestCut.artwork
        XCTAssertEqual(art.widthMm, KnifeTestCut.sideMm, accuracy: 1e-9)
        XCTAssertEqual(art.heightMm, KnifeTestCut.sideMm, accuracy: 1e-9)
        XCTAssertEqual(art.strokes.count, 2)
        let paths = art.strokes.map { flat in
            PathSegment(points: stride(from: 0, to: flat.count, by: 2).map { PlotPoint(x: flat[$0], y: flat[$0 + 1]) }, isTravel: false)
        }
        XCTAssertTrue(paths.allSatisfy(DragKnife.isClosed))
        let ordered = DragKnife.cutOrder(paths)
        XCTAssertEqual(ordered.first?.points.count, 4, "the triangle is cut before the square round it")
        XCTAssertEqual(ordered.last?.points.count, 5)
        // The triangle keeps clear of the square, so the two cuts do not run together.
        let triangle = try XCTUnwrap(ordered.first)
        XCTAssertTrue(triangle.points.allSatisfy {
            $0.x >= 2 && $0.x <= KnifeTestCut.sideMm - 2 && $0.y >= 2 && $0.y <= KnifeTestCut.sideMm - 2
        })
    }

    // MARK: On the page

    private func pageWithFrameAndWindow() -> PageDocument {
        var page = PageDocument(format: .a5Landscape, bedOriginX: 30, bedOriginY: 20)
        page.elements = [
            PageElement(
                name: "Frame", kind: .shape(.rect), xMm: 20, yMm: 20, widthMm: 80, heightMm: 60,
                anchor: .bottomLeft, layerID: page.defaultLayerID, zOrder: 0
            ),
            PageElement(
                name: "Window", kind: .shape(.rect), xMm: 40, yMm: 40, widthMm: 20, heightMm: 20,
                anchor: .bottomLeft, layerID: page.defaultLayerID, zOrder: 1
            ),
        ]
        return page
    }

    func testAKnifeLayerIsCutInsideFirstWithTheHolderOffset() throws {
        for optimize in [false, true] {
            var page = pageWithFrameAndWindow()
            page.layers[0].pen.useKnife(for: .card)
            page.layers[0].pen.passes = 1
            page.layers[0].pen.knife.bladeOffsetMm = 0.5
            let composed = try PageComposer.compose(page, profile: .ta4, optimize: optimize)
            let cuts = PathOptimizer.extractDrawPaths(from: composed.job)
            XCTAssertEqual(cuts.count, 2, "optimize \(optimize)")
            // The window (20 mm) before the frame (80 mm).
            XCTAssertLessThan(cuts[0].lengthMm, 100)
            XCTAssertGreaterThan(cuts[1].lengthMm, 270)
            // Longer than the drawn outline: the overcut and the corner swings.
            XCTAssertGreaterThan(cuts[0].lengthMm, 80 + page.layers[0].pen.knife.overcutMm)
            // One depth and one speed all the way: nothing of the handwriting planner.
            let points = cuts.flatMap(\.points)
            XCTAssertEqual(Set(points.map(\.pressure)).count, 1)
            XCTAssertTrue(points.allSatisfy { $0.feedMmMin == nil })
        }
    }

    func testAPenLayerIsLeftAsItWas() throws {
        let page = pageWithFrameAndWindow()
        let composed = try PageComposer.compose(page, profile: .ta4, optimize: false)
        let strokes = PathOptimizer.extractDrawPaths(from: composed.job)
        XCTAssertEqual(strokes.count, 2)
        XCTAssertEqual(strokes[0].lengthMm, 280, accuracy: 1e-6, "the frame is still drawn first, as placed")
    }

    func testKnifePassesRepeatEachShapeAndNotTheSheet() throws {
        var page = pageWithFrameAndWindow()
        page.layers[0].pen.useKnife(for: .card)
        page.layers[0].pen.passes = 2
        let composed = try PageComposer.compose(page, profile: .ta4, optimize: true)
        let lengths = PathOptimizer.extractDrawPaths(from: composed.job).map { $0.lengthMm > 150 }
        XCTAssertEqual(lengths, [false, false, true, true])
    }
}
