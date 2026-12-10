import XCTest
@testable import CNCCore

/// A job streamed to a plotter that behaves as GRBL does.
final class GRBLJobTests: XCTestCase {
    private func makeRunner(_ grbl: SimulatedPlotter, job: [String]) throws -> (JobRunner, CommandCoordinator, GRBLClient) {
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        let coordinator = CommandCoordinator(client: client)
        let runner = JobRunner()
        runner.attach(coordinator: coordinator, client: client)
        runner.loadGCode(job.joined(separator: "\n"))
        return (runner, coordinator, client)
    }

    private func waitUntil(_ timeout: TimeInterval, _ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTFail("timed out waiting until \(what)")
    }

    /// GRBL answers `M0` only after the cycle start that ends the pause. Waiting for
    /// that `ok` before asking for the pen change would mean never asking.
    func testThePenChangeIsAskedForWhileThePlotterHoldsForIt() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        let (runner, coordinator, client) = try makeRunner(grbl, job: [
            "G21", "G90", "G0 Z5", "G0 X-10 Y-10", "M0", "G0 X-20 Y-20", "M2",
        ])
        defer { client.disconnect() }
        var prompts = 0
        runner.onPenChange = { prompts += 1 }

        try runner.start()
        waitUntil(4, "the job waits for the pen change") { runner.streamer.state == .waitingForPenChange }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(coordinator.busyReason, .waitingForPenChange)
        XCTAssertFalse(client.consoleLines.contains("> G0 X-20 Y-20"), "nothing is sent past the pause")
        XCTAssertEqual(grbl.machinePosition.x, -10)
        XCTAssertFalse(grbl.realtimeCommands.contains(GRBLRealtime.cycleStart), "the plotter is still holding")

        runner.resume()
        waitUntil(4, "the job finishes") { runner.streamer.state == .completed }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(prompts, 1, "the late ok for M0 must not ask a second time")
        XCTAssertEqual(grbl.machinePosition.x, -20)
        XCTAssertEqual(grbl.realtimeCommands.filter { $0 == GRBLRealtime.cycleStart }.count, 1)
        XCTAssertNil(coordinator.busyReason)
    }

    /// GRBL skips a refused line and keeps running the ones already in its buffer.
    func testARefusedLineHoldsThePlotterAndDropsWhatWasQueued() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.3
        let (runner, coordinator, client) = try makeRunner(grbl, job: [
            "G21", "G90", "G0 X-5", "G1 X-10", "G0 X-50", "G0 X-60", "G0 X-70", "G0 X-80", "M2",
        ])
        defer { client.disconnect() }

        try runner.start()
        waitUntil(4, "the refusal ends the job") {
            if case .fault = runner.streamer.state { return true }
            return false
        }
        XCTAssertEqual(runner.streamer.state, .fault("error:22"), "G1 with no feed rate set")
        waitUntil(6, "the plotter is released") { coordinator.busyReason == nil }

        let realtime = grbl.realtimeCommands
        let hold = try XCTUnwrap(realtime.firstIndex(of: GRBLRealtime.feedHold))
        let reset = try XCTUnwrap(realtime.lastIndex(of: GRBLRealtime.softReset))
        XCTAssertLessThan(hold, reset, "hold first, so the reset does not cost the position")
        XCTAssertFalse(client.consoleLines.contains("ALARM:3"))
        XCTAssertTrue(grbl.unreadLines.isEmpty)
        XCTAssertEqual(client.lastStatus.activity, .idle)
    }

    /// The job runner hears every reply. One that refuses a manual command, with no job
    /// being sent, is not a reason to hold and reset the plotter.
    func testARefusedManualCommandDoesNotHoldOrResetThePlotter() throws {
        let grbl = SimulatedPlotter()
        let (runner, coordinator, client) = try makeRunner(grbl, job: ["G21", "G90", "G0 X-5"])
        defer { client.disconnect() }
        XCTAssertEqual(runner.streamer.state, .idle)

        // Connecting resets the plotter once; count from here.
        let resetsBefore = grbl.realtimeCommands.filter { $0 == GRBLRealtime.softReset }.count

        // G1 with no feed rate set: GRBL answers error:22.
        try coordinator.sendManualLine("G1 X-1")
        waitUntil(2, "the refusal is read") { client.consoleLines.contains("error:22") }
        Thread.sleep(forTimeInterval: 0.6)

        XCTAssertFalse(grbl.realtimeCommands.contains(GRBLRealtime.feedHold), "the plotter was put on hold")
        XCTAssertEqual(
            grbl.realtimeCommands.filter { $0 == GRBLRealtime.softReset }.count, resetsBefore,
            "the plotter was reset"
        )
        XCTAssertNil(coordinator.busyReason)
        XCTAssertNoThrow(try client.jog(dx: -5, dy: 0, feed: 2_000, machine: .ta4), "the plotter still takes commands")
    }
}
