import XCTest
@testable import CNCCore

final class PathArtworkTests: XCTestCase {
    private let triangle = [[
        PlotPoint(x: 10, y: 20), PlotPoint(x: 50, y: 20), PlotPoint(x: 30, y: 50), PlotPoint(x: 10, y: 20),
    ]]

    func testFittingMovesStrokesToTheOrigin() throws {
        let artwork = try XCTUnwrap(PathArtwork(fitting: triangle))
        XCTAssertEqual(artwork.widthMm, 40, accuracy: 0.001)
        XCTAssertEqual(artwork.heightMm, 30, accuracy: 0.001)
        XCTAssertEqual(artwork.pointCount, 4)
        XCTAssertEqual(artwork.polylines[0][0], PlotPoint(x: 0, y: 0))
        XCTAssertNil(PathArtwork(fitting: []))
        XCTAssertNil(PathArtwork(fitting: [[PlotPoint(x: 1, y: 1)]]))
    }

    func testPlotJobStretchesToTheElementSize() throws {
        let artwork = try XCTUnwrap(PathArtwork(fitting: triangle))
        let job = artwork.plotJob(widthMm: 80, heightMm: 15)
        let bounds = try XCTUnwrap(job.drawBounds)
        XCTAssertEqual(bounds.minX, 0, accuracy: 0.001)
        XCTAssertEqual(bounds.maxX, 80, accuracy: 0.001)
        XCTAssertEqual(bounds.maxY, 15, accuracy: 0.001)
    }

    func testCodableRoundTrip() throws {
        let artwork = try XCTUnwrap(PathArtwork(fitting: triangle))
        let element = PageElement(name: "G", kind: .paths(artwork), layerID: UUID())
        let data = try JSONEncoder().encode(element)
        let decoded = try JSONDecoder().decode(PageElement.self, from: data)
        XCTAssertEqual(decoded, element)
        XCTAssertEqual(decoded.typeLabel, "Graphic")
    }

    func testPathsElementComposesOnThePage() throws {
        var page = PageDocument(format: .placeCard, bedOriginX: 0, bedOriginY: 0)
        let artwork = try XCTUnwrap(PathArtwork(fitting: triangle))
        page.elements = [PageElement(
            name: "Triangle", kind: .paths(artwork),
            xMm: 50, yMm: 25, widthMm: 40, heightMm: 30, anchor: .center, layerID: page.defaultLayerID
        )]
        let composed = try PageComposer.compose(page, profile: .ta4)
        XCTAssertEqual(composed.job.commands.count, 4)
        let placed = try XCTUnwrap(ArtworkPlacement.placedJob(page: page, profile: .ta4)?.drawBounds)
        XCTAssertEqual(placed.minX, 30, accuracy: 0.01)
        XCTAssertEqual(placed.maxX, 70, accuracy: 0.01)
        XCTAssertEqual(placed.minY, 10, accuracy: 0.01)
        XCTAssertEqual(placed.maxY, 40, accuracy: 0.01)
    }

    func testSimplifierKeepsCornersAndDropsCollinearPoints() {
        let line = (0...20).map { PlotPoint(x: Double($0), y: 0) } + (1...20).map { PlotPoint(x: 20, y: Double($0)) }
        let simplified = PolylineSimplifier.simplify(line, toleranceMm: 0.1)
        XCTAssertEqual(simplified, [PlotPoint(x: 0, y: 0), PlotPoint(x: 20, y: 0), PlotPoint(x: 20, y: 20)])
        let thinned = PolylineSimplifier.thin(line, spacingMm: 5)
        XCTAssertLessThan(thinned.count, line.count)
        XCTAssertEqual(thinned.first, line.first)
        XCTAssertEqual(thinned.last, line.last)
    }
}

final class DesignGraphicsTests: XCTestCase {
    func testEveryGraphicDrawsInsideItsBox() {
        XCTAssertGreaterThanOrEqual(DesignGraphics.all.count, 40)
        XCTAssertEqual(Set(DesignGraphics.all.map(\.id)).count, DesignGraphics.all.count)
        for graphic in DesignGraphics.all {
            let artwork = graphic.artwork
            XCTAssertFalse(artwork.isEmpty, graphic.id)
            XCTAssertEqual(artwork.widthMm, graphic.defaultWidthMm, accuracy: 0.02, graphic.id)
            XCTAssertEqual(artwork.heightMm, graphic.defaultHeightMm, accuracy: 0.02, graphic.id)
            for stroke in artwork.polylines {
                XCTAssertGreaterThanOrEqual(stroke.count, 2, graphic.id)
                for point in stroke {
                    XCTAssertGreaterThanOrEqual(point.x, -0.02, graphic.id)
                    XCTAssertLessThanOrEqual(point.x, artwork.widthMm + 0.02, graphic.id)
                    XCTAssertGreaterThanOrEqual(point.y, -0.02, graphic.id)
                    XCTAssertLessThanOrEqual(point.y, artwork.heightMm + 0.02, graphic.id)
                }
            }
        }
    }

    func testEveryCategoryHasGraphics() {
        for category in DesignGraphic.Category.allCases {
            XCTAssertFalse(DesignGraphics.graphics(in: category).isEmpty, category.rawValue)
        }
    }

    func testAdaptiveGraphicIsRedrawnForItsSizeNotStretched() throws {
        let frame = try XCTUnwrap(DesignGraphics.graphic(id: "frame.scalloped"))
        XCTAssertTrue(frame.adaptive)
        let small = frame.artwork(widthMm: 60, heightMm: 40)
        let wide = frame.artwork(widthMm: 240, heightMm: 40)
        // A wider frame gets more scallops rather than wider ones.
        XCTAssertGreaterThan(wide.pointCount, small.pointCount * 2)

        // Resizing the element redraws it too, through the generator id it carries.
        let job = small.plotJob(widthMm: 240, heightMm: 40)
        let redrawn = wide.plotJob(widthMm: 240, heightMm: 40)
        XCTAssertEqual(job.commands.count, redrawn.commands.count)
        let bounds = try XCTUnwrap(job.drawBounds)
        XCTAssertEqual(bounds.width, 240, accuracy: 0.05)
        XCTAssertEqual(bounds.height, 40, accuracy: 0.05)
    }

    func testFixedGraphicKeepsItsProportions() throws {
        let heart = try XCTUnwrap(DesignGraphics.graphic(id: "shape.heart"))
        XCTAssertFalse(heart.adaptive)
        XCTAssertNil(heart.artwork.generator)
        let bounds = try XCTUnwrap(heart.artwork.plotJob(widthMm: 20, heightMm: 20 * heart.defaultHeightMm / heart.defaultWidthMm).drawBounds)
        XCTAssertEqual(bounds.width, 20, accuracy: 0.05)
    }
}
