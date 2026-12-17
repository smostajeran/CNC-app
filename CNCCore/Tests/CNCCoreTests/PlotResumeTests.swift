import XCTest
@testable import CNCCore

final class PlotResumeTests: XCTestCase {
    /// Two strokes, the way the page composer writes them: pen up, travel, pen down, draw.
    private static let twoStrokes = """
    G21
    G90
    G0 Z5
    G0 X10 Y10
    G1 Z0 F1000
    G1 X20 Y10 F1500
    G1 X20 Y20 F1500
    G0 Z5
    G0 X40 Y40
    G1 Z0 F1000
    G1 X50 Y40 F1500
    G1 X50 Y50 F1500
    G1 X40 Y50 F1500
    G0 Z5
    G0 X0 Y0
    """
    // Line numbers:  0 G21, 1 G90, 2 Z5, 3 travel A, 4 down, 5-6 draw A, 7 up,
    //                8 travel B, 9 down, 10-12 draw B, 13 up, 14 home.

    private func point(_ text: String = PlotResumeTests.twoStrokes, confirmed: Int, sent: Int) -> PlotResumePoint? {
        PlotResumePoint.find(in: GCodeParser.parse(text), confirmedLines: confirmed, sentLines: sent)
    }

    // MARK: Where to start again

    func testRestartsAtTheTravelMoveOfTheInterruptedStroke() throws {
        // The plotter confirmed up to the first draw move of stroke B.
        let p = try XCTUnwrap(point(confirmed: 11, sent: 13))
        XCTAssertEqual(p.lineIndex, 8)
        XCTAssertFalse(p.isPause)
    }

    func testAnUnconfirmedTravelMoveIsItselfTheRestart() throws {
        let p = try XCTUnwrap(point(confirmed: 8, sent: 10))
        XCTAssertEqual(p.lineIndex, 8)
    }

    func testADropBetweenStrokesGoesBackToTheStrokeBeforeTheLift() throws {
        // Line 7, the pen lift after stroke A, was not confirmed: A is drawn again.
        let p = try XCTUnwrap(point(confirmed: 7, sent: 8))
        XCTAssertEqual(p.lineIndex, 3)
    }

    func testADropBeforeAnythingMovedRestartsAtTheFirstTravel() throws {
        // Nothing before line 3 is a place to start again; the first travel is.
        XCTAssertNil(point(confirmed: 1, sent: 2))
        XCTAssertEqual(point(confirmed: 3, sent: 4)?.lineIndex, 3)
    }

    func testAFullyConfirmedJobRedoesOnlyItsLastTravel() throws {
        let p = try XCTUnwrap(point(confirmed: 15, sent: 15))
        XCTAssertEqual(p.lineIndex, 14)
    }

    // MARK: Where the plotter may have stopped

    func testStopCandidatesRunFromTheLastConfirmedLineToTheLastSentOne() throws {
        let p = try XCTUnwrap(point(confirmed: 11, sent: 13))
        // After line 10 (50,40), line 11 (50,50) and line 12 (40,50).
        XCTAssertTrue(p.isStopPosition(x: 50, y: 40))
        XCTAssertTrue(p.isStopPosition(x: 50, y: 50))
        XCTAssertTrue(p.isStopPosition(x: 40, y: 50))
        XCTAssertFalse(p.isStopPosition(x: 20, y: 20), "an earlier stroke is not where it stopped")
        XCTAssertFalse(p.isStopPosition(x: 0, y: 0), "a restarted plotter reports its own zero")
    }

    func testAStopPositionAllowsForTheStatusReportsRounding() throws {
        let p = try XCTUnwrap(point(confirmed: 11, sent: 13))
        XCTAssertTrue(p.isStopPosition(x: 50.004, y: 39.997))
        XCTAssertFalse(p.isStopPosition(x: 50.2, y: 40))
    }

    func testALineThatOnlyMovesThePenKeepsThePositionBeforeIt() throws {
        // Confirmed through the pen lift on line 7; line 8 was sent.
        let p = try XCTUnwrap(point(confirmed: 8, sent: 9))
        XCTAssertTrue(p.isStopPosition(x: 20, y: 20))
        XCTAssertTrue(p.isStopPosition(x: 40, y: 40))
    }

    // MARK: Reading the plotter's position

    private func status(
        machine: SIMD3<Double>? = nil, work: SIMD3<Double>? = nil, offset: SIMD3<Double>? = nil
    ) -> GRBLStatus {
        var status = GRBLStatus(state: "Idle")
        if let machine { status.mpos = machine; status.sawMPos = true }
        if let work { status.wpos = work; status.sawWPos = true }
        if let offset { status.wco = offset; status.sawWCO = true }
        // As the client fills in the one the report left out.
        if let machine, let offset, work == nil { status.wpos = machine - offset }
        return status
    }

