import XCTest
@testable import CNCCore

/// How a job is read before it is sent: from GRBL's state after a reset
/// (`GRBLClient.jobModalState`), which the plotter is put in before every job.
final class JobReadingTests: XCTestCase {
    func testDrawingBeforeAFeedRateIsSetBlocksTheJob() {
        let refused = GCodeParser.parse("G90\nG0 X1 Y1\nG1 X10 Y10")
        XCTAssertEqual(refused.blocking.count, 1)
        XCTAssertTrue(refused.blocking[0].contains("feed rate"), refused.blocking[0])

        for fine in ["G90\nG1 X10 Y10 F1200", "G90\nG1 F1200\nX10 Y10", "G90\nF900\nG1 X10", "G90\nG0 X10 Y10"] {
            XCTAssertTrue(GCodeParser.parse(fine).blocking.isEmpty, fine)
        }
    }

    func testTheHighestNamedPenHeightIsFound() {
        XCTAssertEqual(GCodeParser.parse("G90\nG0 Z5\nG1 Z0 F1500\nG0 Z7.5\nG0 Z5").highestCommandedZ, 7.5)
        XCTAssertEqual(GCodeParser.parse("G20\nG90\nG0 Z0.2").highestCommandedZ ?? 0, 5.08, accuracy: 0.001)
        XCTAssertNil(GCodeParser.parse("G90\nG0 X5 Y5").highestCommandedZ)
        XCTAssertNil(GCodeParser.parse("G91\nG0 Z5").highestCommandedZ, "a relative lift names no height")
        XCTAssertEqual(GCodeParser.parse("G90\nG0 Z5\nG1 Z0.4 F1500\nG0 Z7.5").commandedPenHeights, 0.4...7.5)
        XCTAssertEqual(GCodeParser.parse("G90\nG0 Z5\nG0 X5").commandedPenHeights, 5...5)
        XCTAssertNil(GCodeParser.parse("G90\nG0 X5 Y5").commandedPenHeights)
    }

    func testAJobThatBeginsWithRelativeMovesIsReadFromWhereTheHeadIs() {
        let job = "G91\nG0 X10 Y5\nG1 X5 F1000"
        let blind = GCodeParser.parse(job)
        XCTAssertTrue(blind.dependsOnStartPosition)

        let placed = GCodeParser.parse(job, start: SIMD3(100, 50, 0))
        XCTAssertEqual(placed.bounds.maxX, 115)
        XCTAssertEqual(placed.bounds.maxY, 55)

        XCTAssertFalse(GCodeParser.parse("G90\nG0 X10 Y10\nG91\nG1 X5 F1000").dependsOnStartPosition)
        XCTAssertTrue(GCodeParser.parse("G90\nG0 X10\nG91\nG1 Y5 F1000").dependsOnStartPosition, "Y was never placed")
    }

    func testPreflightReadsARelativeJobFromTheLiveHeadPosition() {
        var profile = MachineProfile.ta4
        profile.homingDirInvertMask = 3
        profile.homingForcesOrigin = true
        let job = "G91\nG0 X10 Y5\nG1 X5 F1000"

        let offline = JobPreflight.assess(gcode: job, profile: profile, workZeroKnown: true)
        XCTAssertFalse(offline.okToStart)
        XCTAssertTrue(offline.issues.contains { $0.severity == .error && $0.scope == .machine && $0.message.contains("relative") })

        var status = GRBLStatus()
        status.state = "Idle"
        status.mpos = SIMD3(profile.travelX - 8, 50, 0)
        status.wpos = status.mpos
        status.sawMPos = true
        status.sawWCO = true
        let live = JobPreflight.assess(gcode: job, profile: profile, workZeroKnown: true, status: status)
        XCTAssertFalse(live.okToStart, "from 8 mm short of the end, 15 mm more leaves the bed")
        XCTAssertTrue(live.issues.contains { $0.severity == .error && $0.message.contains("exceed bed") })

        status.mpos = SIMD3(100, 50, 0)
        status.wpos = status.mpos
        let inside = JobPreflight.assess(gcode: job, profile: profile, workZeroKnown: true, status: status)
        XCTAssertTrue(inside.okToStart, inside.issues.map(\.message).joined(separator: " | "))
    }
}
