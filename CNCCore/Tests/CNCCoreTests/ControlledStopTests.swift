import XCTest
@testable import CNCCore

private func report(_ state: String, x: Double = 0) -> GRBLStatus {
    GRBLStatus.parse("<\(state)|MPos:\(x),0.000,0.000|FS:0,0>")!
}

final class ControlledStopTests: XCTestCase {
    func testStopHoldsFirstAndResetsOnlyAfterTheHoldSettles() {
        var stop = ControlledStop()
        XCTAssertEqual(stop.begin(now: 0), [.feedHold, .requestStatus])
        XCTAssertEqual(stop.phase, .awaitingHold)

        // Still decelerating: a reset here would raise ALARM:3 and lose the position.
        XCTAssertEqual(stop.handle(status: report("Run", x: 10), now: 0.1), [])
        XCTAssertEqual(stop.handle(status: report("Hold:1", x: 11), now: 0.2), [])
        XCTAssertEqual(stop.handle(status: report("Hold:1", x: 11), now: 0.3), [])
        XCTAssertEqual(stop.phase, .awaitingHold)

        XCTAssertEqual(stop.handle(status: report("Hold:0", x: 11.5), now: 0.4), [.softReset])
        XCTAssertEqual(stop.phase, .awaitingReset)
    }

    func testStopIsAcknowledgedOnlyByAReportAfterTheBanner() {
        var stop = ControlledStop()
        _ = stop.begin(now: 0)
        _ = stop.handle(status: report("Hold:0"), now: 0.1)

        // Reports that were already on the wire when the reset went out prove nothing.
        XCTAssertEqual(stop.handle(status: report("Hold:0"), now: 0.15), [])
        XCTAssertEqual(stop.handle(status: report("Idle"), now: 0.16), [])
        XCTAssertEqual(stop.phase, .awaitingReset)

        XCTAssertEqual(stop.handle(line: "Grbl 1.1f ['$' for help]", now: 0.2), [.requestStatus])
        XCTAssertEqual(stop.phase, .awaitingReset, "the banner alone is not a status")
        _ = stop.handle(status: report("Idle"), now: 0.3)
        XCTAssertEqual(stop.phase, .acknowledged(alarm: false))
        XCTAssertFalse(stop.isInProgress)
    }

    func testStopReportsAnAlarmWhenTheControllerComesBackLocked() {
        var stop = ControlledStop()
        _ = stop.begin(now: 0)
        _ = stop.handle(status: report("Hold:0"), now: 0.1)
        _ = stop.handle(line: "ALARM:3", now: 0.2)
        _ = stop.handle(line: "Grbl 1.1f ['$' for help]", now: 0.2)
        _ = stop.handle(status: report("Alarm"), now: 0.3)
        XCTAssertEqual(stop.phase, .acknowledged(alarm: true))
    }

    func testOneIdleReportIsNotEnoughToReset() {
        var stop = ControlledStop()
        _ = stop.begin(now: 0)
        // The status request can be answered before the hold takes effect.
        XCTAssertEqual(stop.handle(status: report("Idle"), now: 0.05), [])
        XCTAssertEqual(stop.handle(status: report("Idle"), now: 0.25), [.softReset])
    }

    func testPlainHoldNeedsTwoReportsAtTheSamePosition() {
        var stop = ControlledStop()
        _ = stop.begin(now: 0)
        XCTAssertEqual(stop.handle(status: report("Hold", x: 4), now: 0.1), [])
        XCTAssertEqual(stop.handle(status: report("Hold", x: 5), now: 0.2), [])
        XCTAssertEqual(stop.handle(status: report("Hold", x: 5), now: 0.3), [.softReset])
    }

