import XCTest
@testable import CNCCore

/// The simulated plotter as a person uses it in place of a real one: its moves take the
/// time their distance and speed say, the head travels, and a sheet records the ink.
final class PlotterSimulatorTests: XCTestCase {
    private func plotter() throws -> SimulatedPlotter {
        let sim = SimulatedPlotter.bachin3CTA4()
        try sim.open(path: SimulatedLink.path, baudRate: 115_200)
        return sim
    }

    private func send(_ sim: SimulatedPlotter, _ lines: String...) throws {
        for line in lines { try sim.write(Data((line + "\n").utf8)) }
    }

    /// The state word of a fresh status report.
    private func state(_ sim: SimulatedPlotter) throws -> String {
        _ = try sim.read(maxLength: 65_536, timeout: 0)
        try sim.write(Data([GRBLRealtime.status]))
        let text = String(decoding: try sim.read(maxLength: 65_536, timeout: 0), as: UTF8.self)
        guard let open = text.lastIndex(of: "<") else { return "" }
        return String(text[text.index(after: open)...].prefix { $0 != "|" && $0 != ">" })
    }

    // MARK: Which plotter it is

    func testItIsSetUpAsTheBachin3CTA4() throws {
        let sim = try plotter()
        // The plotter's own axes: its short rail is X, its long rail is Y.
        XCTAssertEqual(sim.setting("$130"), 199)
        XCTAssertEqual(sim.setting("$131"), 298)
        XCTAssertEqual(sim.setting("$20"), 1)
        XCTAssertEqual(sim.setting("$22"), 1)
        XCTAssertEqual(sim.setting("$110"), 5000)
        XCTAssertEqual(sim.workOffset.z, -5)
        XCTAssertEqual(sim.timing, .realistic)
        // It wakes unlocked and unhomed, as the real one does.
        XCTAssertEqual(try state(sim), "Idle")
    }

    func testItsProfileIsACommissionedBachin3CTA4InBedAxes() {
        let profile = MachineProfile.simulatedBachin3CTA4
        XCTAssertEqual(profile.travelX, 298)
        XCTAssertEqual(profile.travelY, 199)
        XCTAssertTrue(profile.axesSwapped)
        XCTAssertTrue(profile.penUpAtPowerOn)
        XCTAssertTrue(profile.commissioningComplete)
        XCTAssertTrue(profile.homingEnabled)
        XCTAssertTrue(profile.softLimitsEnabled)
        XCTAssertEqual(profile.homingForcesOrigin, true)
        XCTAssertEqual(profile.penUpZ, 5)
        XCTAssertEqual(profile.penDownZ, 0)
    }

    func testTheLinkOpensTheSimulatedPlotterByItsAddress() throws {
        let sim = SimulatedPlotter.bachin3CTA4()
        let link = LinkTransport(simulated: sim)
        XCTAssertTrue(SimulatedLink.isSimulated(SimulatedLink.path))
        XCTAssertFalse(SimulatedLink.isSimulated("/dev/cu.usbserial-210"))
        XCTAssertFalse(SimulatedLink.isSimulated(PlotterEndpoint.scheme + "192.168.4.1:23"))
        try link.open(path: SimulatedLink.path, baudRate: 115_200)
        XCTAssertTrue(sim.isOpen)
        XCTAssertTrue(link.isOpen)
        try link.write(Data("G1 X10 F3000\n".utf8))
        XCTAssertEqual(sim.lines, ["G1 X10 F3000"])
        link.close()
        XCTAssertFalse(sim.isOpen)
    }

    func testThePlainSimulatedPlotterKeepsItsFixedTimingAndNoSheet() throws {
        let sim = SimulatedPlotter()
        sim.homingForcesOrigin = true
        sim.set("$23", 7)
        try sim.open(path: "x", baudRate: 115_200)
        XCTAssertEqual(sim.timing, .fixed)
        try send(sim, "G1 Z-1 F300", "G1 X30 F3000")
        // The head is where the last move ends as soon as it is planned.
        XCTAssertEqual(sim.headPosition.x, 30)
        sim.skip(5)
        XCTAssertTrue(sim.ink.isEmpty)
    }

    // MARK: Time

    func testAMoveTakesItsDistanceOverItsFeed() throws {
        let sim = try plotter()
        // 30 mm at 3000 mm/min is 0.6 s.
        try send(sim, "G1 X30 F3000")
        sim.skip(0.3)
        XCTAssertEqual(sim.headPosition.x, 15, accuracy: 1)
        XCTAssertEqual(try state(sim), "Run")
        sim.skip(0.4)
        XCTAssertEqual(sim.headPosition.x, 30)
        XCTAssertEqual(try state(sim), "Idle")
    }

    func testARapidRunsAtThePlottersTopSpeed() throws {
        let sim = try plotter()
        // 50 mm at $110 = 5000 mm/min is 0.6 s.
        try send(sim, "G0 X50")
        sim.skip(0.3)
        XCTAssertEqual(sim.headPosition.x, 25, accuracy: 1.5)
        sim.skip(0.4)
        XCTAssertEqual(sim.headPosition.x, 50)
    }

