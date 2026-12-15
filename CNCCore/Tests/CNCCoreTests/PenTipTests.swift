import XCTest
@testable import CNCCore

final class PenTipTests: XCTestCase {
    func testNewPenHasHalfMillimetreTip() {
        XCTAssertEqual(PenPreset(name: "Pen").tipWidthMm, 0.5)
    }

    func testBuiltInPensHaveTheirOwnTipWidths() {
        XCTAssertEqual(PenPreset.ballpoint.tipWidthMm, 0.5)
        XCTAssertEqual(PenPreset.fineliner.tipWidthMm, 0.3)
        XCTAssertEqual(PenPreset.fountain.tipWidthMm, 0.6)
        XCTAssertEqual(PenPreset.marker.tipWidthMm, 1.0)
    }

    func testTipWidthIsKeptWithinRange() {
        XCTAssertEqual(PenPreset(name: "Thin", tipWidthMm: 0).tipWidthMm, 0.05)
        XCTAssertEqual(PenPreset(name: "Thick", tipWidthMm: 40).tipWidthMm, 5)
    }

    func testProjectSavedBeforeTipWidthOpensWithDefault() throws {
        let old = ##"{"name":"Old pen","colorHex":"#111111"}"##
        let pen = try JSONDecoder().decode(PenPreset.self, from: Data(old.utf8))
        XCTAssertEqual(pen.tipWidthMm, 0.5)
    }

    func testTipWidthSurvivesSaveAndOpen() throws {
        let data = try JSONEncoder().encode(PenPreset.fineliner)
        XCTAssertEqual(try JSONDecoder().decode(PenPreset.self, from: data).tipWidthMm, 0.3)
    }

    func testOutOfRangeSavedTipWidthIsClampedOnOpen() throws {
        let saved = #"{"name":"Odd","tipWidthMm":99}"#
        XCTAssertEqual(try JSONDecoder().decode(PenPreset.self, from: Data(saved.utf8)).tipWidthMm, 5)
    }

    func testColourNameIsTheNearestInkColour() {
        XCTAssertEqual(PenPreset.fineliner.colorName, "black")
        XCTAssertEqual(PenPreset.fountain.colorName, "blue")
        XCTAssertEqual(PenPreset.marker.colorName, "red")
        XCTAssertEqual(PenPreset(name: "P", colorHex: "#2E8B57").colorName, "green")
    }

    func testColourNameIsMissingForUnreadableColour() {
        XCTAssertNil(PenPreset(name: "P", colorHex: "teal-ish").colorName)
    }

    func testSummaryNamesPenTipAndColour() {
        XCTAssertEqual(PenPreset.fineliner.summary, "Fineliner 0.3 mm, black")
        XCTAssertEqual(PenPreset.marker.summary, "Marker 1 mm, red")
        XCTAssertEqual(PenPreset(name: "Gel", colorHex: "#1B3A6B", tipWidthMm: 0.25).summary, "Gel 0.25 mm, blue")
    }

    func testSummaryLeavesOutUnreadableColour() {
        XCTAssertEqual(PenPreset(name: "Mystery", colorHex: "??", tipWidthMm: 0.7).summary, "Mystery 0.7 mm")
    }

    func testQuickTipSizesAreTheCommonPenSizes() {
        XCTAssertEqual(PenPreset.tipSizes, [0.1, 0.2, 0.3, 0.5, 0.7, 1.0])
    }

    func testInkPaletteColoursAreDistinctAndReadable() {
        let hexes = PenPreset.inkPalette.map(\.hex)
        XCTAssertEqual(Set(hexes).count, hexes.count)
        XCTAssertGreaterThanOrEqual(hexes.count, 8)
        for ink in PenPreset.inkPalette {
            XCTAssertEqual(PenPreset(name: "P", colorHex: ink.hex).colorName, ink.name)
        }
    }
}
