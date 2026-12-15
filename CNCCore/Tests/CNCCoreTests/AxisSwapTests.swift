import XCTest
@testable import CNCCore

/// The Bachin 3C TA4 drives its long left–right rail with the plotter's Y motor and the
/// short front–back arm with X. Penlift keeps its own bed axes (X along the long rail) and
/// exchanges X and Y on every line to and from such a plotter.
final class AxisSwapTests: XCTestCase {
    private func swapped(_ line: String) -> String { AxisSwap.exchange(line) }

    // MARK: G-code and jogs

    func testMovesExchangeTheirXAndYWords() {
        XCTAssertEqual(swapped("G0 X10 Y20"), "G0 Y10 X20")
        XCTAssertEqual(swapped("G1 X-5.5 F1500"), "G1 Y-5.5 F1500")
        XCTAssertEqual(swapped("G1 Y0.25 Z-1 F600"), "G1 X0.25 Z-1 F600")
        XCTAssertEqual(swapped("g0 x1 y2"), "g0 y1 x2")
        XCTAssertEqual(swapped("G0 Z5"), "G0 Z5", "the pen axis stays where it is")
    }

    func testJogsExchangeTheirAxisWords() {
        XCTAssertEqual(swapped("$J=G91 G21 X10.000 Y-2.000 F2000.000"), "$J=G91 G21 Y10.000 X-2.000 F2000.000")
        XCTAssertEqual(swapped("$J=G53 G90 G21 X1.000 Y2.000 F3000.000"), "$J=G53 G90 G21 Y1.000 X2.000 F3000.000")
        XCTAssertEqual(swapped("$J=G90 G21 Z5.000 F2000.000"), "$J=G90 G21 Z5.000 F2000.000")
    }

    func testWorkOffsetsExchangeTheirAxes() {
        XCTAssertEqual(swapped("G10 L20 P1 X0 Y0"), "G10 L20 P1 Y0 X0")
        XCTAssertEqual(swapped("G10 L2 P1 Z-5"), "G10 L2 P1 Z-5")
    }

    /// Exchanging two axes mirrors the drawing, so an arc turns the other way.
    func testArcsTurnTheOtherWayAndExchangeTheirCentreOffsets() {
        XCTAssertEqual(swapped("G2 X10 Y0 I5 J0"), "G3 Y10 X0 J5 I0")
        XCTAssertEqual(swapped("G03 X1 Y1 I1 J0"), "G02 Y1 X1 J1 I0")
        XCTAssertEqual(swapped("G21 G28 G20"), "G21 G28 G20", "only G2 and G3 are arcs")
    }

    func testCommentsAreLeftAlone() {
        XCTAssertEqual(swapped("G0 X1 (move X)"), "G0 Y1 (move X)")
        XCTAssertEqual(swapped("G0 Y1 ; along Y"), "G0 X1 ; along Y")
    }

    func testSystemCommandsPassUnchanged() {
        for line in ["$X", "$H", "$$", "$I", "$#", "$G", "$S", "$SC", "$RST=$", "?", "ok", "error:15", "ALARM:9",
                     "[MSG:Using machine:BACHIN-3C-TA4]", "Grbl 1.3b ['$' for help]", "[VER:1.3b.20220516:]",
                     "[OPT:HBSW$#]", "[GC:G0 G54 G17 G21 G90 G94 M5 M9 T0 F0 S0]"] {
            XCTAssertEqual(swapped(line), line, line)
        }
    }

    func testSingleAxisHomingNamesTheOtherAxis() {
        XCTAssertEqual(swapped("$HX"), "$HY")
        XCTAssertEqual(swapped("$HY"), "$HX")
    }

    // MARK: Settings

