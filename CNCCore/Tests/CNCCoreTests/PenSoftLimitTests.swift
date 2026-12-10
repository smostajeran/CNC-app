import XCTest
@testable import CNCCore

/// GRBL's soft limits cover the pen axis, which is never homed. What the app does once
/// the plotter has refused a pen lift because of them.
final class PenSoftLimitTests: XCTestCase {
    private let job = "G21\nG90\nG0 Z5\nG0 X10 Y10\nG1 Z0 F1500\nG1 X40 Y10\nG0 Z5\n"

    private func assess(_ profile: MachineProfile) -> JobPreflightReport {
        JobPreflight.assess(
            gcode: job,
            profile: profile,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true,
            requireSoftLimits: true
        )
    }

    // MARK: The rule for starting a job

    func testSoftLimitsAreRequiredUntilThePlotterRefusesThePenBecauseOfThem() {
        var profile = MachineProfile.ta4
        XCTAssertFalse(profile.softLimitsSetForPlotting)
        XCTAssertFalse(assess(profile).okToStart, "off, and nothing says they must be")

        profile.softLimitsEnabled = true
        XCTAssertTrue(profile.softLimitsSetForPlotting)
        XCTAssertTrue(assess(profile).okToStart)

        profile.softLimitsBlockPenLift = true
        XCTAssertFalse(profile.softLimitsSetForPlotting)
        let blocked = assess(profile)
        XCTAssertFalse(blocked.okToStart, "the pen cannot rise while they are on")
        XCTAssertEqual(
            blocked.issues.first { $0.severity == .error }?.message,
            JobPreflight.softLimitsBlockPenMessage
        )

        profile.softLimitsEnabled = false
        XCTAssertTrue(profile.softLimitsSetForPlotting)
        XCTAssertTrue(assess(profile).okToStart, assess(profile).issues.map(\.message).joined(separator: " | "))
    }

    /// With soft limits off the plotter no longer stops a move beyond its travel, so
    /// the app's own check of the job against the bed must still hold.
    func testAJobBeyondTheBedIsStillRefusedWithSoftLimitsOff() {
        var profile = MachineProfile.ta4
        profile.softLimitsBlockPenLift = true
        profile.softLimitsEnabled = false
        profile.homingDirInvertMask = 3
        profile.homingForcesOrigin = true

        var status = GRBLStatus()
        status.state = "Idle"
        status.sawMPos = true
        status.sawWCO = true
        let beyond = JobPreflight.assess(
            gcode: "G21\nG90\nG0 X10 Y10\nG1 X\(Int(profile.travelX) + 20) Y10 F1500\n",
            profile: profile,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true,
            status: status,
            requireSoftLimits: true
        )
        XCTAssertFalse(beyond.okToStart)
        XCTAssertTrue(beyond.issues.contains { $0.severity == .error && $0.message.contains("exceed bed") })

        // A work offset that pushes a job of the right size past the end of the bed.
        status.wco = SIMD3(profile.travelX - 20, 0, 0)
        status.mpos = status.wco
        let shifted = JobPreflight.assess(
            gcode: "G21\nG90\nG0 X10 Y10\nG1 X60 Y10 F1500\n",
            profile: profile,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true,
            status: status,
            requireSoftLimits: true
        )
        XCTAssertFalse(shifted.okToStart)
        XCTAssertTrue(shifted.issues.contains { $0.severity == .error && $0.message.contains("work offset") })
    }

    func testTheProfileRemembersARefusedPenLift() throws {
        var profile = MachineProfile.ta4
        profile.softLimitsBlockPenLift = true
        let decoded = try JSONDecoder().decode(MachineProfile.self, from: JSONEncoder().encode(profile))
        XCTAssertTrue(decoded.softLimitsBlockPenLift)

        // A profile saved by an earlier build has no such entry.
        let old = try JSONDecoder().decode(MachineProfile.self, from: Data(#"{"name":"TA-4","softLimitsEnabled":true}"#.utf8))
        XCTAssertFalse(old.softLimitsBlockPenLift)
        XCTAssertTrue(old.softLimitsSetForPlotting)
    }

    func testFramingFollowsTheSameRule() {
        var inputs = WorkspaceInputs()
        inputs.link = .connected
        inputs.controllerResponded = true
        inputs.motorPowerConfirmed = true
        inputs.homed = true
        inputs.penRaised = true
        inputs.artwork = ArtworkSummary(
            fileName: "Chart.svg",
            layers: [PenLayerSummary(name: "Pen 1", penName: "Fineliner", passes: 1)]
        )
        inputs.fit = .fits

        XCTAssertFalse(Workspace.canFrame(inputs), "soft limits off")
        inputs.softLimitsEnabled = true
        XCTAssertTrue(Workspace.canFrame(inputs))

        inputs.softLimitsBlockPen = true
        XCTAssertFalse(Workspace.canFrame(inputs))
        let screen = Workspace.check(inputs)
        let details = screen.checklist.map { $0.detail }
        XCTAssertTrue(details.contains("The plotter's edge guard stops the pen from lifting."), details.joined(separator: " | "))
        XCTAssertEqual(screen.bar.detail, "Turn the edge guard off in Move & calibrate › Set up before framing.")

        inputs.softLimitsEnabled = false
        XCTAssertTrue(Workspace.canFrame(inputs))
    }

    // MARK: Lifting the pen and waiting for it

    func testLiftPenWaitsForTheMovesBeforeItAndForTheLiftItself() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.3
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        defer { client.disconnect() }

        try client.sendManualLine("G90 G0 X-10 Y-10")
        try client.sendManualLine("G1 X-20 F1500")
        try client.liftPen(.ta4)

        XCTAssertEqual(grbl.machinePosition, SIMD3(-20, -10, 5), "back only when the pen is up")
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("error:") })
    }

    func testLiftPenReportsARefusalAndLeavesThePlotterUnlocked() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$20", 1)
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        defer { client.disconnect() }

        XCTAssertThrowsError(try client.liftPen(.ta4)) { error in
            XCTAssertEqual(error as? GRBLClientError, .penLiftRefused(height: 5))
        }
        XCTAssertFalse(client.consoleLines.contains { $0.hasPrefix("ALARM") })
        XCTAssertNoThrow(try client.jog(dx: -5, dy: 0, feed: 2_000, machine: .ta4))
    }
}
