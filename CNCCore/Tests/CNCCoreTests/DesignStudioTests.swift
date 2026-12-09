import XCTest
@testable import CNCCore

final class DesignStudioTests: XCTestCase {
    private func emptyPage(_ format: PageFormat = .a5Landscape) -> PageDocument {
        PageDocument(format: format, bedOriginX: 0, bedOriginY: 0)
    }

    private func drawnBounds(_ page: PageDocument) throws -> PlotBounds {
        try XCTUnwrap(ArtworkPlacement.placedJob(page: page, profile: .ta4)?.drawBounds)
    }

    func testPolylinesSplitAtPenLifts() {
        let job = PlotJob(commands: [
            .move(PlotPoint(x: 0, y: 0)), .line(PlotPoint(x: 5, y: 0)), .line(PlotPoint(x: 5, y: 5)),
            .move(PlotPoint(x: 9, y: 9)),
            .move(PlotPoint(x: 1, y: 1)), .line(PlotPoint(x: 2, y: 2)),
        ])
        XCTAssertEqual(job.polylines.map(\.count), [3, 2])
    }

    func testNewTextIsCentredFitsTheSheetAndComposes() throws {
        for format in [PageFormat.placeCard, .a5Landscape, .a4OnTA4Bed, .envelopeDL] {
            for preset in DesignStudio.TextPreset.allCases {
                var page = emptyPage(format)
                let element = DesignStudio.textElement(preset, on: page, layerID: page.defaultLayerID)
                page.elements = [element]
                page.applyTextBoxSizing()
                XCTAssertFalse(page.hasTextOverflow(), "\(format.id) \(preset)")
                let composed = try PageComposer.compose(page, profile: .ta4)
                XCTAssertTrue(composed.warnings.isEmpty, "\(format.id) \(preset): \(composed.warnings)")
                let bounds = try drawnBounds(page)
                XCTAssertEqual((bounds.minX + bounds.maxX) / 2, format.widthMm / 2, accuracy: 3, "\(format.id) \(preset)")
                XCTAssertGreaterThan(bounds.minY, 0)
                XCTAssertLessThan(bounds.maxY, format.heightMm)
            }
        }
    }

    func testLongNewTextIsMadeSmallerRatherThanOverflowing() throws {
        var page = emptyPage(.placeCard)
        let element = DesignStudio.textElement(
            .heading, text: "Congratulations on your graduation", on: page, layerID: page.defaultLayerID
        )
        page.elements = [element]
        page.applyTextBoxSizing()
        XCTAssertFalse(page.hasTextOverflow())
        XCTAssertLessThanOrEqual(element.widthMm, page.format.widthMm)
    }

    func testSecondElementDoesNotLandOnTheFirst() {
        var page = emptyPage()
        let first = DesignStudio.textElement(.line, on: page, layerID: page.defaultLayerID)
        page.elements = [first]
        let second = DesignStudio.textElement(.line, on: page, layerID: page.defaultLayerID)
        XCTAssertNotEqual(second.yMm, first.yMm)
        XCTAssertGreaterThan(second.zOrder, first.zOrder)
    }

    func testEveryGraphicLandsInsideEverySheet() throws {
        for format in [PageFormat.placeCard, .a5Landscape, .a4OnTA4Bed, .invitation] {
            for graphic in DesignGraphics.all {
                var page = emptyPage(format)
                page.elements = [DesignStudio.graphicElement(graphic, on: page, layerID: page.defaultLayerID)]
                XCTAssertNoThrow(try PageComposer.compose(page, profile: .ta4), "\(graphic.id) on \(format.id)")
                let bounds = try drawnBounds(page)
                XCTAssertGreaterThanOrEqual(bounds.minX, 0, "\(graphic.id) on \(format.id)")
                XCTAssertGreaterThanOrEqual(bounds.minY, 0, "\(graphic.id) on \(format.id)")
                XCTAssertLessThanOrEqual(bounds.maxX, format.widthMm, "\(graphic.id) on \(format.id)")
                XCTAssertLessThanOrEqual(bounds.maxY, format.heightMm, "\(graphic.id) on \(format.id)")
            }
        }
    }

