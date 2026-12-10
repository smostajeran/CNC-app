import XCTest
@testable import CNCCore

/// GRBL will not mix its two kinds of motion: a jog is refused while a G-code move runs
/// (`error:8`), and G-code while a jog runs (`error:9`). Manual lines are therefore sent
/// in the order they were asked for, each once the plotter can take it.
final class ManualMoveOrderTests: XCTestCase {
    private func connect(_ grbl: SimulatedPlotter) throws -> GRBLClient {
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        return client
    }

    private func waitUntil(_ timeout: TimeInterval, _ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTFail("timed out waiting until \(what)")
    }

    private func errors(_ client: GRBLClient) -> [String] {
        client.consoleLines.filter { $0.hasPrefix("error:") }
    }

    func testAJogBehindAGCodeMoveWaitsForItToEnd() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.3
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.sendManualLine("G90 G0 X10")
        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        XCTAssertEqual(grbl.lines, ["G90 G0 X10"], "the jog is held back, not sent to be refused")

        waitUntil(3, "the jog has been sent") { grbl.lines.count == 2 }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(errors(client), [])
        XCTAssertEqual(grbl.machinePosition.x, 15)
    }

    func testGCodeBehindAJogWaitsForItToEnd() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.3
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.jog(dx: 10, dy: 0, feed: 2_000, machine: .ta4)
        try client.sendManualLine("G90 G0 X30")
        XCTAssertEqual(grbl.lines.count, 1)

        waitUntil(3, "the move has been sent") { grbl.lines.count == 2 }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(errors(client), [])
        XCTAssertEqual(grbl.machinePosition.x, 30)
    }

    /// Jogs queue in GRBL, and so does G-code: neither needs to wait for its own kind.
    func testMovesOfOneKindAreSentAtOnce() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.3
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        try client.penUp(.ta4)
        XCTAssertEqual(grbl.lines.count, 3)
    }

    func testLinesKeepTheirOrderBehindOneThatWaits() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.2
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.sendManualLine("G90 G0 X10")
        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        try client.sendManualLine("G90 G0 X40")
        try client.jog(dx: 1, dy: 0, feed: 2_000, machine: .ta4)

        waitUntil(5, "all four have been sent") { grbl.lines.count == 4 }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(errors(client), [])
        XCTAssertEqual(grbl.lines.map { String($0.prefix(4)) }, ["G90 ", "$J=G", "G90 ", "$J=G"])
        XCTAssertEqual(grbl.machinePosition.x, 41)
    }

    func testAHoldOrAResetDropsWhatWasWaiting() throws {
        for stop in ["hold", "reset"] {
            let grbl = SimulatedPlotter()
            grbl.moveSeconds = 0.4
            let client = try connect(grbl)
            defer { client.disconnect() }

            try client.sendManualLine("G90 G0 X10")
            try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
            Thread.sleep(forTimeInterval: 0.1)
            if stop == "hold" {
                try client.feedHold()
                Thread.sleep(forTimeInterval: 0.3)
                try client.cycleStart()
            } else {
                try client.softReset()
            }
            Thread.sleep(forTimeInterval: 1.0)
            XCTAssertFalse(grbl.lines.contains { $0.hasPrefix("$J=") }, "a move followed a \(stop)")
        }
    }

    func testAWaitingLineIsGivenUpWhenThePlotterKeepsMoving() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 1.5
        let client = try connect(grbl)
        defer { client.disconnect() }
        client.standstillTimeout = 0.3
        let dropped = expectation(description: "dropped")
        var report: (line: String, reason: String)?
        client.onManualLineDropped = { line, reason in
            report = (line, reason)
            dropped.fulfill()
        }

        try client.sendManualLine("G90 G0 X10")
        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        wait(for: [dropped], timeout: 2)

        XCTAssertEqual(report?.line.hasPrefix("$J="), true)
        XCTAssertEqual(report?.reason.contains("still moving"), true)
        Thread.sleep(forTimeInterval: 1.6)
        XCTAssertEqual(grbl.lines, ["G90 G0 X10"], "a line given up on is not sent later")
    }

    /// A command that waits for the plotter's answer goes after the moves asked for
    /// before it, not in front of them.
    func testACommandThatWaitsSendsTheWaitingMovesFirst() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.2
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.sendManualLine("G90 G0 X10")
        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        try client.setSetting("$130", value: 300)

        XCTAssertEqual(grbl.lines.map { String($0.prefix(3)) }, ["G90", "$J=", "$13"])
        XCTAssertEqual(errors(client), [])
        XCTAssertEqual(grbl.machinePosition.x, 15)
        XCTAssertEqual(grbl.setting("$130"), 300)
    }

    func testGoToOriginIsTwoJogs() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.1
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.jog(dx: 20, dy: 10, feed: 2_000, machine: .ta4)
        try client.goToOrigin(machine: .ta4)
        Thread.sleep(forTimeInterval: 0.6)

        XCTAssertEqual(errors(client), [])
        XCTAssertEqual(grbl.machinePosition, SIMD3(0, 0, 5))
        XCTAssertTrue(grbl.lines.allSatisfy { $0.hasPrefix("$J=") })
    }
}
