import XCTest
@testable import CNCCore

/// Jobs read and streamed by GRBL's rules.
final class GCodeReadingTests: XCTestCase {
    // MARK: What is sent

    /// GRBL acts on `!`, `~`, `?` and every byte from 0x80 up as soon as they arrive,
    /// before it has looked for a comment.
    func testNothingGRBLActsOnAtOnceIsLeftInALine() {
        XCTAssertEqual(GCodeStreamer.sanitizeLine("G1 X10 (Done!) Y5 ; go → there"), "G1 X10 Y5")
        XCTAssertEqual(GCodeStreamer.sanitizeLine("(pen 2 — 0.5 × 0.3 mm?)"), "")
        XCTAssertEqual(GCodeStreamer.sanitizeLine("G0 X1 ~ Y2 !"), "G0 X1 Y2")
        XCTAssertEqual(GCodeStreamer.sanitizeLine("%"), "")
        XCTAssertEqual(GCodeStreamer.sanitizeLine("/G0 X1\r"), "G0 X1")
        XCTAssertEqual(GCodeStreamer.sanitizeLine("  g1   x1\ty2  "), "g1 x1 y2")
        for line in GCodeStreamer.normalize("G1 X1 (a) Y2 (b!) ; ~\n(→)\nG0 Z5 ; “up”") {
            XCTAssertTrue(line.utf8.allSatisfy { $0 < 0x80 && $0 != 0x21 && $0 != 0x7E && $0 != 0x3F }, line)
        }
    }

    func testThePlottersOwnJobsSurviveUnchanged() {
        let job = PlotJob(commands: [.move(PlotPoint(x: 1, y: 2)), .line(PlotPoint(x: 30.5, y: 40.25)), .penChange("Blue — 0.5 mm")])
        let text = SVGToGCode.gcode(from: job, profile: .ta4)
        let sent = GCodeStreamer.normalize(text)
        XCTAssertTrue(sent.contains("M0"))
        XCTAssertTrue(sent.contains("G0 X1.000 Y2.000"))
        XCTAssertFalse(sent.contains { $0.contains("PEN CHANGE") }, "the pen-change note is a comment and stays here")
        XCTAssertTrue(sent.allSatisfy { GCodeParser.lengthForController($0) <= GCodeParser.maxLineLength })
    }

    func testALineTooLongForGRBLIsShortenedOrRefused() {
        let spaced = "G1 " + (0..<30).map { _ in "X1" }.joined(separator: "   ")
        XCTAssertFalse(GCodeStreamer.sanitizeLine(spaced).contains(" "), "spaces are dropped before a line is given up on")

        let long = "G1 X" + String(repeating: "1", count: 90)
        let parse = GCodeParser.parse("G90\n\(long)")
        XCTAssertEqual(parse.blocking.count, 1)
        XCTAssertTrue(parse.blocking[0].contains("79"))

        // Loaded anyway, it ends the job instead of waiting for room that never comes.
        let streamer = GCodeStreamer()
        streamer.load(lines: ["G90", long, "G0 X1"])
        streamer.start()
        XCTAssertEqual(streamer.nextLineToSend(), "G90")
        XCTAssertNil(streamer.nextLineToSend())
        XCTAssertEqual(streamer.state, .fault("error:11"))
    }

    // MARK: What is checked

    func testEveryWordOnALineCounts() {
        let parse = GCodeParser.parse("""
        G21 G90 G1 X10 Y5 F1000
        G1X20Y30F500
        g0 x40 y1
        """)
        XCTAssertEqual(parse.bounds.maxX, 40)
        XCTAssertEqual(parse.bounds.maxY, 30)
        XCTAssertEqual(parse.segments.count, 3)
        XCTAssertTrue(parse.blocking.isEmpty)
    }

    func testAMoveWithNoMotionWordIsARapidAsInGRBL() {
        let parse = GCodeParser.parse("G90\nX50 Y60")
        XCTAssertEqual(parse.bounds.maxX, 50)
        XCTAssertEqual(parse.segments.first?.kind, .rapid)
    }

    func testRelativeMovesOnTheSameLineAsG91AreFollowed() {
        let parse = GCodeParser.parse("G90 G0 X10 Y10\nG91 G1 X5 Y-2 F500\nG90")
        XCTAssertEqual(parse.bounds.maxX, 15)
        XCTAssertEqual(parse.bounds.minY, 8)
        XCTAssertTrue(parse.usedRelative)
    }

    /// Each of these moves the job away from the coordinates the travel check used, or
    /// is refused by GRBL in the middle of a plot.
    func testLinesThatWouldDefeatTheTravelCheckBlockStart() {
        for line in ["G92 X0 Y0", "G10 L20 P1 X0 Y0", "G53 G0 X-5", "$H", "$20=0", "$J=G91 X5 F100",
                     "G28", "G55", "G38.2 Z-5 F10", "G1 X5 E0.4", "T1 M6", "G1 X", "M3 S1000"] {
            let parse = GCodeParser.parse("G90\n\(line)\nG0 X1 Y1")
            XCTAssertEqual(parse.blocking.count, 1, line)
            let report = JobPreflight.assess(gcode: "G90\n\(line)\nG0 X1 Y1", profile: .ta4)
            XCTAssertFalse(report.okToStart, line)
        }
        XCTAssertTrue(GCodeParser.parse("G17 G21 G90 G94 G54\nG0 X1 Y1\nM2").blocking.isEmpty)
    }

    func testAPauseAnywhereOnALineIsAPenChange() {
        XCTAssertTrue(GCodeParser.isPenChange("M0"))
        XCTAssertTrue(GCodeParser.isPenChange("G0 X5 M00"))
        XCTAssertFalse(GCodeParser.isPenChange("M30"))
        XCTAssertFalse(GCodeParser.isPenChange("G1 X0 Y0"))
        let parse = GCodeParser.parse("G90\nG0 X5 Y5 M0\nG0 X9 Y9")
        XCTAssertEqual(parse.penChangeCount, 1)
        XCTAssertEqual(parse.bounds.maxX, 9)
    }

    func testADwellAddsItsSecondsToTheEstimate() {
        let without = GCodeParser.parse("G90\nG1 X10 F600").estimatedSeconds
        let with = GCodeParser.parse("G90\nG1 X10 F600\nG4 P2.5").estimatedSeconds
        XCTAssertEqual(with - without, 2.5, accuracy: 0.001)
    }
}
