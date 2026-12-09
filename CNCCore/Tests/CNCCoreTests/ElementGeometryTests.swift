import XCTest
@testable import CNCCore

final class ElementGeometryTests: XCTestCase {
    private func element(rotation: Double = 0, scale: Double = 1, anchor: PageAnchor = .center) -> PageElement {
        PageElement(
            name: "Box", kind: .shape(.rect),
            xMm: 100, yMm: 60, widthMm: 40, heightMm: 20,
            rotationDegrees: rotation, scale: scale, anchor: anchor, layerID: UUID()
        )
    }

    private let box = PlotBounds(minX: 0, minY: 0, maxX: 40, maxY: 20)

    func testPaperAndLocalPointsRoundTrip() {
        for anchor in [PageAnchor.center, .bottomLeft, .topCenter] {
            let item = element(rotation: 37, scale: 1.6, anchor: anchor)
            let paper = ElementGeometry.paperPoint(item, localX: 12, localY: 7)
            let local = ElementGeometry.localPoint(item, paperX: paper.x, paperY: paper.y)
            XCTAssertEqual(local.x, 12, accuracy: 1e-9)
            XCTAssertEqual(local.y, 7, accuracy: 1e-9)
        }
    }

    func testPaperPointAgreesWithTheComposer() throws {
        let item = element(rotation: 30, scale: 1.5, anchor: .topCenter)
        let job = try PageComposer.plotJob(for: item, profile: .ta4)
        let placed = try XCTUnwrap(PageComposer.transform(job, element: item, page: PageDocument(bedOriginX: 0, bedOriginY: 0)).drawBounds)
        let bounds = ElementGeometry.paperBounds(of: item, box: box)
        XCTAssertEqual(bounds.minX, placed.minX, accuracy: 0.01)
        XCTAssertEqual(bounds.maxX, placed.maxX, accuracy: 0.01)
        XCTAssertEqual(bounds.minY, placed.minY, accuracy: 0.01)
        XCTAssertEqual(bounds.maxY, placed.maxY, accuracy: 0.01)
    }

    func testHitTestHonoursRotationAndPrefersTheSmallerBox() {
        let turned = element(rotation: 90)
        // Turned a quarter, the 40 × 20 box is 20 wide and 40 tall about its centre.
        XCTAssertTrue(ElementGeometry.contains(turned, box: box, paperX: 100, paperY: 78))
        XCTAssertFalse(ElementGeometry.contains(turned, box: box, paperX: 118, paperY: 60))
        XCTAssertTrue(ElementGeometry.contains(turned, box: box, paperX: 111, paperY: 60, slopMm: 2))

        var border = element()
        border.widthMm = 200
        border.heightMm = 120
        border.zOrder = 9
        let inner = element()
        let boxes = [
            border.id: PlotBounds(minX: 0, minY: 0, maxX: 200, maxY: 120),
            inner.id: box,
        ]
        let hit = ElementGeometry.hitTest(elements: [border, inner], boxes: boxes, paperX: 100, paperY: 60)
        XCTAssertEqual(hit, inner.id)
        let outside = ElementGeometry.hitTest(elements: [border, inner], boxes: boxes, paperX: 30, paperY: 20)
        XCTAssertEqual(outside, border.id)
        XCTAssertNil(ElementGeometry.hitTest(elements: [border, inner], boxes: boxes, paperX: 300, paperY: 20))

        var hidden = inner
        hidden.visible = false
        XCTAssertEqual(
            ElementGeometry.hitTest(elements: [border, hidden], boxes: boxes, paperX: 100, paperY: 60),
            border.id
        )
    }

    func testScaleAndRotateKeepTheCentreInPlace() {
        let item = element(rotation: 20, scale: 1, anchor: .bottomLeft)
        let centre = ElementGeometry.center(of: item, box: box)

        let scaled = ElementGeometry.scaled(item, box: box, to: 2.5)
        XCTAssertEqual(scaled.scale, 2.5)
        let scaledCentre = ElementGeometry.center(of: scaled, box: box)
        XCTAssertEqual(scaledCentre.x, centre.x, accuracy: 1e-9)
        XCTAssertEqual(scaledCentre.y, centre.y, accuracy: 1e-9)

        let rotated = ElementGeometry.rotated(item, box: box, to: 135)
        XCTAssertEqual(rotated.rotationDegrees, 135)
        let rotatedCentre = ElementGeometry.center(of: rotated, box: box)
        XCTAssertEqual(rotatedCentre.x, centre.x, accuracy: 1e-9)
        XCTAssertEqual(rotatedCentre.y, centre.y, accuracy: 1e-9)

        let moved = ElementGeometry.centered(item, box: box, atX: 10, y: 15)
        let movedCentre = ElementGeometry.center(of: moved, box: box)
        XCTAssertEqual(movedCentre.x, 10, accuracy: 1e-9)
        XCTAssertEqual(movedCentre.y, 15, accuracy: 1e-9)
    }

    func testResizeKeepsTheChosenEdgeInPlace() {
        let item = element(rotation: 25, anchor: .topCenter)
        let leftMiddle = ElementGeometry.paperPoint(item, localX: 0, localY: 10)
        let wider = ElementGeometry.resized(item, widthMm: 90, fixedX: 0, fixedY: 0.5)
        XCTAssertEqual(wider.widthMm, 90)
        let after = ElementGeometry.paperPoint(wider, localX: 0, localY: 10)
        XCTAssertEqual(after.x, leftMiddle.x, accuracy: 1e-9)
        XCTAssertEqual(after.y, leftMiddle.y, accuracy: 1e-9)
        XCTAssertEqual(ElementGeometry.resized(item, widthMm: -5).widthMm, 1)
    }

    func testScaleToFitOnlyShrinks() {
        var big = element()
        big.widthMm = 400
        big.heightMm = 100
        let bigBox = PlotBounds(minX: 0, minY: 0, maxX: 400, maxY: 100)
        let fitted = ElementGeometry.scaleToFit(big, box: bigBox, format: .a5Landscape, marginMm: 5)
        XCTAssertEqual(fitted, 0.5, accuracy: 1e-9)
        XCTAssertEqual(ElementGeometry.scaleToFit(element(), box: box, format: .a5Landscape, marginMm: 5), 1)
    }

    func testNormalizedDegrees() {
        XCTAssertEqual(ElementGeometry.normalizedDegrees(270), -90)
        XCTAssertEqual(ElementGeometry.normalizedDegrees(-190), 170)
        XCTAssertEqual(ElementGeometry.normalizedDegrees(540), 180)
        XCTAssertEqual(ElementGeometry.normalizedDegrees(88, snapWithin: 3), 90)
        XCTAssertEqual(ElementGeometry.normalizedDegrees(80, snapWithin: 3), 80)
    }

    func testLocalBoxOfDrawnArtworkIsMeasured() throws {
        let ink = InkDocument(strokes: [InkDocument.Stroke(samples: [
            InkDocument.Sample(x: 30, y: 40, pressure: 0.5),
            InkDocument.Sample(x: 70, y: 40, pressure: 0.5),
            InkDocument.Sample(x: 70, y: 90, pressure: 0.5),
        ])])
        let item = PageElement(name: "Ink", kind: .ink(ink), xMm: 0, yMm: 0, layerID: UUID())
        let measured = try XCTUnwrap(ElementGeometry.localBox(of: item, profile: .ta4))
        XCTAssertGreaterThan(measured.width, 30)
        XCTAssertGreaterThan(measured.height, 40)
        XCTAssertEqual(ElementGeometry.localBox(of: element(), profile: .ta4), box)
    }
}
