import XCTest
@testable import CNCCore

/// A plot loses its link part-way, the plotter is reached again, and the job goes on.
final class JobResumeTests: XCTestCase {
    private static let address = PlotterEndpoint.scheme + "fake:23"

    private static let job = [
        "G21", "G90", "G0 Z5",
        "G0 X10 Y10", "G1 Z0 F1000", "G1 X20 Y10 F1500", "G1 X20 Y20 F1500", "G0 Z5",
        "G0 X40 Y40", "G1 Z0 F1000", "G1 X50 Y40 F1500", "G1 X50 Y50 F1500", "G1 X40 Y50 F1500", "G0 Z5",
        "G0 X0 Y0",
    ]

    private func makeRunner(_ grbl: SimulatedPlotter, job: [String] = JobResumeTests.job)
        throws -> (JobRunner, CommandCoordinator, GRBLClient) {
        let client = GRBLClient(transport: grbl)
        try client.connect(path: Self.address, baudRate: 115_200)
        let coordinator = CommandCoordinator(client: client)
        let runner = JobRunner()
        runner.attach(coordinator: coordinator, client: client)
        runner.loadGCode(job.joined(separator: "\n"))
        return (runner, coordinator, client)
    }

    private func keep(_ coordinator: CommandCoordinator) { withExtendedLifetime(coordinator) {} }

    private func waitUntil(_ timeout: TimeInterval, _ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTFail("timed out waiting until \(what)")
    }

    /// Lets the job run until `lines` have been confirmed, then cuts the link.
    private func dropLink(
        _ grbl: SimulatedPlotter, _ runner: JobRunner, _ client: GRBLClient, afterConfirming lines: Int
    ) {
        waitUntil(6, "\(lines) lines are confirmed") { runner.streamer.ackedCount >= lines }
        grbl.dropLink()
        // A stream with its window full is only waiting, so it is the reader that notices.
        waitUntil(3, "the drop is noticed") {
            if case .fault = runner.streamer.state { return true }
            if case .fault = client.connectionState { return true }
            return false
        }
    }

    // MARK: Reaching the plotter again

    func testAGentleReconnectSendsNoReset() throws {
        let grbl = SimulatedPlotter()
        let client = GRBLClient(transport: grbl)
        try client.connect(path: Self.address, baudRate: 115_200, reset: false)
        defer { client.disconnect() }
        XCTAssertFalse(grbl.realtimeCommands.contains(GRBLRealtime.softReset))
        XCTAssertEqual(client.connectionState, .connected)
    }

    func testAResetOnReconnectIsWhatLosesAMovingPlottersPosition() throws {
        // The reason for the gentle reconnect: the ordinary one resets, and a reset
        // during a move ends in ALARM:3 with the position gone.
        let grbl = SimulatedPlotter()
        grbl.plannerBlocks = 2
        grbl.moveSeconds = 1.0
        let (runner, coordinator, client) = try makeRunner(grbl)
        defer { keep(coordinator) }
        try runner.start()
        dropLink(grbl, runner, client, afterConfirming: 5)
        runner.abandonKeepingProgress()
        client.disconnect()

        try client.connect(path: Self.address, baudRate: 115_200)
        defer { client.disconnect() }
        XCTAssertEqual(grbl.alarmCount, 1)
    }

    func testAGentleReconnectLeavesAMovingPlotterToFinish() throws {
        let grbl = SimulatedPlotter()
        grbl.plannerBlocks = 2
        grbl.moveSeconds = 0.3
        let (runner, coordinator, client) = try makeRunner(grbl)
        defer { keep(coordinator) }
        try runner.start()
        dropLink(grbl, runner, client, afterConfirming: 5)
        let sent = runner.streamer.index
        runner.abandonKeepingProgress()
        client.disconnect()

        try client.connect(path: Self.address, baudRate: 115_200, reset: false)
        defer { client.disconnect() }
        waitUntil(6, "the plotter has run what it was sent") { grbl.catchUp(); return grbl.isAtRest }
        XCTAssertEqual(grbl.alarmCount, 0)

        let parse = GCodeParser.parse(Self.job.joined(separator: "\n"))
        let point = try XCTUnwrap(PlotResumePoint.find(
            in: parse, confirmedLines: runner.streamer.ackedCount, sentLines: sent
        ))
        let at = grbl.machinePosition
        XCTAssertTrue(point.isStopPosition(x: at.x, y: at.y), "stopped at \(at), expected one of \(point.stopCandidates)")
    }

    // MARK: Going on

