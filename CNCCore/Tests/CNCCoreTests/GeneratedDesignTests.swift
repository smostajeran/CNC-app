import XCTest
@testable import CNCCore

final class GeneratedDesignTests: XCTestCase {
    private func request(width: Double = 200, height: Double = 100, pens: Int = 2) -> GenerateRequest {
        GenerateRequest(
            idea: "test",
            style: .blueprint,
            widthMm: width,
            heightMm: height,
            pens: (1...pens).map { GeneratePen(number: $0, name: "Pen \($0)", tipWidthMm: 0.3, colorName: "black") }
        )
    }

    private func parse(_ body: String, viewBox: String? = "0 0 200 100", request: GenerateRequest? = nil) throws -> GeneratedDesign {
        let box = viewBox.map { #" viewBox="\#($0)""# } ?? ""
        return try GeneratedDesign.parse(
            reply: #"<svg xmlns="http://www.w3.org/2000/svg"\#(box)>\#(body)</svg>"#,
            request: request ?? self.request()
        )
    }

    private func bounds(_ strokes: [[PlotPoint]]) -> (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let points = strokes.flatMap { $0 }
        return (
            points.map(\.x).min() ?? .nan, points.map(\.y).min() ?? .nan,
            points.map(\.x).max() ?? .nan, points.map(\.y).max() ?? .nan
        )
    }

    private func assertPoint(_ point: PlotPoint?, _ x: Double, _ y: Double, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(point?.x ?? .nan, x, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(point?.y ?? .nan, y, accuracy: 0.01, file: file, line: line)
    }

    // MARK: - Shapes

    func testALineBecomesMillimetresMeasuredUpFromTheBottom() throws {
        let design = try parse(#"<line x1="10" y1="10" x2="50" y2="10"/>"#)
        XCTAssertEqual(design.widthMm, 200)
        XCTAssertEqual(design.heightMm, 100)
        XCTAssertEqual(design.layers.count, 2)
        XCTAssertEqual(design.layers[0].count, 1)
        assertPoint(design.layers[0][0].first, 10, 90)
        assertPoint(design.layers[0][0].last, 50, 90)
    }

    func testARectIsAClosedOutline() throws {
        let design = try parse(#"<rect x="10" y="20" width="30" height="40"/>"#)
        let stroke = try XCTUnwrap(design.layers[0].first)
        XCTAssertEqual(stroke.count, 5)
        XCTAssertEqual(stroke.first, stroke.last)
        let box = bounds([stroke])
        XCTAssertEqual(box.minX, 10, accuracy: 0.01)
        XCTAssertEqual(box.maxX, 40, accuracy: 0.01)
        XCTAssertEqual(box.minY, 40, accuracy: 0.01)
        XCTAssertEqual(box.maxY, 80, accuracy: 0.01)
    }

    func testARectReadsItsOwnWidthNotItsCornerRadiusOrStrokeWidth() throws {
        let design = try parse(#"<rect stroke-width="0.5" rx="2" ry="3" x="10" y="20" width="30" height="40"/>"#)
        let box = bounds(design.layers[0])
        XCTAssertEqual(box.minX, 10, accuracy: 0.01)
        XCTAssertEqual(box.maxX, 40, accuracy: 0.01)
        XCTAssertEqual(box.minY, 40, accuracy: 0.01)
        XCTAssertEqual(box.maxY, 80, accuracy: 0.01)
    }

    func testCircleAndEllipseAreClosedCurves() throws {
        let design = try parse(#"<circle cx="100" cy="50" r="10"/><ellipse cx="50" cy="50" rx="20" ry="5"/>"#)
        XCTAssertEqual(design.layers[0].count, 2)
        let circle = bounds([design.layers[0][0]])
        XCTAssertEqual(circle.minX, 90, accuracy: 0.05)
        XCTAssertEqual(circle.maxX, 110, accuracy: 0.05)
        XCTAssertEqual(circle.minY, 40, accuracy: 0.05)
        XCTAssertEqual(circle.maxY, 60, accuracy: 0.05)
        let ellipse = bounds([design.layers[0][1]])
        XCTAssertEqual(ellipse.maxX - ellipse.minX, 40, accuracy: 0.05)
        XCTAssertEqual(ellipse.maxY - ellipse.minY, 10, accuracy: 0.05)
    }

    func testPolylineStaysOpenAndPolygonCloses() throws {
        let design = try parse(#"<polyline points="0,0 10,0 10,10"/><polygon points="20 0, 30 0, 30 10"/>"#)
        XCTAssertEqual(design.layers[0][0].count, 3)
        XCTAssertNotEqual(design.layers[0][0].first, design.layers[0][0].last)
        XCTAssertEqual(design.layers[0][1].count, 4)
        XCTAssertEqual(design.layers[0][1].first, design.layers[0][1].last)
    }

    func testAPathWithTwoSubpathsIsTwoStrokes() throws {
        let design = try parse(#"<path d="M 0 0 L 200 100 M 0 100 L 200 0"/>"#)
        XCTAssertEqual(design.layers[0].count, 2)
        assertPoint(design.layers[0][0].first, 0, 100)
        assertPoint(design.layers[0][0].last, 200, 0)
    }

    func testAShapeWrittenWithAClosingTagIsDrawnOnce() throws {
        let design = try parse(#"<path d="M 0 0 L 10 0"></path>"#)
        XCTAssertEqual(design.strokeCount, 1)
    }

    // MARK: - Pens

    func testEachPenGroupFillsItsOwnLayer() throws {
        let design = try parse(#"""
        <g id="pen-1"><line x1="0" y1="0" x2="10" y2="0"/></g>
        <g id="pen-2" fill="none"><line x1="0" y1="5" x2="10" y2="5"/><line x1="0" y1="9" x2="10" y2="9"/></g>
        """#)
        XCTAssertEqual(design.layers[0].count, 1)
        XCTAssertEqual(design.layers[1].count, 2)
        XCTAssertEqual(design.pensUsed, 2)
    }

    func testAPenCanBeNamedByClass() throws {
        let design = try parse(#"<g class="outline pen-2"><line x1="0" y1="0" x2="10" y2="0"/></g>"#)
        XCTAssertEqual(design.layers[0].count, 0)
        XCTAssertEqual(design.layers[1].count, 1)
    }

    func testAPenNumberBeyondThePensThereAreUsesTheLastPen() throws {
        let design = try parse(#"<g id="pen-7"><line x1="0" y1="0" x2="10" y2="0"/></g>"#)
        XCTAssertEqual(design.layers.count, 2)
        XCTAssertEqual(design.layers[1].count, 1)
    }

    func testPenZeroUsesTheFirstPen() throws {
        let design = try parse(#"<g id="pen-0"><line x1="0" y1="0" x2="10" y2="0"/></g>"#)
        XCTAssertEqual(design.layers[0].count, 1)
    }

    func testLinesOutsideAnyPenGroupGoToTheFirstPen() throws {
        let design = try parse(#"<line x1="0" y1="0" x2="10" y2="0"/><g><line x1="0" y1="5" x2="10" y2="5"/></g>"#)
        XCTAssertEqual(design.layers[0].count, 2)
        XCTAssertEqual(design.pensUsed, 1)
    }

    func testANestedGroupKeepsItsPenUntilItCloses() throws {
        let design = try parse(#"""
        <g id="pen-2"><g transform="translate(5 0)"><line x1="0" y1="0" x2="10" y2="0"/></g></g>
        <line x1="0" y1="5" x2="10" y2="5"/>
        """#)
        XCTAssertEqual(design.layers[1].count, 1)
        XCTAssertEqual(design.layers[0].count, 1)
    }

    // MARK: - Transforms

    func testGroupTranslateMovesItsShapes() throws {
        let design = try parse(#"<g transform="translate(20, 30)"><line x1="0" y1="0" x2="10" y2="0"/></g>"#)
        assertPoint(design.layers[0][0].first, 20, 70)
        assertPoint(design.layers[0][0].last, 30, 70)
    }

    func testNestedTransformsApplyInnermostFirst() throws {
        let design = try parse(#"<g transform="translate(100 50)"><g transform="scale(2)"><line x1="0" y1="0" x2="10" y2="5"/></g></g>"#)
        assertPoint(design.layers[0][0].first, 100, 50)
        assertPoint(design.layers[0][0].last, 120, 40)
    }

    func testRotateAboutAPointTurnsAShape() throws {
        let design = try parse(#"<line transform="rotate(90 50 50)" x1="50" y1="50" x2="60" y2="50"/>"#)
        assertPoint(design.layers[0][0].first, 50, 50)
        // 90° clockwise on screen: the end swings to below the pivot, which is lower on paper.
        assertPoint(design.layers[0][0].last, 50, 40)
    }

    // MARK: - Fitting

    func testALargerViewBoxIsScaledDownToTheDrawingArea() throws {
        let design = try parse(#"<line x1="0" y1="0" x2="400" y2="200"/>"#, viewBox: "0 0 400 200")
        assertPoint(design.layers[0][0].first, 0, 100)
        assertPoint(design.layers[0][0].last, 200, 0)
    }

    func testAViewBoxOfAnotherShapeIsCentredWithoutStretching() throws {
        let design = try parse(#"<line x1="0" y1="0" x2="100" y2="100"/>"#, viewBox: "0 0 100 100")
        assertPoint(design.layers[0][0].first, 50, 100)
        assertPoint(design.layers[0][0].last, 150, 0)
    }

    func testAViewBoxThatDoesNotStartAtZeroIsShifted() throws {
        let design = try parse(#"<line x1="-100" y1="-50" x2="100" y2="50"/>"#, viewBox: "-100 -50 200 100")
        assertPoint(design.layers[0][0].first, 0, 100)
        assertPoint(design.layers[0][0].last, 200, 0)
    }

    func testWithoutAViewBoxOneUnitIsOneMillimetre() throws {
        let design = try parse(#"<line x1="10" y1="10" x2="50" y2="10"/>"#, viewBox: nil)
        assertPoint(design.layers[0][0].first, 10, 90)
    }

    func testAnEmptyViewBoxIsIgnored() throws {
        let design = try parse(#"<line x1="10" y1="10" x2="50" y2="10"/>"#, viewBox: "0 0 0 0")
        assertPoint(design.layers[0][0].first, 10, 90)
    }

    func testLinesDrawnPastTheEdgeAreBroughtInsideWithoutStretching() throws {
        let design = try parse(#"<line x1="-50" y1="50" x2="250" y2="50"/><line x1="100" y1="0" x2="100" y2="100"/>"#)
        let box = bounds(design.layers[0])
        XCTAssertGreaterThanOrEqual(box.minX, -0.001)
        XCTAssertLessThanOrEqual(box.maxX, 200.001)
        XCTAssertGreaterThanOrEqual(box.minY, -0.001)
        XCTAssertLessThanOrEqual(box.maxY, 100.001)
        // 300 wide squeezed into 200: both lines shrink by the same two thirds.
        XCTAssertEqual(box.maxX - box.minX, 200, accuracy: 0.01)
        XCTAssertEqual(box.maxY - box.minY, 100 * 2 / 3, accuracy: 0.01)
    }

    // MARK: - Replies that are not a clean SVG

    func testAReplyWrappedInProseAndACodeFenceStillParses() throws {
        let reply = "Here is your blueprint:\n\n```svg\n<svg viewBox=\"0 0 200 100\"><line x1=\"0\" y1=\"0\" x2=\"10\" y2=\"0\"/></svg>\n```\n\nEnjoy!"
        let design = try GeneratedDesign.parse(reply: reply, request: request())
        XCTAssertEqual(design.strokeCount, 1)
        XCTAssertTrue(design.isComplete)
    }

    func testAReplyWithNoSVGIsReportedAsNoDrawing() {
        XCTAssertThrowsError(try GeneratedDesign.parse(reply: "I can't draw that.", request: request())) {
            XCTAssertEqual($0 as? GenerateError, .noDrawing)
        }
    }

    func testAnSVGWithNothingThePenCanDrawIsReportedAsEmpty() {
        XCTAssertThrowsError(try parse(#"<rect width="100%" height="100%" fill="navy"/><image href="x.png"/>"#)) {
            XCTAssertEqual($0 as? GenerateError, .emptyDrawing)
        }
    }

    func testAReplyCutOffMidElementKeepsWhatWasFinished() throws {
        let reply = #"<svg viewBox="0 0 200 100"><g id="pen-1"><line x1="0" y1="0" x2="10" y2="0"/><path d="M 0 0 L 10"#
        let design = try GeneratedDesign.parse(reply: reply, request: request(), complete: false)
        XCTAssertEqual(design.strokeCount, 1)
        XCTAssertFalse(design.isComplete)
    }

    func testAReplyWithoutItsClosingTagIsNotComplete() throws {
        let reply = #"<svg viewBox="0 0 200 100"><line x1="0" y1="0" x2="10" y2="0"/>"#
        XCTAssertFalse(try GeneratedDesign.parse(reply: reply, request: request(), complete: true).isComplete)
    }

    func testAReplyCutOffInsideTextKeepsTheShapesBeforeIt() throws {
        let reply = #"<svg viewBox="0 0 200 100"><line x1="0" y1="0" x2="10" y2="0"/><text x="5" y="5">SCA"#
        XCTAssertEqual(try GeneratedDesign.parse(reply: reply, request: request(), complete: false).strokeCount, 1)
    }

    func testDefinitionsStylesAndCommentsAreNotDrawn() throws {
        let design = try parse(#"""
        <!-- <line x1="0" y1="0" x2="99" y2="0"/> -->
        <defs><marker id="a"><path d="M0 0 L5 5"/></marker></defs>
        <style>line { stroke: black }</style>
        <line x1="0" y1="0" x2="10" y2="0"/>
        """#)
        XCTAssertEqual(design.strokeCount, 1)
    }

    func testAFilledBackgroundRectIsNotDrawnAsAFrame() throws {
        let design = try parse(##"<rect x="0" y="0" width="200" height="100" fill="#0b3c8c"/><rect x="5" y="5" width="190" height="90" fill="none"/>"##)
        XCTAssertEqual(design.strokeCount, 1)
        XCTAssertEqual(bounds(design.layers[0]).minX, 5, accuracy: 0.01)
    }

    func testHiddenElementsAreNotDrawn() throws {
        let design = try parse(#"<line display="none" x1="0" y1="0" x2="10" y2="0"/><line x1="0" y1="5" x2="10" y2="5"/>"#)
        XCTAssertEqual(design.strokeCount, 1)
    }

    func testNumbersWithUnitsExponentsAndNoLeadingZeroAreRead() throws {
        let design = try parse(#"<line x1=".5" y1="1e1" x2="50px" y2="10mm"/>"#)
        assertPoint(design.layers[0][0].first, 0.5, 90)
        assertPoint(design.layers[0][0].last, 50, 90)
    }

    func testPointsThatAreNotNumbersAreDropped() throws {
        let design = try parse(#"<line x1="NaN" y1="0" x2="10" y2="0"/><line x1="0" y1="5" x2="10" y2="5"/>"#)
        XCTAssertEqual(design.strokeCount, 1)
    }

    // MARK: - Dashes

    func testADashedLineIsDrawnAsSeparateDashes() throws {
        let design = try parse(#"<line x1="0" y1="50" x2="100" y2="50" stroke-dasharray="10 5"/>"#)
        XCTAssertEqual(design.layers[0].count, 7)
        assertPoint(design.layers[0][1].first, 15, 50)
        assertPoint(design.layers[0][1].last, 25, 50)
        XCTAssertEqual(design.drawnLengthMm, 70, accuracy: 0.01)
    }

    func testDashesFollowCornersAndCanComeFromStyleOrTheGroup() throws {
        let design = try parse(#"""
        <polyline points="0,0 10,0 10,10" style="stroke-dasharray: 8, 4; stroke: black"/>
        <g stroke-dasharray="6"><line x1="0" y1="50" x2="18" y2="50"/></g>
        """#)
        // 20 long: dashes at 0–8 and, after the corner, 12–20.
        XCTAssertEqual(design.layers[0].prefix(2).map(\.count), [2, 2])
        assertPoint(design.layers[0][1].first, 10, 98)
        // A single number repeats as dash and gap: 0–6 and 12–18.
        XCTAssertEqual(design.layers[0].count, 4)
    }

    func testADashPatternTooFineForAPenIsDrawnSolid() throws {
        let design = try parse(#"<line x1="0" y1="50" x2="100" y2="50" stroke-dasharray="0.1 0.1"/>"#)
        XCTAssertEqual(design.layers[0].count, 1)
    }

    func testNoDashArrayNoneIsSolid() throws {
        let design = try parse(#"<g stroke-dasharray="4 2"><line x1="0" y1="50" x2="100" y2="50" stroke-dasharray="none"/></g>"#)
        XCTAssertEqual(design.layers[0].count, 1)
    }

    // MARK: - Text

    func testTextBecomesPenStrokesSittingOnItsBaseline() throws {
        let design = try parse(#"<text x="20" y="50" font-size="10">SCALE 1:2</text>"#)
        XCTAssertGreaterThan(design.strokeCount, 8)
        let box = bounds(design.layers[0])
        XCTAssertEqual(box.minX, 20, accuracy: 1.5)
        XCTAssertEqual(box.minY, 50, accuracy: 0.8)
        // Capitals stand about 0.7 of the font size.
        XCTAssertEqual(box.maxY, 57, accuracy: 0.8)
        XCTAssertLessThan(box.maxX, 110)
    }

    func testTextAnchorMiddleAndEndPlaceTheText() throws {
        let middle = bounds(try parse(#"<text x="100" y="50" font-size="6" text-anchor="middle">PLAN VIEW</text>"#).layers[0])
        XCTAssertEqual((middle.minX + middle.maxX) / 2, 100, accuracy: 1)
        let end = bounds(try parse(#"<g text-anchor="end" font-size="6"><text x="100" y="50">PLAN VIEW</text></g>"#).layers[0])
        XCTAssertEqual(end.maxX, 100, accuracy: 1)
    }

    func testTextWithoutAFontSizeIsThreeMillimetres() throws {
        let box = bounds(try parse(#"<text x="20" y="50">H</text>"#).layers[0])
        XCTAssertEqual(box.maxY - box.minY, 2.1, accuracy: 0.3)
    }

    func testRotatedTextRunsUpThePage() throws {
        let box = bounds(try parse(#"<text x="100" y="50" font-size="5" transform="rotate(-90 100 50)">HEIGHT 120</text>"#).layers[0])
        XCTAssertGreaterThan(box.maxY - box.minY, (box.maxX - box.minX) * 3)
        XCTAssertEqual(box.minY, 50, accuracy: 1)
    }

    func testTextEntitiesAndInnerSpansAreRead() throws {
        let plain = try parse(#"<text x="20" y="50" font-size="6">A &amp; B</text>"#)
        let spanned = try parse(#"<text x="20" y="50" font-size="6"><tspan>A &#38;</tspan> <tspan>B</tspan></text>"#)
        XCTAssertEqual(plain.strokeCount, spanned.strokeCount)
        XCTAssertGreaterThan(plain.strokeCount, 2)
    }

    func testSpansWithTheirOwnLinesAreStacked() throws {
        let design = try parse(#"<text x="20" y="40" font-size="6"><tspan x="20" dy="0">TOP</tspan><tspan x="20" dy="10">LOW</tspan></text>"#)
        let box = bounds(design.layers[0])
        // The second line sits 10 below the first: baselines at 60 and 50 on paper.
        XCTAssertEqual(box.minY, 50, accuracy: 0.8)
        XCTAssertEqual(box.maxY, 64.2, accuracy: 0.8)
    }

    func testEmptyTextDrawsNothing() {
        XCTAssertThrowsError(try parse(#"<text x="20" y="50">   </text>"#))
    }

    // MARK: - Numbers for the preview

    func testDrawnLengthAndStrokeCountAddUpAcrossPens() throws {
        let design = try parse(#"<g id="pen-1"><line x1="0" y1="0" x2="40" y2="0"/></g><g id="pen-2"><line x1="0" y1="0" x2="0" y2="30"/></g>"#)
        XCTAssertEqual(design.drawnLengthMm, 70, accuracy: 0.001)
        XCTAssertEqual(design.strokeCount, 2)
    }

    func testThePlotJobPausesBetweenPensAndNamesTheNextOne() throws {
        let design = try parse(#"<g id="pen-1"><line x1="0" y1="0" x2="40" y2="0"/></g><g id="pen-2"><line x1="0" y1="0" x2="0" y2="30"/></g>"#)
        let job = design.plotJob(penLabels: ["Fineliner 0.3 mm, black", "Marker 0.7 mm, blue"])
        let changes = job.commands.compactMap { command -> String? in
            if case .penChange(let label) = command { return label }
            return nil
        }
        XCTAssertEqual(changes, ["Marker 0.7 mm, blue"])
        XCTAssertEqual(job.partsByPen().count, 2)
    }

    func testAPlotJobForOnePenHasNoPause() throws {
        let design = try parse(#"<g id="pen-2"><line x1="0" y1="0" x2="0" y2="30"/></g>"#)
        XCTAssertFalse(design.plotJob(penLabels: ["A", "B"]).commands.contains {
            if case .penChange = $0 { return true }
            return false
        })
    }

    // MARK: - Placing

    func testArtworkForAPenIsItsStrokesMovedToTheirOwnCorner() throws {
        let design = try parse(#"<g id="pen-2"><line x1="10" y1="10" x2="50" y2="10"/><line x1="10" y1="10" x2="10" y2="30"/></g>"#)
        let placed = try XCTUnwrap(design.artwork(forPen: 1))
        XCTAssertEqual(placed.originMm.x, 10, accuracy: 0.01)
        XCTAssertEqual(placed.originMm.y, 70, accuracy: 0.01)
        XCTAssertEqual(placed.artwork.widthMm, 40, accuracy: 0.01)
        XCTAssertEqual(placed.artwork.heightMm, 20, accuracy: 0.01)
        XCTAssertEqual(placed.artwork.strokes.count, 2)
    }

    func testAPenWithNothingToDrawHasNoArtwork() throws {
        let design = try parse(#"<g id="pen-2"><line x1="10" y1="10" x2="50" y2="10"/></g>"#)
        XCTAssertNil(design.artwork(forPen: 0))
        XCTAssertNil(design.artwork(forPen: 5))
        XCTAssertNil(design.artwork(forPen: -1))
    }
}
