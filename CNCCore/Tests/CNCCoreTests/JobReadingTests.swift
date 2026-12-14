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

    func testRelativeFrameReturnsToThePositionUsedToCheckTheDrawing() throws {
        var profile = MachineProfile.ta4
        profile.homingDirInvertMask = 3
        profile.homingForcesOrigin = true
        let paper = PlotBounds(minX: 0, minY: 0, maxX: 100, maxY: 50)
        let job = "G90 G0 Z5\nG91 G0 X60 Y10\nG90 G1 Z0 F500\nG91 G1 X30 Y10\nG90 G0 Z5"
        let plotter = SimulatedPlotter()
        plotter.homingForcesOrigin = true
        plotter.set("$23", 3)
        plotter.moveSeconds = 0.05
        let client = GRBLClient(transport: plotter)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        defer { client.disconnect() }
        let coordinator = CommandCoordinator(client: client)
        let runner = JobRunner()
        runner.attach(coordinator: coordinator, client: client)
        defer { withExtendedLifetime(coordinator) {} }

        func stream(_ code: String) throws {
            runner.loadGCode(code)
            try runner.start()
            let deadline = Date().addingTimeInterval(5)
            while runner.streamer.state != .completed, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            XCTAssertEqual(runner.streamer.state, .completed)
        }

        let start = try client.readSwitchStatus()
        let framed = JobPreflight.assess(gcode: job, profile: profile, status: start, paperBounds: paper)
        XCTAssertTrue(framed.okToStart)
        let outline = try XCTUnwrap(framed.parse.plotJob.drawBounds)
        XCTAssertEqual(outline, PlotBounds(minX: 60, minY: 10, maxX: 90, maxY: 20))

        let startXY = PlotPoint(x: start.wpos.x, y: start.wpos.y)
        try stream(JobPreflight.frameGCode(bounds: outline, profile: profile, returnTo: startXY))
        let afterFrame = try client.readSwitchStatus()
        XCTAssertEqual(afterFrame.wpos.x, startXY.x)
        XCTAssertEqual(afterFrame.wpos.y, startXY.y)
        let checked = JobPreflight.assess(gcode: job, profile: profile, status: afterFrame, paperBounds: paper)
        XCTAssertTrue(checked.okToStart)
        XCTAssertEqual(checked.parse.plotJob.drawBounds, outline)
        try stream(job)
        XCTAssertEqual(plotter.machinePosition.x, outline.maxX)
        XCTAssertEqual(plotter.machinePosition.y, outline.maxY)

        var displaced = afterFrame
        displaced.wpos.x = outline.minX
        displaced.mpos.x = outline.minX
        let outside = JobPreflight.assess(gcode: job, profile: profile, status: displaced, paperBounds: paper)
        XCTAssertFalse(outside.okToStart)
        XCTAssertTrue(outside.issues.contains { $0.severity == .error && $0.message.contains("selected paper") })
    }

    func testPreflightRefusesLeadingRelativeZBeforePreparationCanChangeItsStartHeight() {
        let job = "G91 G0 Z1\nG90 G0 X10 Y10 Z5"
        let report = JobPreflight.assess(gcode: job, profile: .ta4)
        XCTAssertTrue(report.parse.dependsOnStartZ)
        XCTAssertFalse(report.okToStart)
        XCTAssertTrue(report.issues.contains { $0.severity == .error && $0.message.contains("absolute pen height") })
    }

    func testProgramEndAllowsCommentsButBlocksFurtherCommands() {
        for end in ["M2", "m030"] {
            let program = "G90 G0 X30 Y10 Z5\nG91 G1 X10 F500\n\(end)"
            let terminated = JobPreflight.assess(gcode: program + "\n; footer\n(footer)\n%", profile: .ta4)
            XCTAssertTrue(terminated.okToStart)
            XCTAssertFalse(terminated.parse.hasCommandsAfterProgramEnd)

            let trailing = JobPreflight.assess(gcode: program + "\n; next program\nG1 X-5 F500", profile: .ta4)
            XCTAssertFalse(trailing.okToStart)
            XCTAssertTrue(trailing.parse.hasCommandsAfterProgramEnd)
            XCTAssertEqual(trailing.parse.segments.last?.x, 40)
        }
    }
}
