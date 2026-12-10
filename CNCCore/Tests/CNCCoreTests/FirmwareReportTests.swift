import XCTest
@testable import CNCCore

/// What the app reads from the plotter's `$I` and `$$` about where it lets the head go.
final class FirmwareReportTests: XCTestCase {
    func testAStockBuildIsReadFromItsBuildInfo() {
        var profile = MachineProfile.ta4
        profile.homingDirInvertMask = 3
        profile.softLimitsEnabled = true
        let report = FirmwareReport(buildInfo: "[VER:1.1h.20190825:]\n[OPT:V,15,128]\nok", profile: profile)

        XCTAssertEqual(report.version, "1.1h.20190825")
        XCTAssertEqual(report.options, "V")
        XCTAssertEqual(report.homingForcesOrigin, false)
        XCTAssertEqual(report.rangeZ, -50...0, "nothing above the height the pen had at power-up")
        XCTAssertEqual(report.envelope, PlotBounds(minX: -390, minY: -200, maxX: 0, maxY: 0))
        XCTAssertEqual(
            report.summary,
            "GRBL 1.1h.20190825, options V. Standard build: machine zero is the high end of every axis, so positions run from minus the travel up to 0. Soft limits ($20) are on; they cover X -390 to 0, Y -200 to 0, Z -50 to 0 mm in machine positions."
        )
    }

    func testABuildThatMakesHomeTheOriginIsReadFromItsBuildInfo() {
        var profile = MachineProfile.ta4
        profile.homingDirInvertMask = 7
        let report = FirmwareReport(buildInfo: "[VER:1.1f.20170801:TA4]\n[OPT:VZ,15,128]", profile: profile)

        XCTAssertEqual(report.version, "1.1f.20170801")
        XCTAssertEqual(report.options, "VZ")
        XCTAssertEqual(report.homingForcesOrigin, true)
        XCTAssertEqual(report.rangeZ, 0...50, "the pen may rise")
        XCTAssertEqual(report.envelope, PlotBounds(minX: 0, minY: 0, maxX: 390, maxY: 200))
        XCTAssertTrue(report.summary.contains("Home is machine zero (build option Z)"), report.summary)
        XCTAssertTrue(report.summary.contains("Soft limits ($20) are off; they cover X 0 to 390, Y 0 to 200, Z 0 to 50 mm"), report.summary)
    }

    /// Firmware that lists no options is not guessed at: the first Home shows the rule.
    func testFirmwareThatSaysNothingIsNotGuessedAt() {
        var profile = MachineProfile.ta4
        profile.homingDirInvertMask = 3
        let silent = FirmwareReport(buildInfo: nil, profile: profile)
        XCTAssertNil(silent.version)
        XCTAssertNil(silent.homingForcesOrigin)
        XCTAssertNil(silent.allowedPositions)
        XCTAssertEqual(
            silent.summary,
            "The firmware did not answer $I. The firmware has not shown where its machine zero is. The first Home shows it. Soft limits ($20) are off."
        )

        // What homing showed is used when the build info says nothing.
        profile.homingForcesOrigin = false
        let old = FirmwareReport(buildInfo: "[0.9j.20160726:]", profile: profile)
        XCTAssertEqual(old.homingForcesOrigin, false)
        XCTAssertNotNil(old.allowedPositions)
    }

    /// The simulated plotter answers `$I` the way GRBL does, so the whole path from the
    /// wire to the report is covered for both builds.
    func testTheReportIsBuiltFromWhatThePlotterAnswers() throws {
        for forcesOrigin in [false, true] {
            let grbl = SimulatedPlotter()
            grbl.homingForcesOrigin = forcesOrigin
            grbl.set("$23", 3)
            let client = GRBLClient(transport: grbl)
            try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
            defer { client.disconnect() }

            var profile = MachineProfile.ta4
            profile.applyGRBLSettings(try client.readSettings())
            let report = FirmwareReport(buildInfo: try client.readBuildInfo(), profile: profile)

            XCTAssertEqual(report.homingForcesOrigin, forcesOrigin)
            XCTAssertNotNil(report.version)
            XCTAssertEqual(report.envelope?.minX, forcesOrigin ? 0 : -profile.travelX)
        }
    }
}
