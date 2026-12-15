import XCTest
@testable import CNCCore

final class GeneratedPlacementTests: XCTestCase {
    private func page(margin: Double = 5) -> PageDocument {
        var page = PageDocument()
        page.format = .a4OnTA4Bed
        page.editor.marginMm = margin
        page.bedOriginX = 0
        page.bedOriginY = 0
        return page
    }

    private func design(on page: PageDocument, _ layers: [[[PlotPoint]]]) -> GeneratedDesign {
        let area = DesignStudio.generateArea(on: page)
        return GeneratedDesign(widthMm: area.widthMm, heightMm: area.heightMm, layers: layers)
    }

    private let corner = [
        [PlotPoint(x: 10, y: 20), PlotPoint(x: 50, y: 20)],
        [PlotPoint(x: 10, y: 20), PlotPoint(x: 10, y: 50)],
    ]

    func testTheDrawingAreaIsThePageInsideItsMargin() {
        let area = DesignStudio.generateArea(on: page(margin: 5))
        XCTAssertEqual(area.widthMm, PageFormat.a4OnTA4Bed.widthMm - 10, accuracy: 0.001)
        XCTAssertEqual(area.heightMm, PageFormat.a4OnTA4Bed.heightMm - 10, accuracy: 0.001)
        XCTAssertEqual(area.marginMm, 5, accuracy: 0.001)
    }

    func testAHugeMarginStillLeavesHalfThePage() {
        let area = DesignStudio.generateArea(on: page(margin: 500))
        XCTAssertEqual(area.marginMm, PageFormat.a4OnTA4Bed.heightMm / 4, accuracy: 0.001)
        XCTAssertGreaterThan(area.heightMm, 0)
    }

    func testEachPenWithLinesBecomesOneElementOnItsOwnLayer() {
        var page = page()
        let second = PageLayer(name: "Pen 2", pen: .fineliner, order: 1)
        page.layers.append(second)
        let elements = DesignStudio.generatedElements(
            design(on: page, [corner, [], corner]),
            name: "Camera",
            on: page,
            layerIDs: [page.defaultLayerID, second.id, second.id]
        )
        XCTAssertEqual(elements.count, 2)
        XCTAssertEqual(elements.map(\.layerID), [page.defaultLayerID, second.id])
        XCTAssertEqual(elements.map(\.name), ["Camera", "Camera"])
        XCTAssertLessThan(elements[0].zOrder, elements[1].zOrder)
        XCTAssertGreaterThan(elements[0].zOrder, page.elements.map(\.zOrder).max() ?? 0)
    }

    func testAnElementSitsWhereTheDrawingPutItsLines() throws {
        let page = page(margin: 5)
        let element = try XCTUnwrap(DesignStudio.generatedElements(
            design(on: page, [corner]), name: "Camera", on: page, layerIDs: [page.defaultLayerID]
        ).first)
        XCTAssertEqual(element.widthMm, 40, accuracy: 0.01)
        XCTAssertEqual(element.heightMm, 30, accuracy: 0.01)
        // On the plotter the lines land at the margin plus where they were drawn.
        let job = PageComposer.transform(
            try PageComposer.plotJob(for: element, profile: .ta4), element: element, page: page
        )
        XCTAssertEqual(job.bounds.minX, 15, accuracy: 0.02)
        XCTAssertEqual(job.bounds.maxX, 55, accuracy: 0.02)
        XCTAssertEqual(job.bounds.minY, 25, accuracy: 0.02)
        XCTAssertEqual(job.bounds.maxY, 55, accuracy: 0.02)
    }

    func testAPenWhoseLayerIsGoneDrawsOnTheFallbackLayer() {
        let page = page()
        let elements = DesignStudio.generatedElements(
            design(on: page, [corner, corner]),
            name: "Camera",
            on: page,
            layerIDs: [page.defaultLayerID, UUID()]
        )
        XCTAssertEqual(elements.map(\.layerID), [page.defaultLayerID, page.defaultLayerID])
    }

    func testTheRequestListsThePagesPensInPlotOrder() {
        var page = page(margin: 5)
        var marker = PenPreset.marker
        marker.colorHex = "#1B3A6B"
        let second = PageLayer(name: "Pen 2", pen: marker, order: 1)
        let hidden = PageLayer(name: "Pen 3", pen: .fountain, visible: false, order: 2)
        page.layers += [second, hidden]
        let made = DesignStudio.generateRequest(idea: "A kettle", style: .patent, on: page)
        XCTAssertEqual(made.layerIDs, [page.defaultLayerID, second.id])
        XCTAssertEqual(made.request.pens.map(\.number), [1, 2])
        XCTAssertEqual(made.request.pens[1].name, marker.name)
        XCTAssertEqual(made.request.pens[1].tipWidthMm, 1.0)
        XCTAssertEqual(made.request.pens[1].colorName, "blue")
        XCTAssertEqual(made.request.style, .patent)
        XCTAssertEqual(made.request.idea, "A kettle")
        XCTAssertEqual(made.request.widthMm, PageFormat.a4OnTA4Bed.widthMm - 10, accuracy: 0.001)
    }

    func testOnThePaperItWasMadeForADrawingIsPlacedAtFullSize() {
        let page = page(margin: 5)
        let fit = DesignStudio.generatedFit(design(on: page, [corner]), on: page)
        XCTAssertEqual(fit.scale, 1, accuracy: 0.0001)
        XCTAssertEqual(fit.originX, 5, accuracy: 0.0001)
        XCTAssertEqual(fit.originY, 5, accuracy: 0.0001)
    }

    func testADrawingMadeForLargerPaperIsShrunkOntoTheCurrentPage() throws {
        let made = design(on: page(margin: 5), [[
            [PlotPoint(x: 0, y: 0), PlotPoint(x: 287, y: 0)],
            [PlotPoint(x: 0, y: 0), PlotPoint(x: 0, y: 189)],
        ]])
        var small = page(margin: 5)
        small.format = PageFormat(id: "half", name: "Half", widthMm: 148.5, heightMm: 100)
        let element = try XCTUnwrap(
            DesignStudio.generatedElements(made, name: "Camera", on: small, layerIDs: [small.defaultLayerID]).first
        )
        let job = PageComposer.transform(
            try PageComposer.plotJob(for: element, profile: .ta4), element: element, page: small
        )
        XCTAssertGreaterThanOrEqual(job.bounds.minX, 5 - 0.02)
        XCTAssertLessThanOrEqual(job.bounds.maxX, 148.5 - 5 + 0.02)
        XCTAssertGreaterThanOrEqual(job.bounds.minY, 5 - 0.02)
        XCTAssertLessThanOrEqual(job.bounds.maxY, 100 - 5 + 0.02)
        // Shrunk evenly: still 287 by 189 in shape.
        XCTAssertEqual(element.widthMm / element.heightMm, 287 / 189, accuracy: 0.01)
    }

    func testFewerLayersThanPensStillPlacesEveryPen() {
        let page = page()
        XCTAssertEqual(
            DesignStudio.generatedElements(design(on: page, [corner, corner]), name: "Camera", on: page, layerIDs: []).count,
            2
        )
    }
}
