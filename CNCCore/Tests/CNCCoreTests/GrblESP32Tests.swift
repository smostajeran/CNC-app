import XCTest
@testable import CNCCore

/// The Bachin 3C TA4 runs Grbl_ESP32 on an ESP32, not GRBL 1.1 on a Nano. It speaks the
/// same protocol, but puts home at its home position (`$X/Home/Mpos`, 0) plus or minus the
/// pull-off, and lets an axis that homes to its low end run from there up to its travel.
final class GrblESP32Tests: XCTestCase {
    /// `$I` as the Bachin 3C TA4 answers it.
    static let buildInfo = """
        [VER:1.3b.20220516:]
        [OPT:HBSW$#]
        [MSG:Using machine:BACHIN-3C-TA4]
        [MSG:Mode=AP:SSDI=GRBL_ESP:IP=192.168.0.1:MAC=00-00-00-00-00-00]
        [MSG:No BT]
        ok
        """

    private let settings: [String: Double] = [
        "$3": 5, "$20": 1, "$22": 1, "$23": 0, "$100": 100, "$101": 100,
        "$110": 5000, "$111": 5000, "$130": 199, "$131": 298, "$132": 300,
    ]

    // MARK: Where home is

    /// Its build options never list `Z`, yet an axis homed to its low end counts up from
    /// zero. The options cannot tell, so the first Home has to show it.
    func testItsBuildOptionsAreNotReadAsAStockBuild() {
        XCTAssertTrue(GRBLProbeResult.isGrblESP32(buildInfo: Self.buildInfo))
        XCTAssertNil(GRBLProbeResult(buildInfo: Self.buildInfo).homingForcesOrigin)
        XCTAssertFalse(GRBLProbeResult.isGrblESP32(buildInfo: "[VER:1.1h.20190825:]\n[OPT:V,15,128]"))
        XCTAssertEqual(GRBLProbeResult(buildInfo: "[VER:1.1h.20190825:]\n[OPT:V,15,128]").homingForcesOrigin, false)
    }

    func testHomeAtThePullOffAboveZeroMeansTheAxisCountsUpFromHome() {
        var profile = MachineProfile(travelX: 298, travelY: 199, homingDirInvertMask: 3)
        XCTAssertTrue(MotionSafety.homingForcesOrigin(homedMachinePosition: SIMD3(1, 1, 0), profile: profile))
        XCTAssertFalse(
            MotionSafety.homingForcesOrigin(homedMachinePosition: SIMD3(-297, -198, 0), profile: profile),
            "stock GRBL leaves a low-homing axis near minus its travel"
        )
        XCTAssertTrue(MotionSafety.homingForcesOrigin(homedMachinePosition: SIMD3(0, 0, 3), profile: profile))

        profile.homingDirInvertMask = 0
        XCTAssertFalse(
            MotionSafety.homingForcesOrigin(homedMachinePosition: SIMD3(-1, -1, 0), profile: profile),
            "homing to the high end says nothing about the low end"
        )
    }

    func testAfterHomingLowTheAllowedPositionsRunFromHomeUpToTheTravel() {
        var profile = MachineProfile(travelX: 298, travelY: 199, homingDirInvertMask: 3)
        profile.homingForcesOrigin = MotionSafety.homingForcesOrigin(homedMachinePosition: SIMD3(1, 1, 0), profile: profile)
        XCTAssertEqual(profile.travelEnvelope, PlotBounds(minX: 0, minY: 0, maxX: 298, maxY: 199))
    }

    // MARK: What the app says about it

    func testItIsRecognisedAsGrblESP32() {
        let assessment = FirmwareAssessment.assess(buildInfo: Self.buildInfo, settings: settings)
        XCTAssertEqual(assessment.verdict, .compatible)
        XCTAssertEqual(assessment.versionLabel, "Grbl_ESP32 1.3b")
        XCTAssertTrue(assessment.summary.contains("Grbl_ESP32"), assessment.summary)
        XCTAssertFalse(assessment.notes.contains { $0.contains("Version string missing") }, "\(assessment.notes)")
    }

    func testTheTA4sReachIsRecognisedEitherWayRound() {
        let unswapped = FirmwareAssessment.travelNotes(settings: ["$130": 199, "$131": 298])
        XCTAssertTrue(unswapped.first?.contains("long rail is the plotter's Y") == true, "\(unswapped)")
        let swapped = FirmwareAssessment.travelNotes(settings: ["$130": 298, "$131": 199])
        XCTAssertTrue(swapped.first?.contains("Bachin 3C TA4") == true, "\(swapped)")
        XCTAssertFalse(swapped.first?.contains("unusual") == true)
    }
}
