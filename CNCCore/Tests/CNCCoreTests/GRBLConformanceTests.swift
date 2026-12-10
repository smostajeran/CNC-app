import XCTest
@testable import CNCCore

/// How the client copes with behaviour taken from the GRBL 1.1 source rather than from
/// what the app would like a plotter to do.
final class GRBLConformanceTests: XCTestCase {
    private func connect(_ grbl: SimulatedPlotter) throws -> GRBLClient {
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        return client
    }

    /// Waits for a status report that arrives after the request made here.
    private func freshStatus(_ client: GRBLClient) throws -> GRBLStatus {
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

    // MARK: Work offset

    func testAReportWithoutAnOffsetIsCompletedFromTheLastOne() {
        let report = GRBLStatus.parse("<Idle|MPos:-180.000,-90.000,5.000|FS:0,0>")!
        XCTAssertFalse(report.hasReliableWorkOffset)

        let filled = report.filling(workOffset: SIMD3(-194, -199, 0))
        XCTAssertTrue(filled.hasReliableWorkOffset)
        XCTAssertEqual(filled.wpos, SIMD3(14, 109, 5))
        XCTAssertEqual(filled.mpos, report.mpos)

        let work = GRBLStatus.parse("<Idle|WPos:14.000,109.000,5.000|FS:0,0>")!
            .filling(workOffset: SIMD3(-194, -199, 0))
        XCTAssertEqual(work.mpos, SIMD3(-180, -90, 5))
        XCTAssertEqual(report.filling(workOffset: nil), report, "nothing is made up without an offset")
    }

    /// GRBL sends the offset on one report in ten. The reports in between must still
    /// give the work position, or the pen and the travel check read as unknown.
    func testWorkPositionIsKnownOnReportsThatCarryNoOffset() throws {
        let grbl = SimulatedPlotter()
        grbl.homingSeconds = 0.05
        grbl.set("$23", 3)
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.homeXY(machine: .ta4)
        try client.setWorkZero()
        XCTAssertEqual(grbl.machinePosition.x, -389, "a stock build homes to minus travel plus pull-off")

        for _ in 0..<6 {
            let status = try freshStatus(client)
            XCTAssertTrue(status.hasReliableWorkOffset, status.raw)
            XCTAssertEqual(status.wpos.x, 0, accuracy: 0.001, status.raw)
            XCTAssertEqual(status.mpos.x, -389, accuracy: 0.001, status.raw)
        }
        XCTAssertTrue(
            client.consoleLines.contains { $0.hasPrefix("<") && !$0.contains("WCO") },
            "the simulated plotter must leave the offset out of most reports, as GRBL does"
        )
    }

    // MARK: Moves

    /// GRBL refuses a jog while a G-code move runs (`error:8`). A pen lift made by hand
    /// is itself a jog, so the jog that follows it queues behind it.
    func testAJogSentStraightAfterAPenLiftIsAccepted() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.3
        let client = try connect(grbl)
        defer { client.disconnect() }
        var refused: [String] = []
        client.onCommandRejected = { _, reply in refused.append(reply) }

        try client.penUp(.ta4)
        try client.jog(dx: 10, dy: 0, feed: 2_000, machine: .ta4)
        Thread.sleep(forTimeInterval: 0.9)

        XCTAssertTrue(refused.isEmpty, "\(refused)")
        XCTAssertEqual(grbl.physicalX, 10)
        XCTAssertEqual(grbl.machinePosition.z, 5)
        XCTAssertEqual(grbl.lines.first, "$J=G90 G21 Z5.000 F2000.000")
    }

    func testLiftThenJogWaitsForTheLiftSoTheJogIsAccepted() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.3
        let client = try connect(grbl)
        defer { client.disconnect() }
        var refused: [String] = []
        client.onCommandRejected = { _, reply in refused.append(reply) }

        try client.liftPenThenJog(dx: 10, dy: 0, feed: 2_000, machine: .ta4)

