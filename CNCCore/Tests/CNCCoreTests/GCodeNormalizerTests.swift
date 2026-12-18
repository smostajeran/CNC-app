import XCTest
@testable import CNCCore

final class GCodeNormalizerTests: XCTestCase {
    func testMapsServoPenCommands() {
        let input = """
        G0 X0 Y0
        M3 S90
        G1 X10
        M5
        SM03 S40
        M30
        """
        let result = GCodeNormalizer.normalizePenCommands(input, profile: .ta4)
        XCTAssertEqual(result.substitutions, 3)
        XCTAssertTrue(result.text.contains("G1 Z"))
        XCTAssertTrue(result.text.contains("G0 Z"))
        XCTAssertTrue(result.text.contains("M30"))
        XCTAssertFalse(result.text.uppercased().contains("\nM3 "))
        XCTAssertFalse(result.text.uppercased().contains("SM03"))
    }

    func testCompoundPenCommandsKeepBothTravelAndDrawingMoves() {
        let input = """
        G90
        G0 X10 Y5
        M3 S90 G1 X30 Y10 F500
        G1 X40 Y20
        g00x15y15m05
        """
        let result = GCodeNormalizer.normalizePenCommands(input, profile: .ta4)
        let parsed = GCodeParser.parse(result.text)

        XCTAssertEqual(result.substitutions, 2)
        XCTAssertTrue(parsed.blocking.isEmpty)
        XCTAssertEqual(parsed.plotJob.commands, [
            .move(PlotPoint(x: 10, y: 5)),
            .line(PlotPoint(x: 30, y: 10)),
            .line(PlotPoint(x: 40, y: 20)),
            .move(PlotPoint(x: 15, y: 15)),
        ])
        XCTAssertEqual(parsed.segments.first { $0.x == 30 && $0.y == 10 }?.feed, 500)
        XCTAssertEqual(parsed.segments.first { $0.x == 40 && $0.y == 20 }?.feed, 500)
    }

    func testCompoundPenCommandPreservesAnInheritedFeed() {
        let input = "F420\nG0 X10 Y5\nN12M03G1X30Y10S90"
        let result = GCodeNormalizer.normalizePenCommands(input, profile: .ta4)
        let parsed = GCodeParser.parse(result.text)

        XCTAssertEqual(result.substitutions, 1)
        XCTAssertTrue(parsed.blocking.isEmpty)
        // The pen lands slowly, then the drawing feed is put back for moves that name none.
        XCTAssertEqual(parsed.segments.first { $0.kind == .feed }?.feed, MachineProfile.landingFeed)
        XCTAssertTrue(result.text.contains("G1 Z0.000 F300.000\nG1 Z0.000 F1500.000"), result.text)
        XCTAssertEqual(parsed.segments.last?.feed, 420)
    }

    func testAmbiguousPenCommandsArePreservedForPreflightToReject() {
        for input in [
            "M3 G1 X30 Z0 F500",
            "M3 X30 Y10 F500",
            "M3 G0 X30 Y10",
            "M3 M5 G1 X30 F500",
            "M3 G1 X30",
            "M3 G1 X30 F0",
            "G91\nM3 G1 X30 F500",
            "G20\nM5 G0 X30",
            "G93\nM3 G1 X30 F500",
        ] {
            let result = GCodeNormalizer.normalizePenCommands(input, profile: .ta4)
            XCTAssertEqual(result.substitutions, 0, input)
            XCTAssertEqual(result.text, input, input)
            XCTAssertFalse(GCodeParser.parse(result.text).blocking.isEmpty, input)
        }
    }
}