    func testAWorkPositionTheReportCarriesIsReadAsItStands() throws {
        let p = try XCTUnwrap(point(confirmed: 11, sent: 13))
        XCTAssertEqual(p.stoodStill(at: status(work: SIMD3(50, 40, 5)), offsetAtStart: SIMD3(-100, -80, 0)), true)
        XCTAssertEqual(p.stoodStill(at: status(work: SIMD3(12, 40, 5)), offsetAtStart: SIMD3(-100, -80, 0)), false)
    }

    func testAMachinePositionIsReadWithTheOffsetThePlotStartedWith() throws {
        // GRBL leaves the work offset out of most reports. Waiting for one after the
        // plotter is reached again can take many seconds; the offset the plot started
        // with is in the plotter's own memory and has not changed.
        let p = try XCTUnwrap(point(confirmed: 11, sent: 13))
        let report = status(machine: SIMD3(-50, -40, 5))
        XCTAssertEqual(p.stoodStill(at: report, offsetAtStart: SIMD3(-100, -80, 0)), true)
        XCTAssertEqual(p.stoodStill(at: report, offsetAtStart: SIMD3(0, 0, 0)), false)
    }

    func testAnOffsetTheReportCarriesWinsOverTheRememberedOne() throws {
        // Work zero was moved while the link was down: the plotter is not where the
        // job's coordinates put the stroke.
        let p = try XCTUnwrap(point(confirmed: 11, sent: 13))
        let report = status(machine: SIMD3(-50, -40, 5), offset: SIMD3(-90, -80, 0))
        XCTAssertEqual(p.stoodStill(at: report, offsetAtStart: SIMD3(-100, -80, 0)), false)
    }

    func testWithNoOffsetAtAllThePositionIsNotKnownYet() throws {
        let p = try XCTUnwrap(point(confirmed: 11, sent: 13))
        XCTAssertNil(p.stoodStill(at: status(machine: SIMD3(-50, -40, 5)), offsetAtStart: nil))
        XCTAssertNil(p.stoodStill(at: GRBLStatus(state: "Idle"), offsetAtStart: SIMD3(-100, -80, 0)))
    }

    func testAPlotterAtItsOwnZeroIsTakenToHaveRestarted() throws {
        // A plotter that was switched off wakes at machine zero. Where work zero is
        // machine zero, that is also where every job ends, so the two cannot be told
        // apart: it is never taken as the place the plot stopped.
        let p = try XCTUnwrap(point(confirmed: 15, sent: 15))
        XCTAssertTrue(p.isStopPosition(x: 0, y: 0))
        XCTAssertEqual(p.stoodStill(at: status(machine: SIMD3(0, 0, 0)), offsetAtStart: SIMD3(0, 0, 0)), false)
        XCTAssertEqual(p.stoodStill(at: status(work: SIMD3(0, 0, 0)), offsetAtStart: SIMD3(0, 0, 0)), false)
        // With work zero elsewhere, the end of the job is not machine zero.
        XCTAssertEqual(p.stoodStill(at: status(machine: SIMD3(-100, -80, 0)), offsetAtStart: SIMD3(-100, -80, 0)), true)
    }

    // MARK: Pen changes

    private static let twoPens = """
    G21
    G90
    G0 Z5
    G0 X10 Y10
    G1 Z0 F1000
    G1 X20 Y10 F1500
    G0 Z5
    M0
    G0 X40 Y40
    G1 Z0 F1000
    G1 X50 Y40 F1500
    G0 Z5
    """

    func testADropWhileWaitingForAPenReturnsToThePause() throws {
        // The pause on line 7 is sent alone and confirmed only after Continue.
        let p = try XCTUnwrap(point(Self.twoPens, confirmed: 7, sent: 8))
        XCTAssertEqual(p.lineIndex, 7)
        XCTAssertTrue(p.isPause)
        XCTAssertEqual(p.pausesBefore, 0)
        XCTAssertTrue(p.isStopPosition(x: 20, y: 10))
    }

    func testAfterAFinishedPenChangeTheSecondPenIsNotAskedForAgain() throws {
        let p = try XCTUnwrap(point(Self.twoPens, confirmed: 10, sent: 11))
        XCTAssertEqual(p.lineIndex, 8)
        XCTAssertFalse(p.isPause)
        XCTAssertEqual(p.pausesBefore, 1)
    }

    func testAStrokeDrawnBeforeAFinishedPenChangeIsNeverRedrawn() {
        // The stroke after the pause starts without a travel move of its own, so the
        // only place to start again is before the pause: with the wrong pen loaded.
        let text = """
        G90
        G0 Z5
        G0 X10 Y10
        G1 Z0 F1000
        G1 X20 Y10 F1500
        G0 Z5
        M0
        G1 Z0 F1000
        G1 X30 Y10 F1500
        """
        XCTAssertNil(point(text, confirmed: 8, sent: 9))
    }

    // MARK: Jobs that cannot be picked up part-way

