import XCTest
@testable import CNCCore

/// The moves that seat a pen, against the simulated plotter.
final class PenSeatMotionTests: XCTestCase {
    private func connect(_ grbl: SimulatedPlotter) throws -> GRBLClient {
        grbl.moveSeconds = 0.05
        grbl.homingSeconds = 0.1
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        return client
    }

    private func homed(_ grbl: SimulatedPlotter) throws -> (GRBLClient, MachineProfile) {
        grbl.set("$23", 3)
        let client = try connect(grbl)
        var machine = MachineProfile.ta4
        var settings: [String: Double] = [:]
        for name in ["$3", "$20", "$22", "$23", "$130", "$131", "$132"] { settings[name] = grbl.setting(name) }
        machine.applyGRBLSettings(settings)
        try client.homeXY(machine: machine)
        try client.setWorkZero()
        return (client, machine)
    }

    private func work(_ grbl: SimulatedPlotter) -> SIMD3<Double> { grbl.machinePosition - grbl.workOffset }

    func testTheLiftIsLoweredSlowlyOverTheSpotAndLeftThere() throws {
        let grbl = SimulatedPlotter()
        let (client, machine) = try homed(grbl)
        defer { client.disconnect() }
        let sent = grbl.lines.count

        try client.holdPenForSeating(machine: machine, x: 26, y: 6, z: machine.penSeatZ)
        let jogs = Array(grbl.lines[sent...]).filter { $0.hasPrefix("$J=") }
        XCTAssertEqual(jogs.count, 4)
        XCTAssertTrue(jogs[0].contains("Z5.000"), "pen up before the head moves")
        XCTAssertTrue(jogs[1].contains("G90") && jogs[1].contains("X26.000 Y6.000"))
        XCTAssertTrue(jogs[2].contains("Z1.500"), "fast to a millimetre above")
        XCTAssertTrue(jogs[3].contains("Z0.500") && jogs[3].contains("F300.000"), "then slowly: \(jogs[3])")

        XCTAssertEqual(work(grbl).x, 26, accuracy: 0.001)
        XCTAssertEqual(work(grbl).y, 6, accuracy: 0.001)
        XCTAssertEqual(work(grbl).z, 0.5, accuracy: 0.001, "the lift stays down for the pen to be seated")
    }

    func testATestMarkIsDrawnAndThePenIsRaised() throws {
        let grbl = SimulatedPlotter()
        let (client, machine) = try homed(grbl)
        defer { client.disconnect() }
        let sent = grbl.lines.count

        try client.drawSeatMark(machine: machine, from: SIMD2(26, 8), to: SIMD2(31, 8), z: 0.275)
        let jogs = Array(grbl.lines[sent...]).filter { $0.hasPrefix("$J=") }
        XCTAssertTrue(jogs[0].contains("Z5.000"))
        XCTAssertTrue(jogs[1].contains("X26.000 Y8.000"))
        XCTAssertTrue(jogs[2].contains("Z1.275"))
        XCTAssertTrue(jogs[3].contains("Z0.275") && jogs[3].contains("F300.000"))
        XCTAssertTrue(jogs[4].contains("X31.000 Y8.000") && jogs[4].contains(String(format: "F%.3f", machine.drawFeed)))
        XCTAssertTrue(jogs[5].contains("Z5.000"), "pen up at the end")
        XCTAssertEqual(work(grbl).x, 31, accuracy: 0.001)
        XCTAssertEqual(work(grbl).z, machine.penUpZ, accuracy: 0.001)
    }

    func testNothingIsLoweredOnALockedPlotter() throws {
        let grbl = SimulatedPlotter()
        let (client, machine) = try homed(grbl)
        defer { client.disconnect() }
        let sent = grbl.lines.count
        grbl.putInAlarm()
        XCTAssertThrowsError(try client.holdPenForSeating(machine: machine, x: 26, y: 6, z: 0.5)) { error in
            guard case GRBLClientError.notReady = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(grbl.lines[sent...].contains { $0.hasPrefix("$J=") })
    }

    func testTheManualPenDownLandsSoftlyAtTheSeatingHeight() throws {
        let grbl = SimulatedPlotter()
        let (client, machine) = try homed(grbl)
        defer { client.disconnect() }
        let sent = grbl.lines.count
        try client.penDown(machine)
        // A manual move waits for the plotter to say it is idle before it is sent.
        func jogsSent() -> [String] { Array(grbl.lines[sent...]).filter { $0.hasPrefix("$J=") } }
        let deadline = Date().addingTimeInterval(5)
        while jogsSent().count < 2, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        let jogs = jogsSent()
        XCTAssertEqual(jogs.count, 2)
        guard jogs.count == 2 else { return }
        XCTAssertTrue(jogs[0].contains("Z1.500"))
        XCTAssertTrue(jogs[1].contains("Z0.500") && jogs[1].contains("F300.000"))
    }
}
