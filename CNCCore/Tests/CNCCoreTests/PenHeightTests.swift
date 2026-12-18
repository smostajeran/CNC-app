import XCTest
@testable import CNCCore

/// The pen is seated with its tip resting on the paper at one height, and every drawing
/// height is counted from there: never above it, and at most half a millimetre below.
final class PenHeightTests: XCTestCase {
    private func lines(_ gcode: String) -> [String] {
        gcode.split(separator: "\n").map(String.init)
    }

    // MARK: Heights

    func testThePenIsSeatedHalfAMillimetreAboveItsLowestDrawingHeight() {
        XCTAssertEqual(MachineProfile.ta4.penSeatZ, 0.5, accuracy: 1e-9)
        var raised = MachineProfile.ta4
        raised.penDownZ = 2
        XCTAssertEqual(raised.penSeatZ, 2.5, accuracy: 1e-9)
    }

    func testNoPressureDrawsAtTheSeatedHeightAndFullPressureHalfAMillimetreBelow() {
        let profile = MachineProfile.ta4
        XCTAssertEqual(profile.z(forPressure: 0), 0.5, accuracy: 1e-9)
        XCTAssertEqual(profile.z(forPressure: 1), 0, accuracy: 1e-9)
        XCTAssertEqual(profile.z(forPressure: PenPreset.fineliner.pressure), 0.275, accuracy: 1e-9)
    }

    func testNoPenSettingLiftsThePenOffThePaper() throws {
        // A profile saved by an earlier version carries a light height 1.5 mm up.
        let saved = #"{"penUpZ":5,"penDownZ":0,"pressureMinZ":1.5,"pressureMaxZ":0}"#
        let profile = try JSONDecoder().decode(MachineProfile.self, from: Data(saved.utf8))
        for pen in PenPreset.library {
            XCTAssertLessThanOrEqual(profile.z(forPressure: pen.pressure), profile.penSeatZ, pen.name)
            XCTAssertGreaterThanOrEqual(profile.z(forPressure: pen.pressure), profile.penDownZ, pen.name)
        }
    }

    func testATrimMovesTheDrawingHeightWithinItsLimits() {
        var profile = MachineProfile.ta4
        profile.penHeightTrimMm = -0.1
        XCTAssertEqual(profile.z(forPressure: 0.45), 0.175, accuracy: 1e-9)
        profile.penHeightTrimMm = -2
        XCTAssertEqual(profile.z(forPressure: 0.45), 0, accuracy: 1e-9, "never below the lowest drawing height")
        profile.penHeightTrimMm = 0.2
        XCTAssertEqual(profile.z(forPressure: 0.45), 0.475, accuracy: 1e-9)
        profile.penHeightTrimMm = 2
        XCTAssertEqual(profile.z(forPressure: 0), 0.8, accuracy: 1e-9, "never more than 0.3 mm above the seat")
    }