    func testAFrameRunsRoundTheEdgeOfTheSheet() throws {
        var page = emptyPage(.a5Landscape)
        let frame = try XCTUnwrap(DesignGraphics.graphic(id: "frame.simple"))
        page.elements = [DesignStudio.graphicElement(frame, on: page, layerID: page.defaultLayerID)]
        let bounds = try drawnBounds(page)
        XCTAssertEqual(bounds.minX, 210 - bounds.maxX, accuracy: 0.05)
        XCTAssertLessThan(bounds.minX, 12)
        XCTAssertLessThan(bounds.minY, 12)
    }

    func testTracedArtworkIsShrunkToTheSheetButNeverEnlarged() throws {
        let page = emptyPage(.placeCard)
        let big = try XCTUnwrap(PathArtwork(fitting: [[PlotPoint(x: 0, y: 0), PlotPoint(x: 300, y: 100)]]))
        let fitted = DesignStudio.artworkElement(big, name: "Photo", on: page, layerID: page.defaultLayerID)
        XCTAssertLessThanOrEqual(fitted.widthMm, 100 - 2 * 5 + 0.001)
        XCTAssertEqual(fitted.widthMm / fitted.heightMm, 3, accuracy: 0.001)

        let small = try XCTUnwrap(PathArtwork(fitting: [[PlotPoint(x: 0, y: 0), PlotPoint(x: 20, y: 10)]]))
        let kept = DesignStudio.artworkElement(small, name: "Logo", on: page, layerID: page.defaultLayerID)
        XCTAssertEqual(kept.widthMm, 20, accuracy: 0.001)
    }

    func testDrawingKeepsStrokesWhereTheyWereDrawn() throws {
        var page = emptyPage()
        let first = [PlotPoint(x: 40, y: 30), PlotPoint(x: 80, y: 30), PlotPoint(x: 80, y: 60)]
        let drawing = try XCTUnwrap(DesignStudio.drawingElement(
            adding: [first], on: page, layerID: page.defaultLayerID, profile: .ta4
        ))
        page.elements = [drawing]
        var bounds = try drawnBounds(page)
        XCTAssertEqual(bounds.minX, 40, accuracy: 0.02)
        XCTAssertEqual(bounds.maxX, 80, accuracy: 0.02)
        XCTAssertEqual(bounds.minY, 30, accuracy: 0.02)
        XCTAssertEqual(bounds.maxY, 60, accuracy: 0.02)

        // A second stroke joins the same element without moving the first.
        let second = [PlotPoint(x: 10, y: 80), PlotPoint(x: 20, y: 90)]
        let extended = try XCTUnwrap(DesignStudio.drawingElement(
            adding: [second], to: drawing, on: page, layerID: page.defaultLayerID, profile: .ta4
        ))
        XCTAssertEqual(extended.id, drawing.id)
        page.elements = [extended]
        bounds = try drawnBounds(page)
        XCTAssertEqual(bounds.minX, 10, accuracy: 0.02)
        XCTAssertEqual(bounds.maxY, 90, accuracy: 0.02)
        let strokes = DesignStudio.placedPolylines(of: extended, profile: .ta4)
        XCTAssertEqual(strokes.count, 2)
        XCTAssertEqual(strokes[0][0].x, 40, accuracy: 0.02)
        XCTAssertEqual(strokes[0][0].y, 30, accuracy: 0.02)

        XCTAssertNil(DesignStudio.drawingElement(
            adding: [[PlotPoint(x: 1, y: 1)]], on: page, layerID: page.defaultLayerID, profile: .ta4
        ))
    }

