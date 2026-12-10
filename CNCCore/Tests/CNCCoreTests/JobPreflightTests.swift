import XCTest
@testable import CNCCore

final class JobPreflightTests: XCTestCase {
    func testParserTracksBoundsAndPenChange() {
        let gcode = """
        G21
        G90
        G0 Z5
        G0 X10 Y10
        G1 Z0 F1500
        G1 X50 Y10
        M0
        G1 X50 Y40
        G0 Z5
        """
        let parse = GCodeParser.parse(gcode)
        XCTAssertEqual(parse.penChangeCount, 1)
        XCTAssertEqual(parse.bounds.minX, 10, accuracy: 0.01)
        XCTAssertEqual(parse.bounds.maxX, 50, accuracy: 0.01)
        XCTAssertEqual(parse.bounds.maxY, 40, accuracy: 0.01)
        XCTAssertFalse(parse.plotJob.commands.isEmpty)
    }

    func testPreflightRejectsOutOfBounds() {
        let gcode = """
        G21
        G90
        G0 X0 Y0
        G1 X500 Y10 F1000
        """
        let report = JobPreflight.assess(gcode: gcode, profile: .ta4, workZeroKnown: true)
        XCTAssertFalse(report.okToStart)
        XCTAssertTrue(report.issues.contains { $0.severity == .error && $0.message.contains("exceed") })
    }

    func testPreflightAllowsInBedJob() {
        let gcode = """
        G21
        G90
        G0 Z5
        G0 X10 Y10
        G1 Z0 F1500
        G1 X20 Y10
        G0 Z5
        """
        var profile = Self.originAtHome
        profile.softLimitsEnabled = true
        let report = JobPreflight.assess(
            gcode: gcode,
            profile: profile,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true,
            machinePosition: SIMD3(0, 0, 0),
            workPosition: SIMD3(0, 0, 0),
            requireSoftLimits: true
        )
        XCTAssertTrue(report.okToStart)
    }

    func testPreflightBlocksStartWithoutHome() {
        let gcode = """
        G21
        G90
        G0 X10 Y10
        """
        let report = JobPreflight.assess(
            gcode: gcode,
            profile: .ta4,
            machineState: "Idle",
            requireHomed: true,
            isHomed: false
        )
        XCTAssertFalse(report.okToStart)
        XCTAssertTrue(report.issues.contains { $0.message.contains("Find home") })
    }

    func testPreflightBlocksWhenWorkOffsetPushesPastTravel() {
        // Work path fits 390×200, but G54 origin at machine (100,50) pushes max Y to 210.
        let gcode = """
        G21
        G90
        G0 X10 Y10
        G1 X50 Y160 F1000
        """
        var profile = Self.originAtHome
        profile.softLimitsEnabled = true
        let report = JobPreflight.assess(
            gcode: gcode,
            profile: profile,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true,
            machinePosition: SIMD3(100, 50, 0),
            workPosition: SIMD3(0, 0, 0),
            requireSoftLimits: true
        )
        XCTAssertFalse(report.okToStart)
        XCTAssertTrue(report.issues.contains { $0.message.contains("work offset") })
    }

    func testPreflightBlocksWhenSoftLimitsOff() {
        let gcode = """
        G21
        G90
        G0 X10 Y10
        """
        var profile = MachineProfile.ta4
        profile.softLimitsEnabled = false
        let report = JobPreflight.assess(
            gcode: gcode,
            profile: profile,
            machineState: "Idle",
            requireHomed: true,
            isHomed: true,
            requireSoftLimits: true
        )
        XCTAssertFalse(report.okToStart)
        XCTAssertTrue(report.issues.contains { $0.message.contains("Bed size step") })
    }

