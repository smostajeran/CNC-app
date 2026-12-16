import XCTest
@testable import CNCCore

final class PenChangeAlertTests: XCTestCase {
    func testANamedPenIsAskedFor() {
        let alert = PenChangeAlert.make(for: "Fineliner 0.3 mm, blue")
        XCTAssertEqual(alert.title, "Swap the pen")
        XCTAssertEqual(alert.body, "Load Fineliner 0.3 mm, blue, then tap Continue.")
    }

    func testAColourFromAnImportedDrawingIsNamed() {
        let alert = PenChangeAlert.make(for: "#ff0000")
        XCTAssertEqual(alert.title, "Swap the pen")
        XCTAssertEqual(alert.body, "Load the red pen, then tap Continue.")
    }

    func testAPauseWithNoLabelStillAsksForThePen() {
        for label in [nil, "", "   "] as [String?] {
            let alert = PenChangeAlert.make(for: label)
            XCTAssertEqual(alert.title, "Swap the pen")
            XCTAssertEqual(alert.body, "Change the pen, then tap Continue.")
        }
    }

    func testAPlainPauseDoesNotAskForAPen() {
        let alert = PenChangeAlert.make(for: "Pause before Outline")
        XCTAssertEqual(alert.title, "Plot paused")
        XCTAssertEqual(alert.body, "Paused before Outline. Tap Continue when ready.")
    }

    func testTheLabelIsReadAsTheJobWritesIt() throws {
        // The comment the composer writes before the pause, and the pause itself.
        let gcode = "G0 Z5\n; PEN CHANGE: Brush pen, green — click Resume\nM0\nG0 X1\n"
        let label = try XCTUnwrap(PenChangeNote.labels(in: gcode).first)
        XCTAssertEqual(PenChangeAlert.make(for: label).body, "Load Brush pen, green, then tap Continue.")
    }

    func testAJobSaysWhetherItWillStopForSomeone() {
        XCTAssertTrue(PenChangeAlert.isNeeded(for: "G0 Z5\n; PEN CHANGE: Blue\nM0\nG0 X1\n"))
        XCTAssertFalse(PenChangeAlert.isNeeded(for: "G0 Z5\nG1 X10 F1500\nG0 Z5\n"))
    }
}