    func testAResumedJobRaisesThePenThenSendsOnlyTheRestOfTheJob() throws {
        let grbl = SimulatedPlotter()
        grbl.plannerBlocks = 2
        grbl.moveSeconds = 0.05
        let (runner, coordinator, client) = try makeRunner(grbl)
        defer { keep(coordinator) }
        try runner.start()
        dropLink(grbl, runner, client, afterConfirming: 11)
        let confirmed = runner.streamer.ackedCount
        let sent = runner.streamer.index
        runner.abandonKeepingProgress()
        client.disconnect()

        try client.connect(path: Self.address, baudRate: 115_200, reset: false)
        defer { client.disconnect() }
        let point = try XCTUnwrap(PlotResumePoint.find(
            in: GCodeParser.parse(Self.job.joined(separator: "\n")), confirmedLines: confirmed, sentLines: sent
        ))
        XCTAssertEqual(point.lineIndex, 8)
        let before = grbl.lines.count

        try runner.start(from: point.lineIndex)
        waitUntil(6, "the job finishes") { runner.streamer.state == .completed }

        let after = Array(grbl.lines.dropFirst(before))
        let firstTravel = try XCTUnwrap(after.firstIndex(of: "G0 X40 Y40"))
        XCTAssertEqual(Array(after[firstTravel...]), Array(Self.job[8...]))
        XCTAssertTrue(after[..<firstTravel].contains(GRBLClient.jobModalState))
        XCTAssertTrue(after[..<firstTravel].contains { $0.hasPrefix("$J=") && $0.contains("Z") },
                      "the pen is raised before the head travels: \(after[..<firstTravel])")
        XCTAssertFalse(after.contains("G0 X10 Y10"), "the finished stroke is not drawn again")
        XCTAssertEqual(grbl.machinePosition.x, 0, accuracy: 0.001)
        XCTAssertEqual(grbl.machinePosition.y, 0, accuracy: 0.001)
    }

    func testAPlotterLeftPausedIsLetGoBeforeTheJobGoesOn() throws {
        // The link dropped while the plotter was holding at a pen change.
        let job = [
            "G21", "G90", "G0 Z5", "G0 X10 Y10", "G1 Z0 F1000", "G1 X20 Y10 F1500", "G0 Z5",
            "M0",
            "G0 X40 Y40", "G1 Z0 F1000", "G1 X50 Y40 F1500", "G0 Z5",
        ]
        let grbl = SimulatedPlotter()
        grbl.plannerBlocks = 2
        grbl.moveSeconds = 0.05
        let (runner, coordinator, client) = try makeRunner(grbl, job: job)
        defer { keep(coordinator) }
        try runner.start()
        waitUntil(6, "the plotter waits for a pen") { runner.streamer.state == .waitingForPenChange }
        let confirmed = runner.streamer.ackedCount
        let sent = runner.streamer.index
        grbl.dropLink()
        runner.abandonKeepingProgress()
        client.disconnect()

        try client.connect(path: Self.address, baudRate: 115_200, reset: false)
        defer { client.disconnect() }
        let point = try XCTUnwrap(PlotResumePoint.find(
            in: GCodeParser.parse(job.joined(separator: "\n")), confirmedLines: confirmed, sentLines: sent
        ))
        XCTAssertTrue(point.isPause)
        let before = grbl.lines.count

        try runner.start(from: point.lineIndex)
        waitUntil(6, "the pen change is asked for again") { runner.streamer.state == .waitingForPenChange }
        XCTAssertEqual(grbl.machinePosition.x, 20, accuracy: 0.001, "nothing is drawn before Continue")
        runner.resume()
        waitUntil(6, "the job finishes") { runner.streamer.state == .completed }
        XCTAssertEqual(grbl.machinePosition.x, 50, accuracy: 0.001)
        XCTAssertEqual(grbl.alarmCount, 0)
        let after = Array(grbl.lines.dropFirst(before))
        XCTAssertFalse(after.contains("G0 X10 Y10"), "the stroke drawn with the first pen is not drawn again")
        XCTAssertEqual(after.filter { $0 == "M0" }.count, 1)
        XCTAssertEqual(grbl.realtimeCommands.filter { $0 == GRBLRealtime.softReset }.count, 1,
                       "only the first connection resets the plotter")
    }

    // MARK: A plotter that was switched off

    func testAPlotterThatRestartedIsNotWhereThePlotStopped() throws {
        // This job parks away from zero: a restarted plotter reports zero, which is also
        // where the ordinary job ends.
        let job = Array(Self.job.dropLast()) + ["G0 X5 Y5"]
        let grbl = SimulatedPlotter()
        grbl.plannerBlocks = 2
        grbl.moveSeconds = 0.05
        let (runner, coordinator, client) = try makeRunner(grbl, job: job)
        defer { keep(coordinator) }
        try runner.start()
        dropLink(grbl, runner, client, afterConfirming: 11)
        let confirmed = runner.streamer.ackedCount
        let sent = runner.streamer.index
        runner.abandonKeepingProgress()
        client.disconnect()
        grbl.powerCycle()

        try client.connect(path: Self.address, baudRate: 115_200, reset: false)
        defer { client.disconnect() }
        let point = try XCTUnwrap(PlotResumePoint.find(
            in: GCodeParser.parse(job.joined(separator: "\n")), confirmedLines: confirmed, sentLines: sent
        ))
        let at = grbl.machinePosition
        XCTAssertFalse(point.isStopPosition(x: at.x, y: at.y))
        XCTAssertThrowsError(try runner.start(from: point.lineIndex), "a locked plotter takes no job") {
            XCTAssertTrue("\($0.localizedDescription)".contains("locked"), "\($0.localizedDescription)")
        }
    }
}