    func testMotionSafetyMachineBounds() {
        let work = PlotBounds(minX: 0, minY: 0, maxX: 100, maxY: 80)
        let machine = MotionSafety.machineBounds(workBounds: work, offsetX: 20, offsetY: 10)
        XCTAssertEqual(machine.minX, 20, accuracy: 0.001)
        XCTAssertEqual(machine.maxY, 90, accuracy: 0.001)
        XCTAssertTrue(MotionSafety.fits(machine, envelope: PlotBounds(minX: 0, minY: 0, maxX: 390, maxY: 200)))
        XCTAssertFalse(MotionSafety.fits(machine, envelope: PlotBounds(minX: 0, minY: 0, maxX: 390, maxY: 85)))
        XCTAssertFalse(MotionSafety.fits(machine, envelope: PlotBounds(minX: -390, minY: -200, maxX: 0, maxY: 0)))
    }

    // MARK: GRBL's own travel rule

    /// A plotter whose firmware makes the homed corner machine zero and homes to the low
    /// end of X and Y: machine positions run from 0 up to the travel.
    private static var originAtHome: MachineProfile {
        var profile = MachineProfile.ta4
        profile.homingDirInvertMask = 3
        profile.homingForcesOrigin = true
        return profile
    }

    private func assess(_ profile: MachineProfile, report: String, gcode: String = "G21\nG90\nG0 Z5\nG0 X10 Y10\nG1 Z0 F1500\nG1 X150 Y100\nG0 Z5\n") -> JobPreflightReport {
        JobPreflight.assess(
            gcode: gcode,
            profile: profile,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true,
            status: GRBLStatus.parse(report)!,
            requireSoftLimits: true
        )
    }

    func testTravelEnvelopeFollowsGRBLsSoftLimitRule() {
        func envelope(_ mask: Int, _ origin: Bool?) -> PlotBounds? {
            MotionSafety.travelEnvelope(travelX: 390, travelY: 200, homingDirInvertMask: mask, homingForcesOrigin: origin)
        }
        let negative = PlotBounds(minX: -390, minY: -200, maxX: 0, maxY: 0)
        // A stock build: minus travel to zero, whichever end it homes to.
        XCTAssertEqual(envelope(0, false), negative)
        XCTAssertEqual(envelope(3, false), negative)
        // Home is machine zero: the direction follows the end each axis homes to.
        XCTAssertEqual(envelope(3, true), PlotBounds(minX: 0, minY: 0, maxX: 390, maxY: 200))
        XCTAssertEqual(envelope(1, true), PlotBounds(minX: 0, minY: -200, maxX: 390, maxY: 0))
        XCTAssertEqual(envelope(0, true), negative)
        // Not known yet: only certain when no axis depends on the answer.
        XCTAssertEqual(envelope(0, nil), negative)
        XCTAssertNil(envelope(1, nil))
    }

    func testTheBuildIsReadFromWhereTheHeadIsAfterHoming() {
        XCTAssertTrue(MotionSafety.homingForcesOrigin(homedMachinePosition: SIMD3(0, 0, 3)))
        XCTAssertFalse(MotionSafety.homingForcesOrigin(homedMachinePosition: SIMD3(-389, -199, 0)))
        XCTAssertFalse(MotionSafety.homingForcesOrigin(homedMachinePosition: SIMD3(-1, -1, 0)))
    }

    /// Stock GRBL, homed to the low corner with work zero there: machine positions are
    /// negative, and that is inside the plotter's travel.
    func testAStockBuildHomedToTheLowCornerCanStart() {
        var profile = MachineProfile.ta4
        profile.softLimitsEnabled = true
        profile.homingDirInvertMask = 3
        profile.homingForcesOrigin = false
        let report = assess(profile, report: "<Idle|MPos:-389.000,-199.000,-5.000|WCO:-389.000,-199.000,-5.000|FS:0,0>")
        XCTAssertTrue(report.okToStart, report.issues.map(\.message).joined(separator: "; "))
        XCTAssertFalse(report.issues.contains { $0.message.contains("ALARM:2") })
    }