        XCTAssertEqual(grbl.physicalX, 10)
        XCTAssertTrue(refused.isEmpty)
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("error:") })
        let sent = grbl.lines
        XCTAssertEqual(sent.last?.hasPrefix("$J=G91 G21 X10.000"), true)
        XCTAssertEqual(sent.dropLast().last, "$J=G90 G21 Z5.000 F2000.000")
    }

    func testLiftThenJogIsNotAttemptedWhileLocked() throws {
        let grbl = SimulatedPlotter()
        let client = try connect(grbl)
        defer { client.disconnect() }
        grbl.putInAlarm()

        XCTAssertThrowsError(try client.liftPenThenJog(dx: 10, dy: 0, feed: 2_000, machine: .ta4)) { error in
            XCTAssertTrue(error.localizedDescription.contains("locked"), error.localizedDescription)
        }
        XCTAssertTrue(grbl.lines.isEmpty, "nothing is sent to a locked plotter")
    }

    // MARK: Alarms and resets

    /// After a hard or soft limit alarm GRBL reads nothing until it is reset, so `$X`
    /// alone is never answered.
    func testUnlockResetsAPlotterThatDoesNotAnswerTheUnlock() throws {
        let grbl = SimulatedPlotter()
        let client = try connect(grbl)
        defer { client.disconnect() }
        grbl.putInAlarm()
        XCTAssertEqual(try freshStatus(client).activity, .alarm)
        grbl.tripHardLimit()

        try client.unlock()

        XCTAssertEqual(try freshStatus(client).activity, .idle)
        XCTAssertEqual(grbl.lines.filter { $0 == "$X" }.count, 2, "once unanswered, once after the reset")
    }

    /// A reset during a move raises ALARM:3 and the position is lost.
    func testReadingTheFirmwareWaitsForTheHeadToStopBeforeItResets() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.4
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        let result = try client.probe()

        XCTAssertFalse(client.consoleLines.contains("ALARM:3"))
        XCTAssertEqual(try freshStatus(client).activity, .idle)
        XCTAssertEqual(result.settings["$130"], 390)
    }

    // MARK: Firmware options

    func testBuildOptionsSayWhetherHomeIsMachineZero() throws {
        XCTAssertEqual(GRBLProbeResult.options(inBuildInfo: "[VER:1.1h.20190825:]\n[OPT:VZ,15,128]"), "VZ")
        XCTAssertEqual(GRBLProbeResult(buildInfo: "[VER:1.1h.20190825:]\n[OPT:VZ,15,128]").homingForcesOrigin, true)
        XCTAssertEqual(GRBLProbeResult(buildInfo: "[VER:1.1f.20170801:]\n[OPT:VL,15,128]").homingForcesOrigin, false)
        XCTAssertNil(GRBLProbeResult(buildInfo: "[VER:1.1f.20170801:]").homingForcesOrigin, "unknown, not false")

        let grbl = SimulatedPlotter()
        grbl.homingForcesOrigin = true
        let client = try connect(grbl)
        defer { client.disconnect() }
        XCTAssertEqual(try client.probe().homingForcesOrigin, true)
    }

    // MARK: The simulated plotter follows GRBL

    func testTheSimulatedPlotterAppliesGRBLsStateRules() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.3
        let client = try connect(grbl)
        defer { client.disconnect() }
        var replies: [String] = []
        let lock = NSLock()
        client.onLine = { line in
            guard line == "ok" || line.hasPrefix("error:") else { return }
            lock.lock(); replies.append(line); lock.unlock()
        }
        func settle() { Thread.sleep(forTimeInterval: 0.15) }

        // While jogging: settings can be read, G-code is locked out.
        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        try client.sendLine("$$")
        try client.sendLine("G90 G0 Z5.000")
        settle()
        lock.lock(); XCTAssertEqual(replies, ["ok", "ok", "error:9"]); replies = []; lock.unlock()

        // While a G-code move runs: no jog, no settings, no homing.
        Thread.sleep(forTimeInterval: 0.4)
        try client.sendLine("G90 G0 X10")
        try client.sendLine("$J=G91 G21 X5 F2000")
        try client.sendLine("$$")
        try client.sendLine("$H")
        settle()
        lock.lock(); XCTAssertEqual(replies, ["ok", "error:8", "error:8", "error:8"]); replies = []; lock.unlock()

        // A feed with no feed rate ever set, and a line GRBL does not know.
        Thread.sleep(forTimeInterval: 0.4)
        try client.softReset()
        Thread.sleep(forTimeInterval: 0.1)
        try client.sendLine("G1 X20")
        try client.sendLine("G2 X1 Y1 I1")
        settle()
        lock.lock(); XCTAssertEqual(replies, ["error:22", "error:20"]); lock.unlock()
    }

    func testAResetAtRestKeepsThePositionAndRaisesNoAlarm() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }
        try client.sendLine("G90 G0 X-10")
        Thread.sleep(forTimeInterval: 0.3)
        try client.softReset()
        let status = try freshStatus(client)
        XCTAssertEqual(status.activity, .idle)
        XCTAssertEqual(status.mpos.x, -10)
    }
}