    func testATrimIsNotSavedWithTheProfile() throws {
        var profile = MachineProfile.ta4
        profile.penHeightTrimMm = -0.2
        let back = try JSONDecoder().decode(MachineProfile.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(back.penHeightTrimMm, 0)
    }

    // MARK: Landing

    func testThePenComesDownFastThenSlowsForTheLastMillimetre() {
        XCTAssertEqual(
            MachineProfile.ta4.penLanding(to: 0.275),
            ["G0 Z1.275", "G1 Z0.275 F300.000"]
        )
    }

    func testAPenThatDrawsSlowerThanTheLandingLandsAtItsOwnSpeed() {
        XCTAssertEqual(
            MachineProfile.ta4.penLanding(to: 0.275, drawFeed: 50),
            ["G0 Z1.275", "G1 Z0.275 F50.000"]
        )
        XCTAssertEqual(MachineProfile.ta4.penLanding(to: 0.275, drawFeed: 1500).last, "G1 Z0.275 F300.000")
    }

    func testALandingFromLessThanAMillimetreUpIsAllSlow() {
        var profile = MachineProfile.ta4
        profile.penUpZ = 1
        XCTAssertEqual(profile.penLanding(to: 0.275), ["G1 Z0.275 F300.000"])
    }

    func testEveryComposedStrokeLandsSoftly() throws {
        var page = PageDocument(format: .a5Landscape, bedOriginX: 30, bedOriginY: 20)
        page.layers[0].pen = .fineliner
        page.elements = [
            PageElement(
                name: "Frame", kind: .shape(.rect), xMm: 20, yMm: 20, widthMm: 80, heightMm: 60,
                anchor: .bottomLeft, layerID: page.defaultLayerID, zOrder: 0
            ),
        ]
        let out = lines(try PageComposer.compose(page, profile: .ta4, optimize: false).gcode)
        let downs = out.indices.filter { out[$0].hasPrefix("G1 Z") }
        XCTAssertFalse(downs.isEmpty)
        for index in downs {
            XCTAssertTrue(out[index].hasSuffix("F300.000"), out[index])
            XCTAssertTrue(out[index - 1].hasPrefix("G0 Z"), "no fast approach before \(out[index])")
            XCTAssertTrue(out[index + 1].contains("F"), "the stroke after a landing names its own speed")
            XCTAssertFalse(out[index + 1].hasSuffix("F300.000"), "the stroke is drawn at the landing speed")
            XCTAssertTrue(out[index + 1].hasPrefix("G1 X"), "nothing comes between a landing and its stroke")
        }
    }

    func testAnSVGStrokeLandsSoftly() throws {
        let job = PlotJob(commands: [.move(PlotPoint(x: 10, y: 10)), .line(PlotPoint(x: 30, y: 10))])
        let out = lines(SVGToGCode.gcode(from: job, profile: .ta4))
        let down = try XCTUnwrap(out.firstIndex { $0.hasPrefix("G1 Z") })
        XCTAssertEqual(out[down - 1], "G0 Z1.250")
        XCTAssertEqual(out[down], "G1 Z0.250 F300.000")
    }

    // MARK: Pen changes

    private func twoPenPage() -> PageDocument {
        var page = PageDocument(format: .a5Landscape, bedOriginX: 20, bedOriginY: 0)
        let first = page.defaultLayerID
        let second = page.addLayer(named: "Detail", pen: .fineliner)
        page.elements = [
            PageElement(name: "A", kind: .text("A", heightMm: 8), xMm: 60, yMm: 60, layerID: first),
            PageElement(name: "B", kind: .text("B", heightMm: 8), xMm: 90, yMm: 60, layerID: second),
        ]
        return page
    }

    func testAPenChangeWaitsWithTheLiftAtTheSeatingHeightInTheMargin() throws {
        let page = twoPenPage()
        let out = lines(try PageComposer.compose(page, profile: .ta4, optimize: false).gcode)
        let pause = try XCTUnwrap(out.firstIndex(of: "M0"))
        let spot = PenSeatSpot.choose(paper: page.pageBoundsOnBed, artwork: nil)
        XCTAssertEqual(
            Array(out[(pause - 5)..<pause]),
            [
                "G0 Z5.000",
                String(format: "G0 X%.3f Y%.3f", spot.x, spot.y),
                "G0 Z1.500",
                "G1 Z0.500 F300.000",
                "; PEN CHANGE: Fineliner 0.3 mm, black",
            ]
        )
        // The new pen rests on the paper: it is raised before anything moves.
        XCTAssertEqual(out[pause + 1], "G0 Z5.000")
        XCTAssertTrue(out[pause + 2].hasPrefix("G0 X"))
    }

    func testAPlainPauseLeavesThePenRaisedWhereItIs() throws {
        let job = PlotJob(commands: [
            .move(PlotPoint(x: 10, y: 10)), .line(PlotPoint(x: 30, y: 10)),
            .penChange("Pause before Detail"),
            .move(PlotPoint(x: 10, y: 20)), .line(PlotPoint(x: 30, y: 20)),
        ])
        let out = lines(PageComposer.gcode(for: job, layers: [], paper: nil, profile: .ta4))
        let pause = try XCTUnwrap(out.firstIndex(of: "M0"))
        XCTAssertEqual(out[pause - 2], "G0 Z5.000")
        XCTAssertTrue(out[pause + 1].hasPrefix("G0 X"))
    }

    func testADropWhileWaitingForAPenGoesBackToTheSeatingHeight() throws {
        let gcode = try PageComposer.compose(twoPenPage(), profile: .ta4, optimize: false).gcode
        let parse = GCodeParser.parse(gcode)
        let out = lines(gcode)
        let pause = try XCTUnwrap(parse.segments.first { $0.kind == .penChange }?.lineIndex)
        let point = try XCTUnwrap(PlotResumePoint.find(in: parse, confirmedLines: pause, sentLines: pause + 1))
        XCTAssertTrue(point.isPause)
        XCTAssertEqual(point.pausesBefore, 0)
        // It starts again at the move to the margin, so the lift comes down to the seat.
        let spot = PenSeatSpot.choose(paper: twoPenPage().pageBoundsOnBed, artwork: nil)
        // Lines are counted as they are sent: without comments.
        let sent = out.map(GCodeStreamer.sanitizeLine).filter { !$0.isEmpty }
        XCTAssertEqual(sent[point.lineIndex], String(format: "G0 X%.3f Y%.3f", spot.x, spot.y))
        XCTAssertEqual(sent[pause], "M0")
        XCTAssertLessThan(point.lineIndex, pause)
    }
}
