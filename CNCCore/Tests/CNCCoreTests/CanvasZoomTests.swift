import XCTest
@testable import CNCCore

final class CanvasZoomTests: XCTestCase {
    /// A view 400 × 600 points with a sheet 300 × 400 fitted in its middle.
    private let frame = CanvasZoom.Frame(
        viewWidth: 400, viewHeight: 600,
        sheetX: 50, sheetY: 100, sheetWidth: 300, sheetHeight: 400,
        marginPoints: 40
    )

    private func at(_ zoom: CanvasZoom, _ x: Double, _ y: Double) -> (x: Double, y: Double) {
        zoom.place(x: x, y: y)
    }

    func testFitLeavesEveryPointWhereItIs() {
        let fit = CanvasZoom.fit
        XCTAssertTrue(fit.isFit)
        XCTAssertEqual(fit.scale, 1)
        XCTAssertEqual(fit.percent, 100)
        let point = at(fit, 123, 456)
        XCTAssertEqual(point.x, 123)
        XCTAssertEqual(point.y, 456)
    }

    func testZoomingKeepsThePointUnderTheFingersStill() {
        // The sheet's centre, then a point away from it.
        for anchor in [(200.0, 300.0), (230.0, 340.0)] {
            let zoomed = CanvasZoom.fit.zoomed(by: 2, aboutX: anchor.0, aboutY: anchor.1, in: frame)
            XCTAssertEqual(zoomed.scale, 2, accuracy: 1e-9)
            XCTAssertFalse(zoomed.isFit)
            XCTAssertEqual(zoomed.percent, 200)
            let still = at(zoomed, anchor.0, anchor.1)
            XCTAssertEqual(still.x, anchor.0, accuracy: 1e-9)
            XCTAssertEqual(still.y, anchor.1, accuracy: 1e-9)
        }
    }

    func testZoomingInStepsIsTheSameAsZoomingAtOnce() {
        var stepped = CanvasZoom.fit
        for _ in 0..<4 {
            stepped = stepped.zoomed(by: pow(3, 0.25), aboutX: 205, aboutY: 302, in: frame)
        }
        let once = CanvasZoom.fit.zoomed(by: 3, aboutX: 205, aboutY: 302, in: frame)
        XCTAssertEqual(stepped.scale, once.scale, accuracy: 1e-9)
        XCTAssertEqual(stepped.offsetX, once.offsetX, accuracy: 1e-6)
        XCTAssertEqual(stepped.offsetY, once.offsetY, accuracy: 1e-6)
    }

    func testTheZoomStopsAtItsLimits() {
        let most = CanvasZoom.fit.zoomed(by: 100, aboutX: 200, aboutY: 300, in: frame)
        XCTAssertEqual(most.scale, CanvasZoom.most)
        // Zooming out past the fitted size is the fitted size, exactly.
        let out = most.zoomed(by: 0.001, aboutX: 90, aboutY: 500, in: frame)
        XCTAssertEqual(out, .fit)
        XCTAssertEqual(CanvasZoom.fit.zoomed(by: 0.5, aboutX: 200, aboutY: 300, in: frame), .fit)
    }

    func testAZoomThatIsNotANumberChangesNothing() {
        let zoomed = CanvasZoom.fit.zoomed(by: 2, aboutX: 200, aboutY: 300, in: frame)
        XCTAssertEqual(zoomed.zoomed(by: .nan, aboutX: 200, aboutY: 300, in: frame), zoomed)
        XCTAssertEqual(zoomed.zoomed(by: 0, aboutX: 200, aboutY: 300, in: frame), zoomed)
        XCTAssertEqual(zoomed.zoomed(by: -3, aboutX: 200, aboutY: 300, in: frame), zoomed)
        XCTAssertEqual(zoomed.panned(dx: .infinity, dy: 0, in: frame), zoomed)
    }

    func testTheFittedSheetDoesNotPan() {
        XCTAssertEqual(CanvasZoom.fit.panned(dx: 80, dy: -40, in: frame), .fit)
    }

    func testAZoomedSheetPansWithTheFingers() {
        let zoomed = CanvasZoom.fit.zoomed(by: 3, aboutX: 200, aboutY: 300, in: frame)
        let before = at(zoomed, 200, 300)
        let panned = zoomed.panned(dx: 25, dy: -60, in: frame)
        let after = at(panned, 200, 300)
        XCTAssertEqual(after.x - before.x, 25, accuracy: 1e-9)
        XCTAssertEqual(after.y - before.y, -60, accuracy: 1e-9)
        XCTAssertEqual(panned.scale, 3)
    }