    func testSilenceLeavesTheStopUnconfirmed() {
        var stop = ControlledStop(holdTimeout: 6, resetTimeout: 3)
        _ = stop.begin(now: 0)
        XCTAssertEqual(stop.tick(now: 1), [.requestStatus])
        XCTAssertEqual(stop.tick(now: 5.9), [.requestStatus])
        XCTAssertEqual(stop.tick(now: 6.1), [])
        XCTAssertEqual(stop.phase, .unconfirmed)

        // A retry starts the whole sequence again.
        XCTAssertEqual(stop.begin(now: 10), [.feedHold, .requestStatus])
        _ = stop.handle(status: report("Hold:0"), now: 10.1)
        XCTAssertEqual(stop.tick(now: 12), [.requestStatus])
        XCTAssertEqual(stop.tick(now: 13.2), [])
        XCTAssertEqual(stop.phase, .unconfirmed, "an unanswered reset is not a stop")
    }
}

/// A plotter that keeps moving until it is held, and only loses motion state on a reset.
final class PlotterSim: GRBLTransport {
    private let lock = NSLock()
    private var queue: [Data] = []
    private var state = "Idle"
    private var holdReports = 0
    private var _written: [Data] = []
    private var _silent = false
    var isOpen = false

    /// When set, the plotter stops answering, as if the cable were pulled.
    var silent: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _silent }
        set { lock.lock(); _silent = newValue; lock.unlock() }
    }

    var written: [Data] {
        lock.lock(); defer { lock.unlock() }
        return _written
    }

    func open(path: String, baudRate: Int) throws { isOpen = true }
    func close() { isOpen = false }

    func write(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        _written.append(data)
        guard !_silent else { return }
        if data == Data([GRBLRealtime.softReset]) {
            if state == "Run" || state == "Hold:1" {
                queue.append(Data("ALARM:3\n".utf8))
                state = "Alarm"
            } else {
                state = "Idle"
            }
            queue.append(Data("Grbl 1.1f ['$' for help]\n".utf8))
        } else if data == Data([GRBLRealtime.status]) {
            if state == "Hold:1" {
                holdReports += 1
                if holdReports >= 3 { state = "Hold:0" }
            }
            queue.append(Data("<\(state)|MPos:12.000,8.000,0.000|FS:0,0>\n".utf8))
        } else if data == Data([GRBLRealtime.feedHold]) {
            if state == "Run" {
                state = "Hold:1"
                holdReports = 0
            }
        } else if data == Data([GRBLRealtime.cycleStart]) {
            if state.hasPrefix("Hold") { state = "Run" }
        } else if String(data: data, encoding: .utf8)?.hasSuffix("\n") == true {
            if state == "Idle" { state = "Run" }
            queue.append(Data("ok\n".utf8))
        }
    }

    func read(maxLength: Int, timeout: TimeInterval) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        return queue.isEmpty ? Data() : queue.removeFirst()
    }
}

final class JobRunnerStopTests: XCTestCase {
    private func makeRunner(
        _ sim: PlotterSim
    ) throws -> (JobRunner, CommandCoordinator, GRBLClient) {
        let client = GRBLClient(transport: sim)
        try client.connect(path: "/dev/sim", baudRate: 115_200)
        let coordinator = CommandCoordinator(client: client)
        let runner = JobRunner()
        runner.attach(coordinator: coordinator, client: client)
        let lines = (0..<60).map { "G1 X\($0) Y\($0 % 7) F1500" }
        runner.loadGCode((["G21", "G90"] + lines).joined(separator: "\n"))
        return (runner, coordinator, client)
    }

    private func index(of byte: UInt8, in written: [Data], after start: Int = 0) -> Int? {
        written.indices.first { $0 >= start && written[$0] == Data([byte]) }
    }