    func testPerAxisSettingsExchangeNumbers() {
        XCTAssertEqual(swapped("$100=80"), "$101=80")
        XCTAssertEqual(swapped("$101=100.000"), "$100=100.000")
        XCTAssertEqual(swapped("$110=5000.000"), "$111=5000.000")
        XCTAssertEqual(swapped("$121=200.000"), "$120=200.000")
        XCTAssertEqual(swapped("$130=199.000"), "$131=199.000")
        XCTAssertEqual(swapped("$131=298"), "$130=298")
        XCTAssertEqual(swapped("$132=300.000"), "$132=300.000", "Z keeps its number")
        XCTAssertEqual(swapped("$1=25"), "$1=25")
        XCTAssertEqual(swapped("$10=1"), "$10=1")
        XCTAssertEqual(swapped("$22=1"), "$22=1")
    }

    func testAxisMasksExchangeTheirXAndYBits() {
        XCTAssertEqual(swapped("$3=1"), "$3=2")
        XCTAssertEqual(swapped("$3=5"), "$3=6", "Z (bit 2) is kept")
        XCTAssertEqual(swapped("$3=3"), "$3=3")
        XCTAssertEqual(swapped("$23=2.000"), "$23=1.000")
        XCTAssertEqual(swapped("$2=0"), "$2=0")
    }

    func testNamedSettingsExchangeTheirAxis() {
        XCTAssertEqual(swapped("$X/MaxTravel=199.000"), "$Y/MaxTravel=199.000")
        XCTAssertEqual(swapped("$Y/StepsPerMm=100.000"), "$X/StepsPerMm=100.000")
        XCTAssertEqual(swapped("$Stepper/DirInvert=XZ"), "$Stepper/DirInvert=YZ")
        XCTAssertEqual(swapped("$Homing/DirInvert=X"), "$Homing/DirInvert=Y")
        XCTAssertEqual(swapped("$Homing/Cycle1=XY"), "$Homing/Cycle1=YX")
        XCTAssertEqual(swapped("$Homing/Seek=800.000"), "$Homing/Seek=800.000")
    }

    // MARK: Reports

    func testStatusReportsExchangePositionsAndSwitches() {
        XCTAssertEqual(
            swapped("<Idle|MPos:1.000,2.000,3.000|FS:0,0|Pn:X>"),
            "<Idle|MPos:2.000,1.000,3.000|FS:0,0|Pn:Y>"
        )
        XCTAssertEqual(
            swapped("<Run|WPos:-41.000,-31.000,-42.730|Bf:15,128|FS:1500,0|WCO:40.000,30.000,42.730>"),
            "<Run|WPos:-31.000,-41.000,-42.730|Bf:15,128|FS:1500,0|WCO:30.000,40.000,42.730>"
        )
        let parsed = GRBLStatus.parse(swapped("<Idle|MPos:0.000,0.000,0.000|Pn:XZ>"))
        XCTAssertEqual(parsed?.pins, GRBLLimitPins(x: false, y: true, z: true))
    }

    func testCoordinateReportsExchangeTheirAxes() {
        XCTAssertEqual(swapped("[G54:40.000,30.000,42.730]"), "[G54:30.000,40.000,42.730]")
        XCTAssertEqual(swapped("[G92:1.000,2.000,0.000]"), "[G92:2.000,1.000,0.000]")
        XCTAssertEqual(swapped("[PRB:1.000,2.000,3.000:1]"), "[PRB:2.000,1.000,3.000:1]")
        XCTAssertEqual(swapped("[TLO:0.000]"), "[TLO:0.000]")
    }

    func testExchangingTwiceGivesTheLineBack() {
        for line in ["G2 X10 Y0 I5 J0", "$J=G91 G21 X10 Y-2 F2000", "$130=199.000", "$3=5",
                     "<Idle|MPos:1.000,2.000,3.000|Pn:X>", "[G54:1,2,3]", "$Stepper/DirInvert=XZ"] {
            XCTAssertEqual(swapped(swapped(line)), line, line)
        }
    }

    // MARK: The profile