    /// An axis that homes to its high end can only move back from home. A job that draws
    /// forward from the homed corner would trip the soft limit on its first move.
    func testAnAxisHomedToItsHighEndBlocksStartAndSaysWhy() {
        var profile = MachineProfile.ta4
        profile.softLimitsEnabled = true
        profile.homingDirInvertMask = 2
        profile.homingForcesOrigin = false
        let report = assess(profile, report: "<Idle|MPos:-1.000,-199.000,0.000|WCO:-1.000,-199.000,0.000|FS:0,0>")
        XCTAssertFalse(report.okToStart)
        let finding = report.issues.first { $0.message.contains("$23") }
        XCTAssertEqual(finding?.severity, .error)
        XCTAssertEqual(finding?.scope, .machine)
        XCTAssertEqual(finding?.message.contains("Reverse X in Calibrate"), true, finding?.message ?? "")
    }

    func testStartWaitsUntilThePlottersMachineZeroIsKnown() {
        var profile = MachineProfile.ta4
        profile.softLimitsEnabled = true
        profile.homingDirInvertMask = 3
        let report = assess(profile, report: "<Idle|MPos:0.000,0.000,0.000|WCO:0.000,0.000,0.000|FS:0,0>")
        XCTAssertFalse(report.okToStart)
        XCTAssertTrue(report.issues.contains { $0.severity == .error && $0.message.contains("machine zero") })
    }

    /// GRBL's soft limits cover Z too, and a stock build allows nothing above machine Z 0.
    /// It is a warning: the pen is raised as a test move before the job, and the
    /// plotter's answer to that decides.
    func testPenLiftsOutsideGRBLsZRangeAreWarnedAbout() {
        var profile = MachineProfile.ta4
        profile.softLimitsEnabled = true
        profile.homingDirInvertMask = 3
        profile.homingForcesOrigin = false
        let report = assess(profile, report: "<Idle|MPos:-389.000,-199.000,0.000|WCO:-389.000,-199.000,0.000|FS:0,0>")
        XCTAssertTrue(report.okToStart, "a warning, not a block")
        let finding = report.issues.first { $0.message.contains("standard GRBL allows Z -50.0 to 0.0 mm") }
        XCTAssertEqual(finding?.severity, .warning)
        XCTAssertEqual(finding?.message.contains("the job is not sent and the plotter stays unlocked"), true)

        profile.softLimitsEnabled = false
        let off = JobPreflight.assess(
            gcode: "G21\nG90\nG0 Z5\nG0 X10 Y10\n",
            profile: profile,
            status: GRBLStatus.parse("<Idle|MPos:-389.000,-199.000,0.000|WCO:-389.000,-199.000,0.000|FS:0,0>")!
        )
        XCTAssertFalse(off.issues.contains { $0.message.contains("standard GRBL allows Z") }, "no soft limits, no Z limit")
    }

    func testAProfileSavedBeforeTheBuildWasKnownStillLoads() throws {
        let old = #"{"name":"TA-4","travelX":195,"travelY":185,"homingDirInvertMask":3}"#
        let profile = try JSONDecoder().decode(MachineProfile.self, from: Data(old.utf8))
        XCTAssertNil(profile.homingForcesOrigin)
        XCTAssertNil(profile.travelEnvelope)

        var known = profile
        known.homingForcesOrigin = true
        let reloaded = try JSONDecoder().decode(MachineProfile.self, from: JSONEncoder().encode(known))
        XCTAssertEqual(reloaded.homingForcesOrigin, true)
        XCTAssertEqual(reloaded.travelEnvelope, PlotBounds(minX: 0, minY: 0, maxX: 195, maxY: 185))
    }

    func testFrameGCodeStaysPenUp() {
        let bounds = PlotBounds(minX: 5, minY: 5, maxX: 40, maxY: 30)
        let g = JobPreflight.frameGCode(bounds: bounds, profile: .ta4)
        XCTAssertTrue(g.contains("G0 Z"))
        XCTAssertFalse(g.uppercased().contains("G1 Z0"))
        XCTAssertTrue(g.contains("X40"))
    }

