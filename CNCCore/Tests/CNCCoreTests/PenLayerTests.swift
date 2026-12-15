import XCTest
@testable import CNCCore

final class PenLayerTests: XCTestCase {
    private func page() -> PageDocument {
        PageDocument(format: .placeCard, bedOriginX: 40, bedOriginY: 40)
    }

    func testNextPenTakesAColourNoPenOnThePageUses() {
        var page = page()
        var seen = Set(page.layers.compactMap(\.pen.colorName))
        for _ in 0..<4 {
            let pen = page.nextPen()
            let colour = pen.colorName ?? "none"
            XCTAssertFalse(seen.contains(colour), "\(colour) is already on the page")
            seen.insert(colour)
            _ = page.addLayer(named: "Pen", pen: pen)
        }
    }

    func testNextPenIsAFineTipForDetail() {
        let pen = page().nextPen()
        XCTAssertEqual(pen.tipWidthMm, 0.3)
        XCTAssertEqual(pen.name, "Fineliner")
    }

    func testNextPenIsNeverTheSamePenObjectTwice() {
        let page = page()
        XCTAssertNotEqual(page.nextPen().id, page.nextPen().id)
    }

    func testNextPenStillWorksOnceEveryColourIsTaken() {
        var page = page()
        for ink in PenPreset.inkPalette {
            _ = page.addLayer(named: ink.name, pen: PenPreset(name: "P", colorHex: ink.hex))
        }
        XCTAssertNotNil(page.nextPen().colorName)
    }

    func testPenLayersAreTheVisibleLayersInPlottingOrder() {
        var page = page()
        let second = page.addLayer(named: "Second", pen: .fineliner)
        let hidden = page.addLayer(named: "Hidden", pen: .marker)
        page.layers[page.layers.firstIndex { $0.id == hidden }!].visible = false
        XCTAssertEqual(page.penLayers.map(\.id), [page.defaultLayerID, second])
    }

    func testMovingAnElementToAnotherPenChangesItsLayer() {
        var page = page()
        let second = page.addLayer(named: "Second", pen: .fineliner)
        let element = PageElement(name: "A", kind: .text("A", heightMm: 8), xMm: 5, yMm: 10, layerID: page.defaultLayerID)
        page.elements = [element]
        XCTAssertTrue(page.moveElement(element.id, toLayer: second))
        XCTAssertEqual(page.elements[0].layerID, second)
    }

    func testMovingToAMissingPenChangesNothing() {
        var page = page()
        let element = PageElement(name: "A", kind: .text("A", heightMm: 8), xMm: 5, yMm: 10, layerID: page.defaultLayerID)
        page.elements = [element]
        XCTAssertFalse(page.moveElement(element.id, toLayer: UUID()))
        XCTAssertEqual(page.elements[0].layerID, page.defaultLayerID)
    }

    func testAnUnusedPenCanBeRemoved() {
        var page = page()
        let extra = page.addLayer(named: "Extra", pen: .fineliner)
        XCTAssertTrue(page.canRemoveLayer(extra))
        XCTAssertTrue(page.removeLayer(extra))
        XCTAssertFalse(page.layers.contains { $0.id == extra })
    }

    func testAPenWithArtworkOnItIsKept() {
        var page = page()
        let extra = page.addLayer(named: "Extra", pen: .fineliner)
        page.elements = [PageElement(name: "A", kind: .text("A", heightMm: 8), xMm: 5, yMm: 10, layerID: extra)]
        XCTAssertFalse(page.canRemoveLayer(extra))
        XCTAssertFalse(page.removeLayer(extra))
        XCTAssertTrue(page.layers.contains { $0.id == extra })
    }

    func testTheLastPenIsKept() {
        var page = page()
        let only = page.defaultLayerID
        XCTAssertFalse(page.removeLayer(only))
        XCTAssertEqual(page.layers.count, 1)
    }
}