    func testTheProfileRemembersSwappedRailsAndOlderProfilesHaveNone() throws {
        var profile = MachineProfile.ta4
        XCTAssertFalse(profile.axesSwapped)
        profile.axesSwapped = true
        let data = try JSONEncoder().encode(profile)
        XCTAssertTrue(try JSONDecoder().decode(MachineProfile.self, from: data).axesSwapped)

        let older = Data(#"{"name":"TA-4","travelX":390,"travelY":200}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(MachineProfile.self, from: older).axesSwapped)
    }

    func testSwappingTheRailsCarriesEachAxisSettingsAcross() {
        var profile = MachineProfile(
            travelX: 199, travelY: 298, invertX: true, invertY: false,
            stepsPerMmX: 100, stepsPerMmY: 80, homingDirInvertMask: 0b101
        )
        profile.setAxesSwapped(true)
        XCTAssertTrue(profile.axesSwapped)
        XCTAssertEqual(profile.travelX, 298)
        XCTAssertEqual(profile.travelY, 199)
        XCTAssertEqual(profile.stepsPerMmX, 80)
        XCTAssertEqual(profile.stepsPerMmY, 100)
        XCTAssertFalse(profile.invertX)
        XCTAssertTrue(profile.invertY)
        XCTAssertEqual(profile.homingDirInvertMask, 0b110, "the pen axis keeps its bit")

        let again = profile
        profile.setAxesSwapped(true)
        XCTAssertEqual(profile, again, "already swapped: nothing changes")
        profile.setAxesSwapped(false)
        XCTAssertEqual(profile.travelX, 199)
        XCTAssertEqual(profile.homingDirInvertMask, 0b101)
    }

    // MARK: On the wire

    private func connect(_ grbl: SimulatedPlotter) throws -> GRBLClient {
        let client = GRBLClient(transport: grbl)
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        return client
    }

    func testABedXJogMovesThePlottersYMotor() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }
        client.axisSwap = true

        try client.jog(dx: 10, dy: 0, feed: 2_000, machine: .ta4)
        let deadline = Date().addingTimeInterval(3)
        while grbl.machinePosition.y != 10, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertEqual(grbl.machinePosition, SIMD3(0, 10, 0))
        XCTAssertTrue(grbl.lines.contains { $0.hasPrefix("$J=") && $0.contains("Y10") && !$0.contains("X") })

        while client.lastStatus.mpos.x != 10, Date() < deadline {
            try client.requestStatus()
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertEqual(client.lastStatus.mpos.x, 10, "the report comes back in bed axes")
        XCTAssertEqual(client.lastStatus.mpos.y, 0)
        XCTAssertTrue(client.consoleLines.contains { $0.hasPrefix("> $J=") && $0.contains("X10") },
                      "the console shows Penlift's own axes")
    }

    func testSettingsAreReadAndWrittenInBedAxes() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$130", 199)
        grbl.set("$131", 298)
        let client = try connect(grbl)
        defer { client.disconnect() }
        client.axisSwap = true

        let settings = try client.readSettings()
        XCTAssertEqual(settings["$130"], 298, "bed X is the long rail")
        XCTAssertEqual(settings["$131"], 199)

        // Turning bed X around changes the plotter's Y motor, and its homing end with it.
        let change = try client.setDirectionInverted(axisBit: 0)
        XCTAssertEqual(grbl.setting("$3"), 2)
        XCTAssertEqual(grbl.setting("$23"), 2)
        XCTAssertEqual(change.settings["$3"], 1)
        XCTAssertEqual(change.settings["$23"], 1)
    }

    func testTurningTheSwapOnConvertsTheLastReport() throws {
        let grbl = SimulatedPlotter()
        grbl.moveSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }
        try client.sendManualLine("G90 G0 X-3 Y-7")
        let deadline = Date().addingTimeInterval(3)
        while client.lastStatus.mpos != SIMD3(-3, -7, 0), Date() < deadline {
            try client.requestStatus()
            Thread.sleep(forTimeInterval: 0.05)
        }
        client.axisSwap = true
        XCTAssertEqual(client.lastStatus.mpos, SIMD3(-7, -3, 0))
        client.axisSwap = false
        XCTAssertEqual(client.lastStatus.mpos, SIMD3(-3, -7, 0))
    }
}