    func testARelativeJobCannotBeResumed() {
        let text = """
        G90
        G0 Z5
        G0 X10 Y10
        G1 Z0 F1000
        G91
        G1 X10 Y0 F1500
        G90
        G0 Z5
        G0 X40 Y40
        G1 Z0 F1000
        G1 X50 Y40 F1500
        """
        XCTAssertNil(point(text, confirmed: 10, sent: 11))
    }

    func testAnInchJobCannotBeResumed() {
        let text = "G20\nG90\nG0 Z0.2\nG0 X1 Y1\nG1 Z0 F40\nG1 X2 Y1 F60\nG0 Z0.2\nG0 X3 Y3\nG1 Z0 F40\nG1 X4 Y3 F60"
        XCTAssertNil(point(text, confirmed: 9, sent: 10))
    }

    func testATravelMoveMustNameBothAxes() throws {
        // "G0 X40" relies on Y from the line before it, which a resumed plot never ran.
        let text = """
        G90
        G0 Z5
        G0 X10 Y10
        G1 Z0 F1000
        G1 X20 Y10 F1500
        G0 Z5
        G0 X40
        G1 Z0 F1000
        G1 X50 Y10 F1500
        """
        XCTAssertEqual(point(text, confirmed: 8, sent: 9)?.lineIndex, 2)
    }

    func testATravelMoveMustHappenWithThePenRaised() throws {
        // The rapid on line 4 runs with the pen down; it is not a place to start again.
        let text = """
        G90
        G0 Z5
        G0 X10 Y10
        G1 Z0 F1000
        G0 X20 Y10
        G1 X30 Y10 F1500
        """
        XCTAssertEqual(point(text, confirmed: 5, sent: 6)?.lineIndex, 2)
    }

    func testTheFirstDrawMoveAfterTheRestartMustCarryItsOwnFeed() {
        // The feed set on line 3 is not sent again, and GRBL refuses to draw without one.
        let text = """
        G90
        G0 Z5
        G0 X10 Y10
        G1 Z0 F1000
        G1 X20 Y10
        G0 Z5
        G0 X40 Y40
        G1 Z0
        G1 X50 Y40
        """
        XCTAssertNil(point(text, confirmed: 8, sent: 9))
    }

    func testAJobWithNoPenHeightsCannotBeResumed() {
        XCTAssertNil(point("G90\nG0 X10 Y10\nG1 X20 Y10 F1500\nG0 X40 Y40\nG1 X50 Y40 F1500", confirmed: 4, sent: 5))
    }

    // MARK: The streamer

    func testAStreamStartedPartWaySendsOnlyTheLinesFromThere() {
        let streamer = GCodeStreamer()
        streamer.load(text: Self.twoStrokes)
        streamer.start(from: 8)
        XCTAssertEqual(streamer.state, .running)
        XCTAssertEqual(streamer.nextLineToSend(), "G0 X40 Y40")
        XCTAssertEqual(streamer.ackedCount, 8)
        XCTAssertEqual(streamer.progress, 8.0 / 15.0, accuracy: 0.0001)
    }

    func testAStreamStartedPartWayFinishesAtTheEndOfTheJob() {
        let streamer = GCodeStreamer()
        streamer.requireIdleForCompletion = false
        streamer.load(text: Self.twoStrokes)
        streamer.start(from: 13)
        var sent: [String] = []
        while let line = streamer.nextLineToSend() {
            sent.append(line)
            streamer.handleResponse("ok")
        }
        XCTAssertEqual(sent, ["G0 Z5", "G0 X0 Y0"])
        XCTAssertEqual(streamer.state, .completed)
    }

    // MARK: The run

    func testAnInterruptedRunPicksUpItsClockAndKeepsItsProgress() {
        var run = PlotRun(kind: .plot, now: 0)
        run.streamerReported(.running, progress: 0.42, now: 10)
        run.linkLost(portOpen: true, now: 10)
        XCTAssertFalse(run.isActive)

        run.resumedAfterLinkLoss(now: 100)
        XCTAssertEqual(run.phase, .running)
        XCTAssertTrue(run.isActive)
        XCTAssertEqual(run.progress, 0.42, accuracy: 0.0001)
        run.tick(now: 105)
        XCTAssertEqual(run.elapsed, 15, accuracy: 0.0001, "the time offline is not plot time")
    }

    func testOnlyAPlotThatLostItsLinkCanBeResumedThisWay() {
        var stopped = PlotRun(kind: .plot, now: 0)
        stopped.emergencyStopped(now: 1)
        stopped.resumedAfterLinkLoss(now: 2)
        XCTAssertEqual(stopped.phase, .emergencyStopped)

        var frame = PlotRun(kind: .frame, now: 0)
        frame.linkLost(portOpen: false, now: 1)
        frame.resumedAfterLinkLoss(now: 2)
        XCTAssertEqual(frame.phase, .connectionLost(portOpen: false))
    }
}