    func testTheSheetCannotBePannedOutOfSight() {
        let zoomed = CanvasZoom.fit.zoomed(by: 3, aboutX: 200, aboutY: 300, in: frame)
        // Dragged far right and down: the sheet's left and top edges stop at the margin.
        let far = zoomed.panned(dx: 5000, dy: 5000, in: frame)
        let corner = at(far, 50, 100)
        XCTAssertEqual(corner.x, 40, accuracy: 1e-9)
        XCTAssertEqual(corner.y, 40, accuracy: 1e-9)
        // Dragged far left and up: its right and bottom edges stop at the margin.
        let back = zoomed.panned(dx: -5000, dy: -5000, in: frame)
        let opposite = at(back, 350, 500)
        XCTAssertEqual(opposite.x, 360, accuracy: 1e-9)
        XCTAssertEqual(opposite.y, 560, accuracy: 1e-9)
    }

    func testASheetStillSmallerThanTheViewStaysCentredOnThatAxis() {
        // A wide view: at 1.5× the sheet is 450 wide in a view of 1000.
        let wide = CanvasZoom.Frame(
            viewWidth: 1000, viewHeight: 600,
            sheetX: 350, sheetY: 100, sheetWidth: 300, sheetHeight: 400,
            marginPoints: 40
        )
        let zoomed = CanvasZoom.fit
            .zoomed(by: 1.5, aboutX: 380, aboutY: 150, in: wide)
            .panned(dx: 300, dy: 0, in: wide)
        let left = zoomed.place(x: 350, y: 100)
        let right = zoomed.place(x: 650, y: 500)
        XCTAssertEqual((left.x + right.x) / 2, 500, accuracy: 1e-9)
        // Its height, 600, is more than the view less its margins, so it moves up and down.
        XCTAssertEqual(zoomed.panned(dx: 0, dy: -30, in: wide).offsetY, zoomed.offsetY - 30, accuracy: 1e-9)
    }

    func testAZoomSettlesWhenTheViewChanges() {
        let zoomed = CanvasZoom.fit
            .zoomed(by: 3, aboutX: 200, aboutY: 300, in: frame)
            .panned(dx: -5000, dy: -5000, in: frame)
        // The view turns on its side: the sheet is fitted anew.
        let turned = CanvasZoom.Frame(
            viewWidth: 600, viewHeight: 400,
            sheetX: 175, sheetY: 30, sheetWidth: 250, sheetHeight: 340,
            marginPoints: 40
        )
        let settled = zoomed.settled(in: turned)
        XCTAssertEqual(settled.scale, 3)
        let corner = settled.place(x: 425, y: 370)
        XCTAssertGreaterThanOrEqual(corner.x, 560 - 1e-9)
        XCTAssertGreaterThanOrEqual(corner.y, 360 - 1e-9)
        XCTAssertEqual(settled.settled(in: turned), settled)
        XCTAssertEqual(CanvasZoom.fit.settled(in: turned), .fit)
    }

    func testAStepZoomsAboutTheMiddleOfTheView() {
        let closer = CanvasZoom.fit.stepped(closer: true, in: frame)
        XCTAssertEqual(closer.scale, 1.5, accuracy: 1e-9)
        let middle = closer.place(x: 200, y: 300)
        XCTAssertEqual(middle.x, 200, accuracy: 1e-9)
        XCTAssertEqual(middle.y, 300, accuracy: 1e-9)
        XCTAssertEqual(closer.stepped(closer: false, in: frame), .fit)
        XCTAssertEqual(CanvasZoom.fit.stepped(closer: false, in: frame), .fit)
        var most = CanvasZoom.fit
        for _ in 0..<20 { most = most.stepped(closer: true, in: frame) }
        XCTAssertEqual(most.scale, CanvasZoom.most)
        XCTAssertFalse(most.canZoomIn)
        XCTAssertTrue(most.canZoomOut)
        XCTAssertTrue(CanvasZoom.fit.canZoomIn)
        XCTAssertFalse(CanvasZoom.fit.canZoomOut)
    }
}
