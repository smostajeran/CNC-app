import XCTest
@testable import CNCCore

final class ImageTracerTests: XCTestCase {
    /// A white bitmap with ink wherever `ink` says so.
    private func bitmap(width: Int, height: Int, ink: (Int, Int) -> Bool) -> GrayImage {
        var pixels = [UInt8](repeating: 255, count: width * height)
        for y in 0..<height {
            for x in 0..<width where ink(x, y) { pixels[y * width + x] = 0 }
        }
        return GrayImage(width: width, height: height, pixels: pixels)!
    }

    func testRejectsMismatchedBitmap() {
        XCTAssertNil(GrayImage(width: 4, height: 4, pixels: [0, 1, 2]))
        XCTAssertNil(GrayImage(width: 0, height: 4, pixels: []))
    }

    func testAutomaticThresholdSeparatesDarkFromLight() {
        var pixels = [UInt8](repeating: 220, count: 100)
        for index in 0..<30 { pixels[index] = 35 }
        let image = GrayImage(width: 10, height: 10, pixels: pixels)!
        let threshold = ImageTracer.automaticThreshold(image)
        XCTAssertGreaterThanOrEqual(threshold, 35)
        XCTAssertLessThan(threshold, 220)
        XCTAssertEqual(ImageTracer.inkCoverage(image), 0.3, accuracy: 0.001)
    }

    func testOutlineOfAFilledSquare() throws {
        let image = bitmap(width: 100, height: 80) { x, y in (20..<60).contains(x) && (10..<50).contains(y) }
        let artwork = try XCTUnwrap(ImageTracer.trace(image, widthMm: 50))
        // 40 px of a 100 px picture drawn 50 mm wide is 20 mm.
        XCTAssertEqual(artwork.strokes.count, 1)
        XCTAssertEqual(artwork.widthMm, 20, accuracy: 0.6)
        XCTAssertEqual(artwork.heightMm, 20, accuracy: 0.6)
        let loop = artwork.polylines[0]
        XCTAssertEqual(loop.first, loop.last, "an outline is a closed loop")
        XCTAssertLessThan(loop.count, 40, "straight edges need few points")
    }

    func testOutlineOfARingHasAnInnerAndAnOuterLoop() throws {
        let image = bitmap(width: 120, height: 120) { x, y in
            let d = (Double(x - 60) * Double(x - 60) + Double(y - 60) * Double(y - 60)).squareRoot()
            return d < 50 && d > 35
        }
        let artwork = try XCTUnwrap(ImageTracer.trace(image, widthMm: 120))
        XCTAssertEqual(artwork.strokes.count, 2)
        XCTAssertEqual(artwork.widthMm, 100, accuracy: 2)
    }

    func testCentrelineOfAThickLineIsOneStroke() throws {
        let image = bitmap(width: 120, height: 40) { x, y in (10..<110).contains(x) && (16..<24).contains(y) }
        let artwork = try XCTUnwrap(ImageTracer.trace(
            image, options: ImageTraceOptions(mode: .centerline), widthMm: 120
        ))
        XCTAssertEqual(artwork.strokes.count, 1)
        XCTAssertGreaterThan(artwork.widthMm, 85)
        XCTAssertLessThan(artwork.heightMm, 3, "a single line along the middle, not an outline")
    }

    func testSpecksAreDroppedAndBlankPicturesTraceToNothing() throws {
        let speck = bitmap(width: 60, height: 60) { x, y in
            (x == 5 && y == 5) || ((20..<50).contains(x) && (20..<50).contains(y))
        }
        XCTAssertEqual(try XCTUnwrap(ImageTracer.trace(speck, widthMm: 60)).strokes.count, 1)

        let blank = bitmap(width: 20, height: 20) { _, _ in false }
        XCTAssertNil(ImageTracer.trace(blank, options: ImageTraceOptions(threshold: 0.5), widthMm: 60))
        XCTAssertNil(ImageTracer.trace(speck, widthMm: 0))
    }

    func testInvertTracesTheLightArea() throws {
        let image = bitmap(width: 60, height: 60) { x, y in !((20..<40).contains(x) && (20..<40).contains(y)) }
        let artwork = try XCTUnwrap(ImageTracer.trace(
            image, options: ImageTraceOptions(threshold: 0.5, invert: true), widthMm: 60
        ))
        XCTAssertEqual(artwork.strokes.count, 1)
        XCTAssertEqual(artwork.widthMm, 20, accuracy: 0.6)
    }

    func testTouchingCornersStaySeparateLoops() throws {
        // Two squares that meet only at a corner.
        let image = bitmap(width: 60, height: 60) { x, y in
            ((10..<30).contains(x) && (10..<30).contains(y)) || ((30..<50).contains(x) && (30..<50).contains(y))
        }
        let artwork = try XCTUnwrap(ImageTracer.trace(image, options: ImageTraceOptions(threshold: 0.5), widthMm: 60))
        XCTAssertEqual(artwork.strokes.count, 2)
    }
}
