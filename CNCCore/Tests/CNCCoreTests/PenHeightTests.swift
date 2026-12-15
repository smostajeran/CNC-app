import XCTest
@testable import CNCCore

/// Pen heights on a plotter whose pen is up when it is switched on, as on the Bachin 3C
/// TA4. Its pen lift has no switch, so the height it has at switch-on is machine Z 0, and
/// its soft limits let it go down from there but never up. Penlift then keeps the
/// plotter's work offset (G54 Z) at minus the pen-up height: pen up is the switch-on
/// height and pen down is below it.
final class PenHeightTests: XCTestCase {
    private func connect(_ grbl: SimulatedPlotter) throws -> GRBLClient {
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        return client
    }

    func testOlderProfilesCountPenHeightsUpFromSwitchOn() throws {
        let older = Data(#"{"name":"TA-4","travelX":390,"travelY":200}"#.utf8)
        let profile = try JSONDecoder().decode(MachineProfile.self, from: older)
        XCTAssertFalse(profile.penUpAtPowerOn)
        XCTAssertNil(profile.penWorkOffsetZ, "Penlift leaves the plotter's Z offset alone")

        var upAtPowerOn = MachineProfile.ta4
        upAtPowerOn.penUpAtPowerOn = true
        XCTAssertEqual(upAtPowerOn.penWorkOffsetZ, -upAtPowerOn.penUpZ)
        let data = try JSONEncoder().encode(upAtPowerOn)
        XCTAssertTrue(try JSONDecoder().decode(MachineProfile.self, from: data).penUpAtPowerOn)
    }

    /// Soft limits on, Z allowed only below switch-on, and a work offset left over from
    /// other software (+42.73 mm). Pen up must land on the switch-on height.
    func testPenUpIsTheSwitchOnHeightAndPenDownIsBelowIt() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        grbl.set("$20", 1)
        grbl.set("$132", 50)
        grbl.setWorkOffset(SIMD3(0, 0, 42.73))
        let client = try connect(grbl)
        defer { client.disconnect() }

        var machine = MachineProfile.ta4
        machine.penUpAtPowerOn = true
        client.penWorkOffsetZ = machine.penWorkOffsetZ

        try client.liftPen(machine)
        XCTAssertEqual(grbl.workOffset.z, -machine.penUpZ, accuracy: 0.001)
        XCTAssertEqual(grbl.machinePosition.z, 0, accuracy: 0.001, "pen up is the switch-on height")

        try client.penDown(machine)
        let deadline = Date().addingTimeInterval(3)
        while abs(grbl.machinePosition.z - (machine.penDownZ - machine.penUpZ)) > 0.001, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(grbl.machinePosition.z, machine.penDownZ - machine.penUpZ, accuracy: 0.001)
    }

    /// The offset is checked once per connection, and written only when it differs.
    func testTheOffsetIsWrittenOnlyWhenItDiffers() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        grbl.setWorkOffset(SIMD3(0, 0, -5))
        let client = try connect(grbl)
        defer { client.disconnect() }
        var machine = MachineProfile.ta4
        machine.penUpAtPowerOn = true
        client.penWorkOffsetZ = machine.penWorkOffsetZ

        try client.liftPen(machine)
        try client.liftPen(machine)
        XCTAssertFalse(grbl.lines.contains { $0.hasPrefix("G10") }, "already right: nothing written")
        XCTAssertEqual(grbl.lines.filter { $0 == "$#" }.count, 1, "checked once")
    }

    func testWithoutTheSettingTheOffsetIsLeftAlone() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        grbl.setWorkOffset(SIMD3(0, 0, -2))
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.liftPen(.ta4)
        XCTAssertFalse(grbl.lines.contains("$#"))
        XCTAssertEqual(grbl.workOffset.z, -2, accuracy: 0.001)
    }
}