    func testStopHoldsThenResetsAndIsReportedOnlyOnceAcknowledged() throws {
        let sim = PlotterSim()
        let (runner, coordinator, client) = try makeRunner(sim)
        defer { client.disconnect() }

        let outcome = expectation(description: "stop outcome")
        var reported: StopOutcome?
        var statesBeforeOutcome: [StreamerState] = []
        runner.onState = { state in
            if reported == nil { statesBeforeOutcome.append(state) }
        }
        runner.onStopOutcome = {
            reported = $0
            outcome.fulfill()
        }

        try runner.start()
        Thread.sleep(forTimeInterval: 0.3)
        let mark = sim.written.count
        runner.stop()
        XCTAssertTrue(runner.isStopping)
        XCTAssertNotEqual(runner.streamer.state, .cancelled, "not stopped until the controller says so")

        wait(for: [outcome], timeout: 5)
        XCTAssertEqual(reported, .acknowledged(alarm: false))
        XCTAssertFalse(statesBeforeOutcome.contains(.cancelled))
        XCTAssertEqual(runner.streamer.state, .cancelled)
        XCTAssertGreaterThan(runner.streamer.progress, 0, "progress survives the stop")
        XCTAssertNil(coordinator.busyReason)

        let written = sim.written
        let hold = try XCTUnwrap(index(of: GRBLRealtime.feedHold, in: written, after: mark))
        let reset = try XCTUnwrap(index(of: GRBLRealtime.softReset, in: written, after: mark))
        XCTAssertLessThan(hold, reset, "feed hold must come before the reset")
        let statusRequestsBetween = written[hold..<reset].filter { $0 == Data([GRBLRealtime.status]) }.count
        XCTAssertGreaterThanOrEqual(statusRequestsBetween, 3, "the reset waits for the hold to settle")
        let jobLinesAfterStop = written[mark...].filter { String(data: $0, encoding: .utf8)?.hasPrefix("G1") == true }
        XCTAssertTrue(jobLinesAfterStop.isEmpty, "no job lines are sent once a stop is requested")
    }

    func testSilentPlotterLeavesTheStopUnconfirmedAndBlocksResume() throws {
        let sim = PlotterSim()
        let (runner, coordinator, client) = try makeRunner(sim)
        defer { client.disconnect() }
        runner.setStopTimeouts(hold: 0.6, reset: 0.6)

        let outcome = expectation(description: "stop outcome")
        var reported: StopOutcome?
        runner.onStopOutcome = {
            reported = $0
            outcome.fulfill()
        }

        try runner.start()
        Thread.sleep(forTimeInterval: 0.3)
        sim.silent = true
        runner.stop()
        wait(for: [outcome], timeout: 5)

        XCTAssertEqual(reported, .unconfirmed)
        XCTAssertNotEqual(runner.streamer.state, .cancelled, "an unanswered stop is not a stop")
        XCTAssertEqual(coordinator.busyReason, .streaming, "the port stays reserved while the state is unknown")

        let mark = sim.written.count
        runner.resume()
        Thread.sleep(forTimeInterval: 0.2)
        let after = sim.written[mark...]
        XCTAssertFalse(after.contains(Data([GRBLRealtime.cycleStart])), "resume is refused after an unconfirmed stop")
        XCTAssertFalse(after.contains { String(data: $0, encoding: .utf8)?.hasPrefix("G1") == true })

        // Emergency Stop still goes out at once.
        runner.cancel()
        XCTAssertEqual(runner.streamer.state, .cancelled)
        XCTAssertNil(coordinator.busyReason)
        XCTAssertTrue(sim.written[mark...].contains(Data([GRBLRealtime.softReset])))
    }

    func testAbandonKeepsLastAcknowledgedProgress() throws {
        let sim = PlotterSim()
        let (runner, coordinator, client) = try makeRunner(sim)
        defer { client.disconnect() }
        try runner.start()
        Thread.sleep(forTimeInterval: 0.3)
        let before = runner.streamer.progress
        XCTAssertGreaterThan(before, 0)
        let mark = sim.written.count
        runner.abandonKeepingProgress()
        XCTAssertEqual(runner.streamer.state, .cancelled)
        XCTAssertEqual(runner.streamer.progress, before, accuracy: 0.0001)
        XCTAssertNil(coordinator.busyReason)
        XCTAssertTrue(
            sim.written[mark...].allSatisfy { $0 == Data([GRBLRealtime.status]) },
            "nothing is sent on a link that may be gone"
        )
    }
}
