import XCTest
@testable import CNCCore

/// What is done to the plotter before the first line of a job is sent.
final class JobPreparationTests: XCTestCase {
    private func makeRunner(_ grbl: SimulatedPlotter, job: [String]) throws -> (JobRunner, CommandCoordinator, GRBLClient) {
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        let coordinator = CommandCoordinator(client: client)
        let runner = JobRunner()
        runner.attach(coordinator: coordinator, client: client)
        runner.loadGCode(job.joined(separator: "\n"))
        return (runner, coordinator, client)
    }

    /// The runner holds its coordinator weakly, as the app model owns both.
    private func keep(_ coordinator: CommandCoordinator) { withExtendedLifetime(coordinator) {} }

    private func waitUntil(_ timeout: TimeInterval, _ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTFail("timed out waiting until \(what)")
    }

    private func status(_ client: GRBLClient) throws -> GRBLStatus {
        let heard = expectation(description: "status report")
        heard.assertForOverFulfill = false
        var status: GRBLStatus?
        client.onStatus = { report in
            status = report
            heard.fulfill()
        }
        try client.requestStatus()
        wait(for: [heard], timeout: 2)
        client.onStatus = nil
        return try XCTUnwrap(status)
    }

    // MARK: Modal state

    /// A job that names neither G90 nor G91 is read as absolute. The plotter must read
    /// it the same way, whatever an earlier command left it in.
    func testAJobWithoutADistanceModeRunsAsItWasChecked() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        let job = ["G0 X-10", "G0 X-10 Y-4"]
        let (runner, coordinator, client) = try makeRunner(grbl, job: job)
        defer { client.disconnect() }
        defer { keep(coordinator) }
        try client.sendManualLine("G91")
        Thread.sleep(forTimeInterval: 0.2)

        let checked = GCodeParser.parse(job.joined(separator: "\n")).bounds
        try runner.start()
        waitUntil(4, "the job finishes") { runner.streamer.state == .completed }