    func testDrawingAddedToAMovedAndTurnedDrawingStaysPut() throws {
        var page = emptyPage()
        let drawing = try XCTUnwrap(DesignStudio.drawingElement(
            adding: [[PlotPoint(x: 40, y: 30), PlotPoint(x: 80, y: 30), PlotPoint(x: 80, y: 50)]],
            on: page, layerID: page.defaultLayerID, profile: .ta4
        ))
        let box = PlotBounds(minX: 0, minY: 0, maxX: drawing.widthMm, maxY: drawing.heightMm)
        let turned = ElementGeometry.rotated(ElementGeometry.moved(drawing, dx: 20, dy: 40), box: box, to: 90)
        let before = DesignStudio.placedPolylines(of: turned, profile: .ta4)
        let extended = try XCTUnwrap(DesignStudio.drawingElement(
            adding: [[PlotPoint(x: 5, y: 5), PlotPoint(x: 15, y: 5)]],
            to: turned, on: page, layerID: page.defaultLayerID, profile: .ta4
        ))
        page.elements = [extended]
        let after = DesignStudio.placedPolylines(of: extended, profile: .ta4)
        XCTAssertEqual(after.count, 2)
        for index in 0..<3 {
            XCTAssertEqual(after[0][index].x, before[0][index].x, accuracy: 0.02)
            XCTAssertEqual(after[0][index].y, before[0][index].y, accuracy: 0.02)
        }
    }

    func testCleanedStrokeHasFarFewerPointsAndKeepsItsEnds() {
        let raw = (0...400).map { PlotPoint(x: Double($0) * 0.1, y: sin(Double($0) * 0.05) * 5) }
        let cleaned = DesignStudio.cleanedStroke(raw)
        XCTAssertLessThan(cleaned.count, 120)
        XCTAssertGreaterThan(cleaned.count, 8)
        XCTAssertEqual(cleaned.first?.x ?? -1, 0, accuracy: 0.3)
        XCTAssertEqual(cleaned.last?.x ?? -1, 40, accuracy: 0.3)
    }

    func testResizingTextChangesTheLettersNotTheScale() throws {
        let page = emptyPage()
        let text = DesignStudio.textElement(.line, on: page, layerID: page.defaultLayerID)
        let box = PlotBounds(minX: 0, minY: 0, maxX: text.widthMm, maxY: text.heightMm)
        let centre = ElementGeometry.center(of: text, box: box)
        let bigger = DesignStudio.resized(text, box: box, by: 2)
        XCTAssertEqual(bigger.scale, 1)
        XCTAssertEqual(bigger.widthMm, text.widthMm * 2, accuracy: 0.001)
        guard case .textBox(_, let before) = text.kind, case .textBox(_, let after) = bigger.kind else {
            return XCTFail("not text")
        }
        XCTAssertEqual(after.fontSizeMm, before.fontSizeMm * 2, accuracy: 0.001)
        let biggerBox = PlotBounds(minX: 0, minY: 0, maxX: bigger.widthMm, maxY: bigger.heightMm)
        let newCentre = ElementGeometry.center(of: bigger, box: biggerBox)
        XCTAssertEqual(newCentre.x, centre.x, accuracy: 0.001)
        XCTAssertEqual(newCentre.y, centre.y, accuracy: 0.001)

        // Letters stop at a size the pen can still draw.
        let tiny = DesignStudio.resized(text, box: box, by: 0.001)
        guard case .textBox(_, let smallest) = tiny.kind else { return XCTFail("not text") }
        XCTAssertEqual(smallest.fontSizeMm, DesignStudio.smallestLetterMm, accuracy: 0.001)
    }

    func testResizingAnSVGChangesItsScale() {
        let svg = PageElement(name: "S", kind: .svg("<svg/>"), layerID: UUID())
        let box = PlotBounds(minX: 0, minY: 0, maxX: 50, maxY: 50)
        XCTAssertFalse(DesignStudio.resizesNatively(svg))
        XCTAssertEqual(DesignStudio.resized(svg, box: box, by: 1.5).scale, 1.5, accuracy: 0.001)
    }

