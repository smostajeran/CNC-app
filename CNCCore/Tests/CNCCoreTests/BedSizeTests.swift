import XCTest
@testable import CNCCore

/// Finding home and saving the bed size as the setup does them, against a plotter
/// that answers as GRBL does.
final class BedSizeTests: XCTestCase {
    private func connect(_ grbl: SimulatedPlotter) throws -> GRBLClient {
        grbl.moveSeconds = 0.05
        grbl.homingSeconds = 0.1
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        return client
    }

    /// The profile as the app holds it once the plotter's settings were read.
    private func profile(_ grbl: SimulatedPlotter, forcesOrigin: Bool) -> MachineProfile {
        var profile = MachineProfile.ta4
        var settings: [String: Double] = [:]
        for name in ["$3", "$20", "$22", "$23", "$130", "$131", "$132"] {
            settings[name] = grbl.setting(name)
        }
        profile.applyGRBLSettings(settings)
        profile.homingForcesOrigin = forcesOrigin
        return profile
    }

    private func alarms(_ client: GRBLClient) -> [String] {
        client.consoleLines.filter { $0.hasPrefix("ALARM") }
    }

    // MARK: Getting ready to find home

    func testHomingIsSwitchedOnAndSeeksTheLowEndOfBothRails() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$22", 0)
        grbl.set("$23", 4)
        let client = try connect(grbl)
        defer { client.disconnect() }

        let settings = try client.prepareHoming()
        XCTAssertEqual(settings["$22"], 1)
        XCTAssertEqual(settings["$23"], 7, "the pen axis keeps its own bit")
        XCTAssertEqual(grbl.setting("$22"), 1)
        XCTAssertEqual(grbl.setting("$23"), 7)