        XCTAssertEqual(grbl.machinePosition.x, -10, "relative mode left over from the console would give -20")
        XCTAssertEqual(grbl.machinePosition.x, checked.minX)
        XCTAssertEqual(grbl.lines.dropFirst().first, GRBLClient.jobModalState)
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("error:") })
    }

    /// GRBL makes no move for a motion word without an axis word, and so checks no
    /// travel: the modal line is safe to send wherever the pen is. After a program end
    /// (`M2`) GRBL's motion mode is `G1`, which the modal line also puts right.
    func testTheModalLineMovesNothingAndUndoesAProgramEnd() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        defer { client.disconnect() }
        try client.liftPen(.ta4)
        _ = try client.writeSettings([(key: "$22", value: 1), (key: "$20", value: 1)])

        // The pen is above what the soft limits allow; a line that named Z would alarm.
        try client.sendManualLine("M2")
        try client.prepareForJob(penHeights: nil, liftFeed: 3_000)
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("ALARM") })

        // G0 again: a move without a feed rate is accepted.
        _ = try client.writeSettings([(key: "$20", value: 0)])
        try client.sendManualLine("X-5")
        waitUntil(2, "the move is made") { grbl.machinePosition.x == -5 }
        XCTAssertFalse(client.consoleLines.contains("error:22"))
    }

    func testTheModalStateLineIsOneGRBLAccepts() {
        // One word from each modal group, and short enough for GRBL's line buffer.
        let words = GRBLClient.jobModalState.split(separator: " ").map(String.init)
        XCTAssertEqual(words, ["G0", "G54", "G17", "G21", "G90", "G94"])
        XCTAssertLessThanOrEqual(GCodeParser.lengthForController(GRBLClient.jobModalState), GCodeParser.maxLineLength)
        let read = GCodeParser.parse(GRBLClient.jobModalState)
        XCTAssertTrue(read.blocking.isEmpty)
        XCTAssertTrue(read.unsupported.isEmpty)
    }

    /// GRBL refuses G-code while it jogs (`error:9`): a job started during a jog would
    /// lose its first lines.
    func testAJobStartedDuringAJogWaitsForTheJogToEnd() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.4
        let (runner, coordinator, client) = try makeRunner(grbl, job: ["G21", "G90", "G0 X-5"])
        defer { client.disconnect() }
        defer { keep(coordinator) }

        try client.jog(dx: -20, dy: 0, feed: 2_000, machine: .ta4)
        try runner.start()
        waitUntil(4, "the job finishes") { runner.streamer.state == .completed }

        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("error:") })
        XCTAssertEqual(grbl.machinePosition.x, -5)
    }

    func testAJobIsNotStartedWhileThePlotterKeepsMovingOrIsLocked() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 5
        let (runner, coordinator, client) = try makeRunner(grbl, job: ["G21", "G90", "G0 X-5"])
        defer { client.disconnect() }
        defer { keep(coordinator) }

        try client.jog(dx: -20, dy: 0, feed: 2_000, machine: .ta4)
        XCTAssertThrowsError(try client.prepareForJob(penHeights: nil, liftFeed: 3_000, timeout: 0.4)) { error in
            XCTAssertTrue(error.localizedDescription.contains("still moving"), error.localizedDescription)
        }
        try client.softReset()
        Thread.sleep(forTimeInterval: 0.3)

        // The reset during the jog left the plotter in Alarm.
        XCTAssertThrowsError(try runner.start()) { error in
            XCTAssertTrue(error.localizedDescription.contains("locked"), error.localizedDescription)
        }
        XCTAssertNil(coordinator.busyReason)
        XCTAssertFalse(grbl.lines.contains("G0 X-5"))
    }

    // MARK: Pen lift and soft limits

    /// GRBL's soft limits cover Z. On a stock build nothing above machine zero is
    /// allowed, and Z is where the pen was when the plotter was switched on.
    func testAPenLiftTheSoftLimitsForbidStopsTheJobBeforeItStarts() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$20", 1)
        let (runner, coordinator, client) = try makeRunner(grbl, job: [
            "G21", "G90", "G0 Z5", "G0 X-10 Y-10", "G1 Z0 F1500", "G1 X-20 F1500", "G0 Z5",
        ])
        defer { client.disconnect() }
        defer { keep(coordinator) }

        XCTAssertThrowsError(try runner.start()) { error in
            XCTAssertEqual(error as? GRBLClientError, .penLiftRefused(height: 5))
        }

        XCTAssertNil(coordinator.busyReason)
        XCTAssertEqual(try status(client).state, "Idle", "refused as a jog, so no alarm")
        XCTAssertEqual(grbl.machinePosition, SIMD3(0, 0, 0))
        XCTAssertFalse(grbl.lines.contains("G0 Z5"), "no line of the job was sent")
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("ALARM") })
    }

    /// The same lift sent as the job's own line locks the plotter: this is what the
    /// check before the job avoids.
    func testTheSameLiftInsideAJobWouldLockThePlotter() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$20", 1)
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        defer { client.disconnect() }

        try client.sendLine("G0 Z5")
        waitUntil(2, "the alarm is raised") { client.consoleLines.contains("ALARM:2") }
    }

    func testAnAllowedPenLiftIsMadeBeforeTheJob() throws {
        for forcesOrigin in [false, true] {
            let grbl = SimulatedPlotter()
            grbl.moveSeconds = 0.05
            if forcesOrigin {
                // Home is machine zero and every axis counts up from it: Z 5 is allowed.
                grbl.homingForcesOrigin = true
                grbl.set("$23", 7)
                grbl.set("$20", 1)
            }
            let job = ["G21", "G90", "G0 Z5", "G0 X10 Y10", "G1 Z0 F1500", "G1 X20 F1500", "G0 Z6.5"]
            let (runner, coordinator, client) = try makeRunner(grbl, job: job)
            defer { client.disconnect() }
            defer { keep(coordinator) }

            try runner.start()
            XCTAssertEqual(grbl.machinePosition.z, 6.5, "raised to the highest point the job reaches")
            waitUntil(4, "the job finishes") { runner.streamer.state == .completed }

            XCTAssertEqual(grbl.lines.prefix(3), [GRBLClient.jobModalState, "$J=G90 G21 Z6.500 F3000.000", "G21"])
            XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("error:") || $0.hasPrefix("ALARM") })
        }
    }

    /// A job that names one height only never lifts the pen, and that height may be the
    /// one it draws at. Lowering the pen to it before the job would draw the first travel.
    func testThePenIsNotLoweredToTheOnlyHeightAJobNames() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        let (runner, coordinator, client) = try makeRunner(grbl, job: ["G21", "G90", "G0 X-10 Y-10", "G1 Z0 F1500", "G1 X-20"])
        defer { client.disconnect() }
        defer { keep(coordinator) }
        try client.liftPen(.ta4)

        try runner.start()
        waitUntil(4, "the job finishes") { runner.streamer.state == .completed }
        XCTAssertEqual(grbl.lines.filter { $0.hasPrefix("$J=") }, ["$J=G90 G21 Z5.000 F2000.000"], "only the lift made by hand")
        XCTAssertEqual(
            grbl.lines.drop { $0 != GRBLClient.jobModalState }.prefix(3),
            [GRBLClient.jobModalState, "G21", "G90"],
            "the job follows the modal line directly"
        )
    }

    /// A frame pass names one height too, the raised one, and the pen has to get there.
    func testThePenIsRaisedToTheOnlyHeightAJobNames() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        let (runner, coordinator, client) = try makeRunner(grbl, job: ["G21", "G90", "G0 Z5", "G0 X-10 Y-10", "G0 X-20"])
        defer { client.disconnect() }
        defer { keep(coordinator) }

        try runner.start()
        XCTAssertEqual(grbl.machinePosition.z, 5)
        waitUntil(4, "the job finishes") { runner.streamer.state == .completed }
        XCTAssertTrue(grbl.lines.contains("$J=G90 G21 Z5.000 F3000.000"))
    }

    /// A pen already at the job's highest point is still tested: the jog goes nowhere,
    /// and GRBL checks where it points all the same.
    func testAPenAlreadyRaisedIsStillCheckedAgainstTheSoftLimits() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        let (runner, coordinator, client) = try makeRunner(grbl, job: ["G21", "G90", "G0 Z5", "G0 X-10 Y-10", "G1 Z0 F1500", "G0 Z5"])
        defer { client.disconnect() }
        defer { keep(coordinator) }
        try client.liftPen(.ta4)
        _ = try coordinator.writeSettings([(key: "$22", value: 1), (key: "$20", value: 1)])

        XCTAssertThrowsError(try runner.start()) { error in
            XCTAssertEqual(error as? GRBLClientError, .penLiftRefused(height: 5))
        }
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("ALARM") })
        XCTAssertFalse(grbl.lines.contains("G0 Z5"))
    }

    func testAJobWithoutPenMovesIsNotGivenOne() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        let (runner, coordinator, client) = try makeRunner(grbl, job: ["G21", "G90", "G0 X-5"])
        defer { client.disconnect() }
        defer { keep(coordinator) }

        try runner.start()
        waitUntil(4, "the job finishes") { runner.streamer.state == .completed }
        XCTAssertFalse(grbl.lines.contains { $0.hasPrefix("$J=") })
    }

    /// The whole course on a homed stock build: soft limits on stop the job before it
    /// starts, and with them off the same job, which names neither G90 nor G91, runs in
    /// absolute positions although the console left the plotter in G91.
    func testAHomedStockPlotterPlotsOnceItsSoftLimitsAreOff() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        grbl.homingSeconds = 0.05
        grbl.set("$23", 3)
        let job = ["G0 Z5", "G0 X20 Y20", "G1 Z0 F1500", "G1 X30 Y20", "G0 Z5"]
        let (runner, coordinator, client) = try makeRunner(grbl, job: job)
        defer { client.disconnect() }
        defer { keep(coordinator) }

        try coordinator.homeXY(machine: .ta4)
        _ = try coordinator.setWorkZero()
        try coordinator.penDown(.ta4)
        _ = try coordinator.writeSettings([(key: "$22", value: 1), (key: "$20", value: 1)])

        XCTAssertThrowsError(try runner.start()) { error in
            XCTAssertEqual(error as? GRBLClientError, .penLiftRefused(height: 5))
        }
        XCTAssertNil(coordinator.busyReason)
        XCTAssertFalse(grbl.lines.contains("G0 X20 Y20"))

        _ = try coordinator.writeSettings([(key: "$20", value: 0)])
        try coordinator.sendManualLine("G91")
        runner.loadGCode(job.joined(separator: "\n"))
        try runner.start()
        waitUntil(6, "the job finishes") { runner.streamer.state == .completed }

        let end = grbl.machinePosition - grbl.workOffset
        XCTAssertEqual(end.x, 30, accuracy: 0.001)
        XCTAssertEqual(end.y, 20, accuracy: 0.001)
        XCTAssertEqual(end.z, 5)
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("ALARM") })
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("error:") && $0 != "error:15" })
    }

    /// A pen lift made by hand is a jog, so a height the soft limits forbid is refused
    /// without locking the plotter.
    func testAManualPenLiftBeyondTheSoftLimitsIsRefusedWithoutAnAlarm() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$20", 1)
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        defer { client.disconnect() }
        let reported = expectation(description: "refusal reported")
        var refusal: (sent: String?, reply: String)?
        client.onCommandRejected = { sent, reply in
            refusal = (sent, reply)
            reported.fulfill()
        }

        try client.penUp(.ta4)
        wait(for: [reported], timeout: 2)

        XCTAssertEqual(refusal?.reply, "error:15")
        XCTAssertEqual(GRBLClient.refusedPenHeight(sent: refusal?.sent, reply: refusal?.reply ?? ""), 5)
        XCTAssertEqual(try status(client).state, "Idle")
        XCTAssertNoThrow(try client.penDown(.ta4), "the plotter still takes commands")
    }

    func testOnlyARefusedPenJogCountsAsARefusedPenLift() {
        XCTAssertEqual(GRBLClient.refusedPenHeight(sent: "$J=G90 G21 Z5.000 F2000.000", reply: "error:15"), 5)
        XCTAssertNil(GRBLClient.refusedPenHeight(sent: "$J=G91 G21 X5.000 F2000.000", reply: "error:15"))
        XCTAssertNil(GRBLClient.refusedPenHeight(sent: "$J=G91 G21 X5 Z1 F2000", reply: "error:15"))
        XCTAssertNil(GRBLClient.refusedPenHeight(sent: "$J=G90 G21 Z5.000 F2000.000", reply: "error:8"))
        XCTAssertNil(GRBLClient.refusedPenHeight(sent: "G0 Z5", reply: "error:15"))
        XCTAssertNil(GRBLClient.refusedPenHeight(sent: nil, reply: "error:15"))
    }

    func testHomingGoesOnWhenThePenCannotBeLifted() throws {
        let grbl = SimulatedPlotter()
        grbl.homingSeconds = 0.05
        grbl.set("$20", 1)
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        defer { client.disconnect() }

        XCTAssertNoThrow(try client.homeXY(machine: .ta4))
        XCTAssertEqual(grbl.homingCycles, 1)
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("ALARM") })
        XCTAssertTrue(client.consoleLines.contains { $0.contains("homing without lifting") })
    }

    @MainActor
    func testEmergencyStopDuringPreparationCancelsBeforeFirstJobLine() async throws {
        let plotter = SimulatedPlotter()
        plotter.moveSeconds = 2
        let (runner, coordinator, client) = try makeRunner(plotter, job: ["G0 Z5", "G0 X12", "G1 Z0 F100"])
        defer { client.disconnect() }
        let initial = try XCTUnwrap(GRBLStatus.parse("<Idle|MPos:0,0,0|WCO:0,0,0>"))
        let done = expectation(description: "pending start cancelled")
        let resets = plotter.realtimeCommands.filter { $0 == GRBLRealtime.softReset }.count

        try runner.startInBackground(expectedStatus: initial, validate: {}, completion: { result in
            if case .success = result { XCTFail("The job started despite cancellation") }
            done.fulfill()
        })
        XCTAssertTrue(coordinator.isJobActive)
        XCTAssertThrowsError(try coordinator.sendManualLine("G0 X50"))
        XCTAssertThrowsError(try runner.start())
        let deadline = Date().addingTimeInterval(3)
        while !plotter.lines.contains(where: { $0.hasPrefix("$J=") }) && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        // This code runs on the UI actor while the two-second lift is still in flight.
        XCTAssertTrue(plotter.lines.contains(where: { $0.hasPrefix("$J=") }))
        XCTAssertFalse(plotter.lines.contains("G0 Z5"))
        try runner.cancelAndHalt()
        await fulfillment(of: [done], timeout: 4)
        XCTAssertFalse(plotter.lines.contains("G0 X12"))
        XCTAssertFalse(plotter.lines.contains("G0 Z5"))
        XCTAssertFalse(plotter.lines.contains("G0 X50"))
        XCTAssertEqual(plotter.realtimeCommands.filter { $0 == GRBLRealtime.softReset }.count, resets + 1)
        XCTAssertNil(coordinator.busyReason)
    }

    @MainActor
    func testAsyncStartRejectsStalePositionOrOffsetAndReleasesThePort() async throws {
        let plotter = SimulatedPlotter()
        let (runner, coordinator, client) = try makeRunner(plotter, job: ["G91", "G0 X12"])
        defer { client.disconnect() }
        for report in ["<Idle|MPos:10,0,0|WCO:0,0,0>", "<Idle|MPos:5,0,0|WCO:5,0,0>"] {
            let done = expectation(description: "position rechecked")
            let checked = try XCTUnwrap(GRBLStatus.parse(report))
            try runner.startInBackground(expectedStatus: checked, validate: {}, completion: { result in
                if case .success = result { XCTFail("Started from a different position or offset") }
                done.fulfill()
            })
            await fulfillment(of: [done], timeout: 3)
            XCTAssertNil(coordinator.busyReason)
            XCTAssertFalse(plotter.lines.contains("G91"))
        }
    }

    @MainActor
    func testAsyncStartRechecksApprovalAndPreservesReservedFile() async throws {
        let plotter = SimulatedPlotter()
        let (runner, coordinator, client) = try makeRunner(plotter, job: ["G0 X12"])
        defer { client.disconnect() }
        let checked = try XCTUnwrap(GRBLStatus.parse("<Idle|MPos:0,0,0|WCO:0,0,0>"))
        let blocked = expectation(description: "artwork changed")
        try runner.startInBackground(expectedStatus: checked, validate: { throw CancellationError() }) { result in
            if case .success = result { XCTFail("The changed job must be rechecked") }
            blocked.fulfill()
        }
        await fulfillment(of: [blocked], timeout: 3)
        XCTAssertNil(coordinator.busyReason)
        XCTAssertFalse(plotter.lines.contains("G0 X12"))

        let started = expectation(description: "plot started")
        try runner.startInBackground(expectedStatus: checked, validate: {}) { result in
            if case .failure(let error) = result { XCTFail(error.localizedDescription) }
            started.fulfill()
        }
        runner.loadGCode("G0 X40")
        await fulfillment(of: [started], timeout: 3)
        XCTAssertTrue(plotter.lines.contains("G0 X12"))
        XCTAssertFalse(plotter.lines.contains("G0 X40"))
        let deadline = Date().addingTimeInterval(3)
        while coordinator.isJobActive && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(runner.streamer.state, .completed)
    }

    func testRunnerRejectsCommandsAfterProgramEndBeforePreparing() throws {
        let plotter = SimulatedPlotter()
        let (runner, coordinator, client) = try makeRunner(plotter, job: [])
        defer { client.disconnect() }
        for end in ["M2", "M30"] {
            runner.loadGCode("G91\nG0 X40\n\(end)\nG0 X-5")
            XCTAssertThrowsError(try runner.start())
            XCTAssertNil(coordinator.busyReason)
        }
        XCTAssertTrue(plotter.lines.isEmpty)
    }
}