    func testOnlyTextShapesAndAdaptiveGraphicsHaveAFreeWidth() throws {
        let page = emptyPage()
        let layer = page.defaultLayerID
        XCTAssertTrue(DesignStudio.hasFreeWidth(DesignStudio.textElement(.line, on: page, layerID: layer)))
        let frame = try XCTUnwrap(DesignGraphics.graphic(id: "frame.simple"))
        XCTAssertTrue(DesignStudio.hasFreeWidth(DesignStudio.graphicElement(frame, on: page, layerID: layer)))
        let heart = try XCTUnwrap(DesignGraphics.graphic(id: "shape.heart"))
        XCTAssertFalse(DesignStudio.hasFreeWidth(DesignStudio.graphicElement(heart, on: page, layerID: layer)))
    }

    func testFontAndLetterHeightChanges() {
        let page = emptyPage()
        let text = DesignStudio.textElement(.line, on: page, layerID: page.defaultLayerID)
        let script = DesignStudio.settingFont(text, to: StrokeFontLibrary.script)
        guard case .textBox(_, let style) = script.kind else { return XCTFail("not text") }
        XCTAssertEqual(style.fontName, StrokeFontLibrary.script.id)
        XCTAssertEqual(style.letterSpacingEm, StrokeFontLibrary.script.naturalLetterSpacingEm)

        let stick = DesignStudio.settingFont(text, to: StrokeFontLibrary.penliftStick)
        guard case .textBox(_, let stickStyle) = stick.kind else { return XCTFail("not text") }
        XCTAssertEqual(stickStyle.letterSpacingEm, 0.15)

        let large = DesignStudio.settingLetterHeight(text, to: 500)
        guard case .textBox(_, let largeStyle) = large.kind else { return XCTFail("not text") }
        XCTAssertEqual(largeStyle.fontSizeMm, DesignStudio.largestLetterMm)
        XCTAssertEqual(large.widthMm, text.widthMm)
    }

    func testFitTextBoxesWidensThenShrinksAndLeavesNoOverflow() throws {
        var page = emptyPage(.a5Landscape)
        var text = DesignStudio.textElement(.line, on: page, layerID: page.defaultLayerID)
        guard case .textBox(_, let style) = text.kind else { return XCTFail("not text") }
        let centre = text.xMm

        // One word a little wider than the box: the box grows about its centre.
        text.kind = .textBox(text: "Congratulations", style: style)
        text.widthMm = 20
        page.elements = [text]
        XCTAssertTrue(page.hasTextOverflow())
        XCTAssertTrue(DesignStudio.fitTextBoxes(in: &page))
        XCTAssertFalse(page.hasTextOverflow())
        XCTAssertGreaterThan(page.elements[0].widthMm, 20)
        XCTAssertEqual(page.elements[0].xMm, centre, accuracy: 0.001)
        guard case .textBox(_, let widened) = page.elements[0].kind else { return XCTFail("not text") }
        XCTAssertEqual(widened.fontSizeMm, style.fontSizeMm, "wide enough without smaller letters")

        // One word wider than the sheet: the letters get smaller too.
        var huge = style
        huge.fontSizeMm = 40
        page.elements[0].kind = .textBox(text: "Congratulations", style: huge)
        XCTAssertTrue(DesignStudio.fitTextBoxes(in: &page))
        XCTAssertFalse(page.hasTextOverflow())
        XCTAssertLessThanOrEqual(page.elements[0].widthMm, page.format.widthMm)
        guard case .textBox(_, let shrunk) = page.elements[0].kind else { return XCTFail("not text") }
        XCTAssertLessThan(shrunk.fontSizeMm, 40)
        XCTAssertNoThrow(try PageComposer.compose(page, profile: .ta4))

        // Text that already fits is left alone.
        let settled = page
        XCTAssertFalse(DesignStudio.fitTextBoxes(in: &page))
        XCTAssertEqual(page, settled)
    }

