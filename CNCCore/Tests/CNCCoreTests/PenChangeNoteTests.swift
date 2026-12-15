import XCTest
@testable import CNCCore

final class PenChangeNoteTests: XCTestCase {
    private func twoPenPage() -> PageDocument {
        var page = PageDocument(format: .placeCard, bedOriginX: 40, bedOriginY: 40)
        let first = page.defaultLayerID
        let second = page.addLayer(named: "Detail", pen: .fineliner)
        page.elements = [
            PageElement(name: "A", kind: .text("A", heightMm: 8), xMm: 5, yMm: 10, layerID: first),
            PageElement(name: "B", kind: .text("B", heightMm: 8), xMm: 30, yMm: 10, layerID: second),
        ]
        return page
    }

    func testChangeBetweenLayersNamesThePenToLoad() throws {
        let composed = try PageComposer.compose(twoPenPage(), profile: .ta4, optimize: false)
        let labels = composed.job.commands.compactMap { command -> String? in
            if case .penChange(let label) = command { return label }
            return nil
        }
        XCTAssertEqual(labels, ["Fineliner 0.3 mm, black"])
    }

    func testOptimizedJobStillNamesThePen() throws {
        let composed = try PageComposer.compose(twoPenPage(), profile: .ta4, optimize: true)
        XCTAssertEqual(PenChangeNote.labels(in: composed.gcode), ["Fineliner 0.3 mm, black"])
    }

    func testLabelsListOnePerPauseInOrder() {
        let gcode = """
        G0 X1 Y1
        ; PEN CHANGE: Marker 1 mm, red
        M0
        G1 X2 Y2 F900
        ; >>> PEN CHANGE: #00ff00 — click Resume when ready
        M0
        G1 X3 Y3
        M0
        """
        XCTAssertEqual(PenChangeNote.labels(in: gcode), ["Marker 1 mm, red", "#00ff00", nil])
    }

    func testCommentBelongsOnlyToThePauseRightAfterIt() {
        let gcode = "; PEN CHANGE: Marker 1 mm, red\nM0\nG1 X1\nM0\n"
        XCTAssertEqual(PenChangeNote.labels(in: gcode), ["Marker 1 mm, red", nil])
    }

    func testInstructionNamesThePen() {
        XCTAssertEqual(
            PenChangeNote.instruction(for: "Fineliner 0.3 mm, black"),
            "Load Fineliner 0.3 mm, black, then Resume"
        )
    }

    func testInstructionForAColourNamesTheColour() {
        XCTAssertEqual(PenChangeNote.instruction(for: "#ff0000"), "Load the red pen, then Resume")
        XCTAssertEqual(PenChangeNote.instruction(for: "#1b3a6b"), "Load the blue pen, then Resume")
    }

    func testInstructionForAPlainPauseDoesNotAskForAPen() {
        XCTAssertEqual(PenChangeNote.instruction(for: "Pause before Outline"), "Paused before Outline. Resume when ready")
    }

    func testInstructionWithoutALabelIsGeneric() {
        XCTAssertEqual(PenChangeNote.instruction(for: nil), "Change the pen, then Resume")
        XCTAssertEqual(PenChangeNote.instruction(for: "  "), "Change the pen, then Resume")
    }

    func testPenNameIsWhatToLoadOrNothingForAPlainPause() {
        XCTAssertEqual(PenChangeNote.penName(for: "Fineliner 0.3 mm, black"), "Fineliner 0.3 mm, black")
        XCTAssertEqual(PenChangeNote.penName(for: "#ff0000"), "the red pen")
        XCTAssertNil(PenChangeNote.penName(for: "Pause after Outline"))
        XCTAssertNil(PenChangeNote.penName(for: nil))
    }

    private func strokeCount(_ job: PlotJob) -> Int {
        job.commands.filter { if case .move = $0 { return true } else { return false } }.count
    }

    func testJobSplitsIntoOnePartPerPen() {
        let job = PlotJob(commands: [
            .move(PlotPoint(x: 0, y: 0)), .line(PlotPoint(x: 5, y: 0)),
            .penChange("Fineliner 0.3 mm, black"),
            .move(PlotPoint(x: 0, y: 5)), .line(PlotPoint(x: 5, y: 5)),
            .penChange("Pause after Detail"),
            .move(PlotPoint(x: 0, y: 9)), .line(PlotPoint(x: 5, y: 9)),
        ])
        let parts = job.partsByPen()
        XCTAssertEqual(parts.map(strokeCount), [1, 2], "a plain pause keeps the same pen")
    }

    func testJobWithoutPenChangesIsOnePart() {
        let job = PlotJob(commands: [.move(PlotPoint(x: 0, y: 0)), .line(PlotPoint(x: 5, y: 0))])
        XCTAssertEqual(job.partsByPen().count, 1)
        XCTAssertEqual(job.partsByPen().first, job)
    }

    func testTwoPenPageSplitsIntoTwoParts() throws {
        let composed = try PageComposer.compose(twoPenPage(), profile: .ta4, optimize: true)
        XCTAssertEqual(composed.job.partsByPen().count, 2)
    }
}