    func testPreflightBlocksG28AndArcs() {
        let g28 = JobPreflight.assess(
            gcode: "G21\nG90\nG28\nG0 X10 Y10\n",
            profile: .ta4,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true
        )
        XCTAssertFalse(g28.okToStart)
        XCTAssertTrue(g28.issues.contains { $0.severity == .error && $0.message.contains("G28") })

        let arc = JobPreflight.assess(
            gcode: "G21\nG90\nG2 X20 Y10 I5 J0 F1000\n",
            profile: .ta4,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true
        )
        XCTAssertFalse(arc.okToStart)
        XCTAssertTrue(arc.issues.contains { $0.severity == .error && $0.message.uppercased().contains("G2") })
    }

    func testPreflightBlocksAlternateWCS() {
        let report = JobPreflight.assess(
            gcode: "G21\nG90\nG55\nG0 X10 Y10\n",
            profile: .ta4,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true
        )
        XCTAssertFalse(report.okToStart)
        XCTAssertTrue(report.issues.contains { $0.severity == .error && $0.message.contains("G55") })
    }

    func testPreflightBlocksUnreliableStatusOffset() {
        var profile = Self.originAtHome
        profile.softLimitsEnabled = true
        let status = GRBLStatus.parse("<Idle|MPos:0.000,0.000,0.000|FS:0,0>")!
        let report = JobPreflight.assess(
            gcode: "G21\nG90\nG0 X10 Y10\n",
            profile: profile,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true,
            status: status,
            requireSoftLimits: true
        )
        XCTAssertFalse(report.okToStart)
        // The finding is about the plotter's report, not the drawing.
        let finding = report.issues.first { $0.message.contains("work offset") }
        XCTAssertEqual(finding?.severity, .error)
        XCTAssertEqual(finding?.scope, .machine)
    }

    func testFindingsAboutTheDrawingAreScopedToTheJob() {
        let report = JobPreflight.assess(
            gcode: "G21\nG90\nG0 X10 Y10\nG1 X500 Y10 F1000\n",
            profile: .ta4,
            machineState: "Alarm",
            workZeroKnown: true
        )
        let errors = report.issues.filter { $0.severity == .error }
        XCTAssertEqual(errors.first { $0.message.contains("exceed bed") }?.scope, .job)
        XCTAssertEqual(errors.first { $0.message.contains("Alarm") }?.scope, .machine)
    }

    func testPreflightAllowsReliableWCOStatus() {
        var profile = Self.originAtHome
        profile.softLimitsEnabled = true
        let status = GRBLStatus.parse("<Idle|MPos:0.000,0.000,0.000|WCO:0.000,0.000,0.000|FS:0,0>")!
        let report = JobPreflight.assess(
            gcode: "G21\nG90\nG0 Z5\nG0 X10 Y10\nG1 Z0 F1500\nG1 X20 Y10\nG0 Z5\n",
            profile: profile,
            machineState: "Idle",
            workZeroKnown: true,
            requireHomed: true,
            isHomed: true,
            status: status,
            requireSoftLimits: true
        )
        XCTAssertTrue(report.okToStart, report.issues.map(\.message).joined(separator: "; "))
    }

    func testCommandCoordinatorBlocksManualWhileStreaming() throws {
        let transport = MockTransport()
        let client = GRBLClient(transport: transport)
        try client.connect(path: "/dev/mock", baudRate: 115_200)
        let coord = CommandCoordinator(client: client)
        try coord.beginStreaming()
        XCTAssertThrowsError(try coord.sendManualLine("G0 X0")) { err in
            XCTAssertEqual(err as? CommandCoordinatorError, .busy(.streaming))
        }
        coord.endStreaming()
        XCTAssertNoThrow(try coord.sendManualLine("G0 X0"))
        client.disconnect()
    }
}