    func testMovingSnapsTheCentreToTheSheetsCentreLines() {
        let page = emptyPage(.a5Landscape)
        var item = PageElement(
            name: "Box", kind: .shape(.rect), xMm: 40, yMm: 30, widthMm: 20, heightMm: 10,
            anchor: .center, layerID: page.defaultLayerID
        )
        item.rotationDegrees = 30
        let box = PlotBounds(minX: 0, minY: 0, maxX: 20, maxY: 10)

        let near = DesignStudio.moved(item, box: box, dx: 64, dy: 10, format: page.format, snapMm: 1.5)
        XCTAssertEqual(near.guideX, 105)
        XCTAssertNil(near.guideY)
        XCTAssertEqual(ElementGeometry.center(of: near.element, box: box).x, 105, accuracy: 1e-9)
        XCTAssertEqual(near.element.yMm, 40, accuracy: 1e-9)

        let far = DesignStudio.moved(item, box: box, dx: 10, dy: 10, format: page.format, snapMm: 1.5)
        XCTAssertNil(far.guideX)
        XCTAssertEqual(far.element.xMm, 50, accuracy: 1e-9)

        let free = DesignStudio.moved(item, box: box, dx: 64, dy: 10, format: page.format, snapMm: 0)
        XCTAssertNil(free.guideX)
        XCTAssertEqual(free.element.xMm, 104, accuracy: 1e-9)
    }

    func testABorderIsPickedOnItsLinesNotOnThePaperInsideIt() throws {
        var page = emptyPage(.a5Landscape)
        let layer = page.defaultLayerID
        let frame = DesignStudio.graphicElement(
            try XCTUnwrap(DesignGraphics.graphic(id: "frame.simple")), on: page, layerID: layer
        )
        page.elements.append(frame)
        var star = DesignStudio.graphicElement(
            try XCTUnwrap(DesignGraphics.graphic(id: "shape.star")), on: page, layerID: layer
        )
        star = ElementGeometry.moved(star, dx: -50, dy: 0)
        page.elements.append(star)

        var boxes: [UUID: PlotBounds] = [:]
        for element in page.elements {
            boxes[element.id] = ElementGeometry.localBox(of: element, profile: .ta4)
        }
        func pick(_ x: Double, _ y: Double) -> UUID? {
            DesignStudio.pick(
                elements: page.elements, boxes: boxes, paperX: x, paperY: y,
                slopMm: 1, format: page.format, profile: .ta4
            )
        }

        let frameBounds = ElementGeometry.paperBounds(of: frame, box: try XCTUnwrap(boxes[frame.id]))
        // Empty paper inside the border: nothing, though the border's box holds the point.
        XCTAssertNil(pick(170, 100))
        XCTAssertEqual(
            ElementGeometry.hitTest(elements: page.elements, boxes: boxes, paperX: 170, paperY: 100),
            frame.id
        )
        // On the border's left edge, and just beside it.
        XCTAssertEqual(pick(frameBounds.minX, 74), frame.id)
        XCTAssertEqual(pick(frameBounds.minX + 1.5, 74), frame.id)
        XCTAssertNil(pick(frameBounds.minX + 6, 74))
        // A small graphic is picked anywhere in its box, also where its outline is not.
        let centre = ElementGeometry.center(of: star, box: try XCTUnwrap(boxes[star.id]))
        XCTAssertEqual(pick(centre.x, centre.y), star.id)
    }

    func testDistanceToALine() {
        let line = [PlotPoint(x: 0, y: 0), PlotPoint(x: 10, y: 0), PlotPoint(x: 10, y: 10)]
        XCTAssertEqual(DesignStudio.distance(from: PlotPoint(x: 5, y: 3), to: line), 3, accuracy: 1e-9)
        XCTAssertEqual(DesignStudio.distance(from: PlotPoint(x: 13, y: 14), to: line), 5, accuracy: 1e-9)
        XCTAssertEqual(DesignStudio.distance(from: PlotPoint(x: -4, y: -3), to: line), 5, accuracy: 1e-9)
        XCTAssertEqual(DesignStudio.distance(from: PlotPoint(x: 1, y: 1), to: []), .infinity)
    }
}