    func testAFeedAboveThePlottersTopSpeedIsCapped() throws {
        let sim = try plotter()
        try send(sim, "G1 X50 F20000")
        sim.skip(0.3)
        XCTAssertEqual(sim.headPosition.x, 25, accuracy: 1.5)
    }

    func testThePenLiftTakesItsTimeToo() throws {
        let sim = try plotter()
        // Work Z 5 is machine 0. Down 5 mm at 300 mm/min is 1 s.
        try send(sim, "G1 Z0 F300")
        sim.skip(0.5)
        XCTAssertEqual(sim.headPosition.z, -2.5, accuracy: 0.1)
        sim.skip(0.6)
        XCTAssertEqual(sim.headPosition.z, -5)
    }

    func testAJogTravelsAtItsOwnFeed() throws {
        let sim = try plotter()
        // 10 mm at 1200 mm/min is 0.5 s.
        try send(sim, "$J=G91 X10 F1200")
        sim.skip(0.25)
        XCTAssertEqual(sim.headPosition.x, 5, accuracy: 0.5)
        XCTAssertEqual(try state(sim), "Jog")
        sim.skip(0.3)
        XCTAssertEqual(sim.headPosition.x, 10)
    }

    func testStatusReportsFollowTheHeadAsItTravels() throws {
        let sim = try plotter()
        try send(sim, "G1 X30 F3000")
        sim.skip(0.3)
        _ = try sim.read(maxLength: 65_536, timeout: 0)
        try sim.write(Data([GRBLRealtime.status]))
        let text = String(decoding: try sim.read(maxLength: 65_536, timeout: 0), as: UTF8.self)
        let mpos = text.components(separatedBy: "MPos:").last?.components(separatedBy: ",").first
        XCTAssertEqual(Double(mpos ?? "") ?? -1, 15, accuracy: 1)
    }

    func testFasterSpeedShortensTheWait() throws {
        let slow = try plotter()
        try send(slow, "G1 X160 F3000")
        Thread.sleep(forTimeInterval: 0.3)
        // 3.2 s of travel: barely begun.
        XCTAssertLessThan(slow.headPosition.x, 30)

        let fast = try plotter()
        fast.speed = 16
        try send(fast, "G1 X160 F3000")
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(fast.headPosition.x, 160)
        XCTAssertEqual(try state(fast), "Idle")
    }

    func testChangingSpeedMidMoveKeepsTheHeadWhereItIs() throws {
        let sim = try plotter()
        try send(sim, "G1 X60 F3000")
        sim.skip(0.3)
        sim.speed = 16
        XCTAssertEqual(sim.headPosition.x, 15, accuracy: 2)
        sim.speed = 1
        sim.skip(1)
        XCTAssertEqual(sim.headPosition.x, 60)
    }

    func testAHoldStopsTheHeadAndAResumeCarriesOn() throws {
        let sim = try plotter()
        try send(sim, "G1 X60 F3000")
        sim.skip(0.3)
        try sim.write(Data([GRBLRealtime.feedHold]))
        sim.skip(5)
        XCTAssertEqual(sim.headPosition.x, 15, accuracy: 1)
        XCTAssertEqual(try state(sim), "Hold:0")
        try sim.write(Data([GRBLRealtime.cycleStart]))
        sim.skip(0.3)
        XCTAssertEqual(sim.headPosition.x, 30, accuracy: 1.5)
        sim.skip(1)
        XCTAssertEqual(sim.headPosition.x, 60)
    }

    func testAResetMidMoveLeavesTheHeadWhereItStopped() throws {
        let sim = try plotter()
        try send(sim, "G1 X60 F3000")
        sim.skip(0.3)
        try sim.write(Data([GRBLRealtime.softReset]))
        sim.skip(5)
        XCTAssertEqual(sim.headPosition.x, 15, accuracy: 1)
        XCTAssertEqual(sim.machinePosition.x, 15, accuracy: 1)
        XCTAssertEqual(try state(sim), "Alarm")
    }

    func testAnAlarmStopsTheHeadWhereItIs() throws {
        let sim = try plotter()
        try send(sim, "G1 X60 F3000")
        sim.skip(0.3)
        sim.putInAlarm()
        sim.skip(5)
        XCTAssertEqual(sim.headPosition.x, 15, accuracy: 1)
        XCTAssertEqual(try state(sim), "Alarm")
    }

    func testItReadsOnlyAsFarAheadAsItsPlannerHolds() throws {
        let sim = try plotter()
        for step in 1...60 { try send(sim, "G1 X\(step) F600") }
        // 60 moves of 0.1 s each: most of them are still waiting to be read.
        XCTAssertGreaterThan(sim.unreadLines.count, 30)
        sim.skip(1)
        XCTAssertGreaterThan(sim.unreadLines.count, 10)
        sim.skip(10)
        XCTAssertTrue(sim.unreadLines.isEmpty)
        XCTAssertEqual(sim.headPosition.x, 60)
    }