        // Nothing is written again to a plotter that is already so.
        let written = grbl.lines.filter { $0.contains("=") }.count
        _ = try client.prepareHoming()
        XCTAssertEqual(grbl.lines.filter { $0.contains("=") }.count, written)
    }

    func testARefusedHomingSettingIsReported() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$22", 0)
        grbl.set("$23", 0)
        grbl.forgets = ["$23"]
        let client = try connect(grbl)
        defer { client.disconnect() }
        XCTAssertThrowsError(try client.prepareHoming()) { error in
            guard case GRBLClientError.notApplied = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(grbl.setting("$22"), 0, "a failed direction change must restore homing enablement")
    }

    /// Home ran away from the switch and found nothing. The rail is turned around while
    /// the plotter is still locked, its homing direction stays, and home then runs the
    /// other way.
    func testAfterHomeRanTheWrongWayTheRailIsTurnedAroundAndHomeIsFound() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$22", 0)
        grbl.homingOutcome = .findsNoSwitch
        let client = try connect(grbl)
        defer { client.disconnect() }
        _ = try client.prepareHoming()
        // Use the integer spelling accepted by the affected TA-4 firmware.
        XCTAssertEqual(grbl.lines.filter { $0.hasPrefix("$23=") }, ["$23=3"])
        let machine = profile(grbl, forcesOrigin: false)
        XCTAssertThrowsError(try client.homeXY(machine: machine)) { error in
            guard case GRBLClientError.alarm = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(grbl.homeSoughtPositiveX, false)

        let change = try client.setDirectionInverted(axisBit: 0, inverted: nil, keepHomeEnd: false)
        XCTAssertTrue(change.changed)
        XCTAssertFalse(change.homingDirectionFollowed)
        XCTAssertEqual(grbl.setting("$3"), 1)
        XCTAssertEqual(grbl.setting("$23"), 3, "home still seeks the low end of the rail")

        grbl.homingOutcome = .succeeds
        try client.homeXY(machine: profile(grbl, forcesOrigin: false))
        try client.setWorkZero()
        XCTAssertEqual(grbl.homeSoughtPositiveX, true, "the motor now turns the other way")
        XCTAssertEqual(grbl.machinePosition.x, -389, accuracy: 0.001)
        XCTAssertEqual(grbl.workOffset.x, -389, accuracy: 0.001)
    }

    func testFailedSwitchPullOffReportsWhichInputIsStillActive() throws {
        let grbl = SimulatedPlotter()
        grbl.homingOutcome = .switchDoesNotRelease
        let client = try connect(grbl)
        defer { client.disconnect() }

        XCTAssertFalse(try client.readSwitchStatus().pins.anyXYLimit)
        XCTAssertThrowsError(try client.homeXY(machine: .ta4, requireClearSwitches: true)) { error in
            XCTAssertEqual(SetupHomeFailure(error), .switchDidNotRelease)
        }
        let active = try client.readSwitchStatus()
        XCTAssertTrue(active.pins.x)
        XCTAssertFalse(active.pins.y)
        XCTAssertThrowsError(try client.homeXY(machine: .ta4, requireClearSwitches: true)) { error in
            XCTAssertEqual(error as? GRBLClientError, .notReady("An X or Y switch is active. Check the switch inputs before finding home."))
        }

        grbl.limitPins = ""
        XCTAssertFalse(try client.readSwitchStatus().pins.anyXYLimit)
        XCTAssertEqual(grbl.homingCycles, 1, "checking switches must not retry homing")
        XCTAssertEqual(grbl.setting("$3"), 0, "checking switches must not reverse an axis")
        grbl.homingOutcome = .succeeds
        try client.homeXY(machine: .ta4, requireClearSwitches: true)
        XCTAssertEqual(grbl.homingCycles, 2)
    }

    func testActiveSwitchBlocksSetupWritesAndBothHomingPaths() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$22", 0)
        grbl.limitPins = "Y"
        let client = try connect(grbl)
        defer { client.disconnect() }
        XCTAssertThrowsError(try client.prepareHoming())
        XCTAssertThrowsError(try client.homeXY(machine: .ta4))
        XCTAssertThrowsError(try client.beginBedMeasurement(machine: .ta4))
        XCTAssertThrowsError(try client.saveBedSize(travelX: 300, travelY: 180, machine: .ta4, stepsX: 79))
        XCTAssertTrue(grbl.lines.allSatisfy { $0 == "$$" }, "no writes, motion or homing with a pressed switch")
        XCTAssertEqual(grbl.homingCycles, 0)
    }

    func testMeasurementUsesTheSettledPositionOfEveryEarlierJog() throws {
        let grbl = SimulatedPlotter()
        let client = try connect(grbl)
        defer { client.disconnect() }
        _ = try client.prepareHoming()
        try client.homeXY(machine: .ta4)
        try client.setWorkZero()
        grbl.set("$20", 1)
        let start = try client.beginBedMeasurement(machine: .ta4)
        XCTAssertTrue(start.guardWasOn)
        XCTAssertEqual(start.settings["$20"], 0)
        try client.jog(dx: 10, dy: 0, feed: 2_000, machine: .ta4)
        let home = try client.jogWhileMeasuring(dx: -10, dy: 0, feed: 2_000)
        let again = try client.jogWhileMeasuring(dx: -10, dy: 0, feed: 2_000)
        XCTAssertEqual(home.activity, .idle)
        XCTAssertEqual(home.wpos.x, 0, accuracy: 0.001)
        XCTAssertEqual(again.wpos.x, 0, accuracy: 0.001)
        XCTAssertEqual(grbl.lines.filter { $0.contains("X-10.000") }.count, 1)
        grbl.limitPins = "X"
        XCTAssertThrowsError(try client.jogWhileMeasuring(dx: 10, dy: 0, feed: 2_000))
        XCTAssertEqual(grbl.machinePosition.x, grbl.workOffset.x, accuracy: 0.001)
    }

    func testSwitchPressedWhileLiftingStopsTheRehomeAndRestoresTravel() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$20", 1)
        let client = try connect(grbl)
        defer { client.disconnect() }
        client.onConsole = { line in
            if line.hasPrefix("> $J=G90 G21 Z") { grbl.limitPins = "X" }
        }
        XCTAssertThrowsError(try client.saveBedSize(travelX: 295, travelY: 180, machine: .ta4))
        XCTAssertTrue(grbl.lines.contains("$130=295"))
        XCTAssertEqual(grbl.homingCycles, 0)
        XCTAssertEqual(grbl.setting("$130"), 390)
        XCTAssertEqual(grbl.setting("$131"), 200)
        XCTAssertEqual(grbl.setting("$20"), 1)
    }

    // MARK: Saving the bed size

    func testRefusedSecondDimensionRestoresTheFirstDimensionScaleAndGuard() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$20", 1)
        grbl.refuses = ["$131"]
        let client = try connect(grbl)
        defer { client.disconnect() }
        XCTAssertThrowsError(try client.saveBedSize(
            travelX: 295, travelY: 215, machine: .ta4, stepsX: 78.4, stepsY: 82.7
        ))
        XCTAssertEqual(grbl.setting("$130"), 390)
        XCTAssertEqual(grbl.setting("$131"), 200)
        XCTAssertEqual(grbl.setting("$100"), 80)
        XCTAssertEqual(grbl.setting("$101"), 80)
        XCTAssertEqual(grbl.setting("$20"), 1)
        XCTAssertEqual(grbl.lines.last, "$$", "the restored settings are read back")
        XCTAssertEqual(grbl.homingCycles, 0)
    }

    func testFailedSaveAfterMeasuringRestoresTheOriginalGuard() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$20", 1)
        let client = try connect(grbl)
        defer { client.disconnect() }
        let start = try client.beginBedMeasurement(machine: .ta4)
        grbl.forgets = ["$130"]
        XCTAssertThrowsError(try client.saveBedSize(
            travelX: 295, travelY: 180, machine: .ta4, guardWasOn: start.guardWasOn
        ))
        XCTAssertEqual(grbl.setting("$20"), 1)
        XCTAssertEqual(grbl.setting("$131"), 200)
        XCTAssertEqual(grbl.homingCycles, 0)
    }

    /// A stock build lets nothing rise above the height the pen had at power-up, so its
    /// soft limits refuse the pen. They are tried, and switched off again.
    func testOnAPlotterWhoseGuardStopsThePenTheGuardIsLeftOff() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$23", 3)
        grbl.set("$20", 1)
        let client = try connect(grbl)
        defer { client.disconnect() }

        let result = try client.saveBedSize(
            travelX: 285, travelY: 190, machine: profile(grbl, forcesOrigin: false)
        )
        XCTAssertFalse(result.guardOn)
        XCTAssertTrue(result.guardStopsPen)
        XCTAssertEqual(grbl.setting("$20"), 0)
        XCTAssertEqual(result.settings["$20"], 0)
        XCTAssertEqual(grbl.setting("$130"), 285)
        XCTAssertEqual(grbl.setting("$131"), 190)
        XCTAssertEqual(grbl.setting("$22"), 1)
        XCTAssertEqual(alarms(client), [], "a refused pen jog locks nothing")

        // Home was found with the new size, and work zero is at the home corner.
        XCTAssertEqual(grbl.homingCycles, 1)
        XCTAssertEqual(grbl.machinePosition.x, -284, accuracy: 0.001)
        XCTAssertEqual(grbl.machinePosition.y, -189, accuracy: 0.001)
        XCTAssertEqual(grbl.workOffset.x, -284, accuracy: 0.001)
        XCTAssertEqual(grbl.workOffset.y, -189, accuracy: 0.001)
        XCTAssertEqual(result.homed.wpos.x, 0, accuracy: 0.001)
        XCTAssertEqual(result.homed.wpos.y, 0, accuracy: 0.001)
        XCTAssertTrue(result.homed.sawMPos)

        // The pen works afterwards.
        try client.liftPen(.ta4)
        XCTAssertEqual(grbl.machinePosition.z, MachineProfile.ta4.penUpZ, accuracy: 0.001)
    }

    func testOnAPlotterWhoseGuardAllowsThePenTheGuardIsLeftOn() throws {
        let grbl = SimulatedPlotter()
        grbl.homingForcesOrigin = true
        grbl.set("$23", 7)
        let client = try connect(grbl)
        defer { client.disconnect() }

        let result = try client.saveBedSize(
            travelX: 285, travelY: 190, machine: profile(grbl, forcesOrigin: true)
        )
        XCTAssertTrue(result.guardOn)
        XCTAssertFalse(result.guardStopsPen)
        XCTAssertEqual(grbl.setting("$20"), 1)
        XCTAssertEqual(grbl.machinePosition.z, MachineProfile.ta4.penUpZ, accuracy: 0.001, "the pen was raised as the test")
        XCTAssertEqual(alarms(client), [])

        // The guard now holds the pen to the bed that was saved.
        XCTAssertThrowsError(try client.liftPenThenJog(dx: 300, dy: 0, feed: 3_000, machine: .ta4)) { error in
            guard case GRBLClientError.rejected(_, let reply) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(GRBLCodes.number(in: reply), 15)
        }
    }

    /// Right after the far corner was measured the head stands beyond the size that is
    /// saved, and on a stock build the position it holds was counted from the old size.
    func testSavingFromTheFarCornerFindsHomeAgain() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$23", 3)
        let client = try connect(grbl)
        defer { client.disconnect() }
        let before = profile(grbl, forcesOrigin: false)
        try client.homeXY(machine: before)
        try client.setWorkZero()
        XCTAssertEqual(grbl.machinePosition.x, -389, accuracy: 0.001)

        try client.liftPenThenJog(dx: 300.4, dy: 195.8, feed: 3_000, machine: before)
        let result = try client.saveBedSize(travelX: 300, travelY: 195, machine: before)

        XCTAssertEqual(grbl.homingCycles, 2)
        XCTAssertEqual(grbl.machinePosition.x, -299, accuracy: 0.001, "counted from the new size")
        XCTAssertEqual(grbl.machinePosition.y, -194, accuracy: 0.001)
        XCTAssertEqual(result.homed.wpos.x, 0, accuracy: 0.001)
        XCTAssertEqual(result.homed.wpos.y, 0, accuracy: 0.001)
        XCTAssertEqual(alarms(client), [])
    }

    /// The guard is never on while home is being looked for, and stays off when it is
    /// not found: a size that was not confirmed protects nothing.
    func testWhenHomeIsNotFoundTheGuardStaysOff() throws {
        let grbl = SimulatedPlotter()
        grbl.homingForcesOrigin = true
        grbl.set("$23", 7)
        grbl.set("$20", 1)
        grbl.homingOutcome = .findsNoSwitch
        let client = try connect(grbl)
        defer { client.disconnect() }

        XCTAssertThrowsError(
            try client.saveBedSize(travelX: 285, travelY: 190, machine: profile(grbl, forcesOrigin: true))
        ) { error in
            guard case GRBLClientError.alarm = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(grbl.setting("$20"), 0)
        let homing = try XCTUnwrap(grbl.lines.firstIndex(of: "$H"))
        XCTAssertFalse(grbl.lines[homing...].contains("$20=1"))
    }

    func testASizeThePlotterDoesNotKeepIsReported() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$23", 3)
        grbl.forgets = ["$130"]
        let client = try connect(grbl)
        defer { client.disconnect() }
        XCTAssertThrowsError(
            try client.saveBedSize(travelX: 285, travelY: 190, machine: profile(grbl, forcesOrigin: false))
        ) { error in
            guard case GRBLClientError.notApplied = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(grbl.lines.contains("$H"), "nothing moves on a size that did not take")
    }

    // MARK: Tracing the edge

    func testTheEdgeIsTracedFromHomeAndBackInsideTheGuard() throws {
        let grbl = SimulatedPlotter()
        grbl.homingForcesOrigin = true
        grbl.set("$23", 7)
        let client = try connect(grbl)
        defer { client.disconnect() }
        _ = try client.saveBedSize(travelX: 285, travelY: 190, machine: profile(grbl, forcesOrigin: true))

        try client.traceBedEdge(machine: profile(grbl, forcesOrigin: true))
        let jogs = grbl.lines.filter { $0.hasPrefix("$J=G53") }
        XCTAssertEqual(jogs.count, 5)
        XCTAssertTrue(jogs[0].contains("X1.000 Y1.000"))
        XCTAssertTrue(jogs[1].contains("X284.000 Y1.000"))
        XCTAssertTrue(jogs[2].contains("X284.000 Y189.000"))
        XCTAssertTrue(jogs[3].contains("X1.000 Y189.000"))
        XCTAssertTrue(jogs[4].contains("X1.000 Y1.000"))
        XCTAssertEqual(grbl.machinePosition.x, 1, accuracy: 0.001)
        XCTAssertEqual(grbl.machinePosition.y, 1, accuracy: 0.001)
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("error:") })
    }

    /// A stock build counts back from the saved size: home is at the low edge there too.
    func testOnAStockBuildTheEdgeStartsAtTheLowCorner() {
        var machine = MachineProfile.ta4
        machine.travelX = 285
        machine.travelY = 190
        machine.homingDirInvertMask = 3
        machine.homingForcesOrigin = false
        let envelope = try? XCTUnwrap(machine.travelEnvelope)
        let corners = GRBLClient.edgeCorners(of: envelope ?? PlotBounds(minX: 0, minY: 0, maxX: 0, maxY: 0), machine: machine, inset: 1)
        XCTAssertEqual(corners.first, PlotPoint(x: -284, y: -189))
        XCTAssertEqual(corners[2], PlotPoint(x: -1, y: -1))
        XCTAssertEqual(corners.last, corners.first)
    }

    func testTheEdgeIsNotTracedOnALockedPlotter() throws {
        let grbl = SimulatedPlotter()
        let client = try connect(grbl)
        defer { client.disconnect() }
        grbl.putInAlarm()
        XCTAssertThrowsError(try client.traceBedEdge(machine: profile(grbl, forcesOrigin: false))) { error in
            guard case GRBLClientError.notReady = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(grbl.lines.contains { $0.hasPrefix("$J=") })
    }

    // MARK: Ruler lines

    func testTwoLinesOfAKnownLengthAreDrawnFromNearHome() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$23", 3)
        let client = try connect(grbl)
        defer { client.disconnect() }
        let machine = profile(grbl, forcesOrigin: false)
        try client.homeXY(machine: machine)
        try client.setWorkZero()
        let sent = grbl.lines.count

        try client.drawRulerLines(machine: machine, length: 100)
        let lines = Array(grbl.lines[sent...]).filter { $0.hasPrefix("$J=") }
        XCTAssertEqual(lines.count, 7)
        XCTAssertTrue(lines[0].contains("Z5.000"), "pen up first")
        XCTAssertTrue(lines[1].contains("G90") && lines[1].contains("X10.000 Y10.000"))
        XCTAssertTrue(lines[2].contains("Z1.250"), "pen down fast to a millimetre above")
        XCTAssertTrue(lines[3].contains("Z0.250") && lines[3].contains("F300.000"), "then slowly")
        XCTAssertTrue(lines[4].contains("G91") && lines[4].contains("X100.000"))
        XCTAssertTrue(lines[5].contains("G91") && lines[5].contains("Y100.000"))
        XCTAssertTrue(lines[6].contains("Z5.000"), "pen up at the end")

        let work = grbl.machinePosition - grbl.workOffset
        XCTAssertEqual(work.x, 110, accuracy: 0.001)
        XCTAssertEqual(work.y, 110, accuracy: 0.001)
        XCTAssertEqual(work.z, machine.penUpZ, accuracy: 0.001)
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("error:") })
    }

    /// A line the plotter's guard refuses must not leave the pen on the paper.
    func testARefusedLineLeavesThePenUp() throws {
        let grbl = SimulatedPlotter()
        grbl.homingForcesOrigin = true
        grbl.set("$23", 7)
        let client = try connect(grbl)
        defer { client.disconnect() }
        _ = try client.saveBedSize(travelX: 150, travelY: 60, machine: profile(grbl, forcesOrigin: true))
        let machine = profile(grbl, forcesOrigin: true)

        XCTAssertThrowsError(try client.drawRulerLines(machine: machine, length: 100)) { error in
            guard case GRBLClientError.rejected(_, let reply) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(GRBLCodes.number(in: reply), 15)
        }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, abs(grbl.machinePosition.z - machine.penUpZ) > 0.001 {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(grbl.machinePosition.z, machine.penUpZ, accuracy: 0.001)
        XCTAssertEqual(alarms(client), [])
    }
}