    func testFindingHomeTakesLongerFromFurtherAway() throws {
        let sim = try plotter()
        try send(sim, "G0 X150 Y200")
        sim.skip(10)
        try send(sim, "$H")
        sim.skip(1)
        XCTAssertEqual(sim.machinePosition.x, 150, "home is not found within a second from 200 mm away")
        sim.skip(20)
        XCTAssertEqual(sim.machinePosition.x, 0)
        XCTAssertEqual(sim.machinePosition.y, 0)
        XCTAssertEqual(try state(sim), "Idle")
    }

    // MARK: The sheet

    func testAStrokeWithThePenOnThePaperLeavesInk() throws {
        let sim = try plotter()
        try send(sim, "G0 X10 Y10", "G1 Z0.3 F300", "G1 X40 F3000", "G0 Z5", "G0 X0 Y0")
        sim.skip(30)
        XCTAssertEqual(sim.ink, [[SIMD2(10, 10), SIMD2(40, 10)]])
    }

    func testInkAppearsAsTheStrokeIsDrawn() throws {
        let sim = try plotter()
        try send(sim, "G1 Z0.3 F3000", "G1 X30 F3000")
        // The pen is down after 0.094 s; the stroke takes 0.6 s.
        sim.skip(0.394)
        XCTAssertEqual(sim.ink.count, 1)
        XCTAssertEqual(sim.ink.first?.first, SIMD2(0, 0))
        XCTAssertEqual(sim.ink.first?.last?.x ?? 0, 15, accuracy: 1.5)
        sim.skip(1)
        XCTAssertEqual(sim.ink, [[SIMD2(0, 0), SIMD2(30, 0)]])
    }

    func testAPenHeldAboveThePaperLeavesNothing() throws {
        let sim = try plotter()
        try send(sim, "G1 Z1 F300", "G1 X40 F3000")
        sim.skip(30)
        XCTAssertTrue(sim.ink.isEmpty)
    }

    func testATravelMoveWithThePenLeftDownDrawsALine() throws {
        let sim = try plotter()
        try send(sim, "G1 Z0 F300", "G0 X40 Y20")
        sim.skip(30)
        XCTAssertEqual(sim.ink, [[SIMD2(0, 0), SIMD2(40, 20)]])
    }

    func testStrokesJoinUntilThePenLifts() throws {
        let sim = try plotter()
        try send(
            sim,
            "G1 Z0.3 F300", "G1 X20 F3000", "G1 Y20", "G0 Z5",
            "G0 X50 Y50", "G1 Z0.3 F300", "G1 X60 F3000", "G0 Z5"
        )
        sim.skip(60)
        XCTAssertEqual(sim.ink, [
            [SIMD2(0, 0), SIMD2(20, 0), SIMD2(20, 20)],
            [SIMD2(50, 50), SIMD2(60, 50)],
        ])
    }

    func testThePaperIsWhereThePenWasSeated() throws {
        let sim = try plotter()
        // Seated with the lift held 2 mm up: the tip touches there, not lower.
        try send(sim, "G1 Z2 F300")
        sim.skip(5)
        sim.seatPen()
        try send(sim, "G1 X40 F3000", "G1 Z3 F300", "G1 X80 F3000")
        sim.skip(30)
        XCTAssertEqual(sim.ink, [[SIMD2(0, 0), SIMD2(40, 0)]])
    }

    func testWithNoPenFittedNothingIsDrawn() throws {
        let sim = try plotter()
        sim.removePen()
        try send(sim, "G1 Z0 F300", "G1 X40 F3000")
        sim.skip(30)
        XCTAssertTrue(sim.ink.isEmpty)
    }

    func testAFreshSheetIsBlank() throws {
        let sim = try plotter()
        try send(sim, "G1 Z0 F300", "G1 X40 F3000")
        sim.skip(30)
        XCTAssertFalse(sim.ink.isEmpty)
        let before = sim.inkRevision
        sim.loadFreshSheet()
        XCTAssertTrue(sim.ink.isEmpty)
        XCTAssertNotEqual(sim.inkRevision, before)
    }

    func testTheInkSurvivesAResetAndASwitchOff() throws {
        let sim = try plotter()
        try send(sim, "G1 Z0 F3000", "G1 X60 F3000")
        sim.skip(0.4)
        // Stopped part-way: the line ends where the head stopped.
        try sim.write(Data([GRBLRealtime.softReset]))
        sim.skip(5)
        XCTAssertEqual(sim.ink.count, 1)
        XCTAssertEqual(sim.ink.first?.last?.x ?? 0, 15, accuracy: 2)
        sim.powerCycle()
        XCTAssertEqual(sim.ink.count, 1)
    }
}
