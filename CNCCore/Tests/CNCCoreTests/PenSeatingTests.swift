import XCTest
@testable import CNCCore

final class PenSeatingTests: XCTestCase {
    // An A5 sheet lying across the bed, 20 mm in from the home corner.
    private let paper = PlotBounds(minX: 20, minY: 0, maxX: 230, maxY: 148)

    // MARK: Where the pen is seated

    func testThePenIsSeatedInTheCornerOfTheSheetNearestHome() {
        let spot = PenSeatSpot.choose(paper: paper, artwork: PlotBounds(minX: 47, minY: 28, maxX: 203, maxY: 120))
        XCTAssertEqual(spot.x, 26)
        XCTAssertEqual(spot.y, 6)
        XCTAssertEqual(spot.ticks, PenSeatSpot.maxTicks)
        // Marks run into the sheet, each one further in than the last.
        XCTAssertEqual(spot.tick(0).from, SIMD2(26, 6))
        XCTAssertEqual(spot.tick(0).to, SIMD2(31, 6))
        XCTAssertEqual(spot.tick(2).from, SIMD2(26, 10))
    }

    func testACornerTheDrawingCoversIsPassedOver() {
        // The drawing reaches into the corner nearest home.
        let spot = PenSeatSpot.choose(paper: paper, artwork: PlotBounds(minX: 22, minY: 2, maxX: 120, maxY: 60))
        XCTAssertEqual(spot.x, 26)
        XCTAssertEqual(spot.y, 142)
        XCTAssertEqual(spot.tick(1).from.y, 140, "marks step away from the edge")
        XCTAssertGreaterThan(spot.ticks, 0)
    }

    func testADrawingThatFillsTheSheetLeavesNoRoomForATestMark() {
        let spot = PenSeatSpot.choose(paper: paper, artwork: PlotBounds(minX: 21, minY: 1, maxX: 229, maxY: 147))
        XCTAssertEqual(spot.ticks, 0)
        // The pen is still seated over the sheet.
        XCTAssertEqual(spot.x, 26)
        XCTAssertEqual(spot.y, 6)
    }

    func testEveryMarkStaysOnTheSheetAndClearOfTheDrawing() {
        let artwork = PlotBounds(minX: 47, minY: 28, maxX: 203, maxY: 120)
        let spot = PenSeatSpot.choose(paper: paper, artwork: artwork)
        for index in 0..<spot.ticks {
            for end in [spot.tick(index).from, spot.tick(index).to] {
                XCTAssertTrue((paper.minX...paper.maxX).contains(end.x) && (paper.minY...paper.maxY).contains(end.y))
                let inside = (artwork.minX...artwork.maxX).contains(end.x) && (artwork.minY...artwork.maxY).contains(end.y)
                XCTAssertFalse(inside, "mark \(index) crosses the drawing")
            }
        }
    }

    func testASheetTooSmallForAMarkStillSeatsThePenOnIt() {
        let tag = PlotBounds(minX: 10, minY: 10, maxX: 18, maxY: 18)
        let spot = PenSeatSpot.choose(paper: tag, artwork: nil)
        XCTAssertEqual(spot.ticks, 0)
        XCTAssertTrue((tag.minX...tag.maxX).contains(spot.x) && (tag.minY...tag.maxY).contains(spot.y))
    }

    // MARK: The steps

    func testSeatingGoesFromLoweringToAGoodMark() {
        var seating = PenSeating()
        XCTAssertEqual(seating.phase, .needed)
        XCTAssertFalse(seating.isActive)
        seating.begin()
        XCTAssertEqual(seating.phase, .lowering)
        XCTAssertTrue(seating.isActive)
        seating.lowered()
        XCTAssertEqual(seating.phase, .holding)
        XCTAssertTrue(seating.confirmSeated(ticksAvailable: 6))
        XCTAssertEqual(seating.phase, .marking)
        seating.marked()
        XCTAssertEqual(seating.phase, .judging)
        seating.judge(.good, canLower: true, canRaise: true, ticksAvailable: 6)
        XCTAssertEqual(seating.phase, .seated)
        XCTAssertEqual(seating.trimMm, 0)
    }

    func testAFaintMarkLowersThePenATenthAndDrawsAnother() {
        var seating = PenSeating()
        seating.begin(); seating.lowered()
        _ = seating.confirmSeated(ticksAvailable: 6)
        seating.marked()
        seating.judge(.tooFaint, canLower: true, canRaise: true, ticksAvailable: 6)
        XCTAssertEqual(seating.phase, .marking)
        XCTAssertEqual(seating.trimMm, -0.1, accuracy: 1e-9)
        seating.marked()
        XCTAssertEqual(seating.ticksDrawn, 2)
        seating.judge(.tooHeavy, canLower: true, canRaise: true, ticksAvailable: 6)
        XCTAssertEqual(seating.trimMm, 0, accuracy: 1e-9)
        seating.marked()
        seating.judge(.good, canLower: true, canRaise: true, ticksAvailable: 6)
        XCTAssertEqual(seating.phase, .seated)
    }

    func testAPenThatCannotGoLowerIsSeatedAgain() {
        var seating = PenSeating()
        seating.begin(); seating.lowered()
        _ = seating.confirmSeated(ticksAvailable: 6)
        seating.marked()
        seating.judge(.tooFaint, canLower: false, canRaise: true, ticksAvailable: 6)
        XCTAssertEqual(seating.phase, .lowering, "the lift comes down again for a second seating")
        XCTAssertEqual(seating.trimMm, 0)
        XCTAssertEqual(seating.note, "The pen is as low as it goes. Seat it again so its tip rests on the paper.")
    }

    func testWhenTheMarginIsFullThePenIsSeatedAgain() {
        var seating = PenSeating()
        seating.begin(); seating.lowered()
        _ = seating.confirmSeated(ticksAvailable: 1)
        seating.marked()
        seating.judge(.tooHeavy, canLower: true, canRaise: true, ticksAvailable: 1)
        XCTAssertEqual(seating.phase, .lowering)
        XCTAssertEqual(seating.note, "There is no room for another test mark. Seat the pen again.")
    }

    func testWithNoRoomForAMarkSeatingEndsWhenThePenIsSeated() {
        var seating = PenSeating()
        seating.begin(); seating.lowered()
        XCTAssertFalse(seating.confirmSeated(ticksAvailable: 0))
        XCTAssertEqual(seating.phase, .seated)
    }

    func testAPenAlreadySeatedCanBeTakenAsItIsButNotWhileTheLiftIsDown() {
        var seating = PenSeating()
        seating.skip()
        XCTAssertEqual(seating.phase, .seated)
        seating.begin(); seating.lowered()
        seating.skip()
        XCTAssertEqual(seating.phase, .holding)
    }

    // MARK: The heights for one pen

    func testAPenIsSeatedAtTheTouchHeightAndMarkedAtItsDrawingHeight() {
        let plan = PenSeatPlan.forPen(.fineliner, profile: .ta4, paper: paper, artwork: nil)
        XCTAssertEqual(plan.seatZ, 0.5, accuracy: 1e-9)
        XCTAssertEqual(plan.drawZ(trim: 0), 0.275, accuracy: 1e-9)
        XCTAssertEqual(plan.drawZ(trim: -0.1), 0.175, accuracy: 1e-9)
        XCTAssertEqual(plan.ticks, PenSeatSpot.maxTicks)
        XCTAssertTrue(plan.canLower(trim: 0))
        XCTAssertTrue(plan.canLower(trim: -0.1))
        XCTAssertFalse(plan.canLower(trim: -0.2), "0.275 mm of room is two steps, not three")
        XCTAssertTrue(plan.canRaise(trim: 0.2))
        XCTAssertFalse(plan.canRaise(trim: 0.3))
    }

    func testTheTestMarkIsDrawnAtTheLowestHeightTheJobGoesTo() {
        // A stroke's height follows its pressure, so a job goes a little above and below
        // its pen's setting. The mark shows the heaviest contact the job will make.
        let plan = PenSeatPlan.forPen(.fineliner, profile: .ta4, paper: paper, artwork: nil, jobLowestZ: 0.263)
        XCTAssertEqual(plan.drawZ(trim: 0), 0.263, accuracy: 1e-9)
        XCTAssertEqual(plan.drawZ(trim: -0.1), 0.163, accuracy: 1e-9)
        XCTAssertEqual(plan.seatZ, 0.5, accuracy: 1e-9)
        XCTAssertTrue(plan.canLower(trim: -0.1))
        XCTAssertFalse(plan.canLower(trim: -0.2))
    }

    func testAPensOwnHeightsMoveItsSeat() {
        var pen = PenPreset.fineliner
        pen.penDownZ = 1
        let plan = PenSeatPlan.forPen(pen, profile: .ta4, paper: paper, artwork: nil)
        XCTAssertEqual(plan.seatZ, 1.5, accuracy: 1e-9)
        XCTAssertEqual(plan.drawZ(trim: 0), 1.275, accuracy: 1e-9)
    }

    func testAKnifeIsSeatedWithoutATestCut() {
        var knife = PenPreset.fineliner
        knife.useKnife(for: .card)
        let plan = PenSeatPlan.forPen(knife, profile: .ta4, paper: paper, artwork: nil)
        XCTAssertEqual(plan.ticks, 0)
        XCTAssertEqual(plan.seatZ, 0.5, accuracy: 1e-9)
    }

    func testAFileIsSeatedAtTheHeightItDrawsAt() {
        let plan = PenSeatPlan.forFile(lowestZ: 0.25, profile: .ta4, paper: paper, artwork: nil)
        XCTAssertEqual(plan.seatZ, 0.25, accuracy: 1e-9)
        XCTAssertEqual(plan.drawZ(trim: 0), 0.25, accuracy: 1e-9)
        // The file sets its own heights: a faint mark means seating the pen again.
        XCTAssertFalse(plan.canLower(trim: 0))
        XCTAssertFalse(plan.canRaise(trim: 0))
        // A file that names no height is seated at the usual one, without a mark.
        let unknown = PenSeatPlan.forFile(lowestZ: nil, profile: .ta4, paper: paper, artwork: nil)
        XCTAssertEqual(unknown.seatZ, 0.5, accuracy: 1e-9)
        XCTAssertEqual(unknown.ticks, 0)
    }

    // MARK: On the Check screen

    private func readyJob() -> WorkspaceInputs {
        var inputs = WorkspaceInputs()
        inputs.link = .connected
        inputs.controllerResponded = true
        inputs.motorPowerConfirmed = true
        inputs.homed = true
        inputs.softLimitsEnabled = true
        inputs.penRaised = true
        inputs.artwork = ArtworkSummary(
            fileName: "Harbour chart.svg",
            layers: [PenLayerSummary(name: "Pen 1", penName: "Fineliner", passes: 1)]
        )
        inputs.fit = .fits
        return inputs
    }

    func testAPenThatWasNotSeatedBlocksTheStart() {
        var inputs = readyJob()
        inputs.penSeat = .needed
        let screen = Workspace.check(inputs)
        XCTAssertEqual(screen.id, "check.alignPen")
        XCTAssertEqual(screen.title, "Align the pen")
        XCTAssertEqual(screen.bar.buttons.map(\.title), ["Already seated", "Align pen"])
        XCTAssertEqual(screen.bar.button(.alignPen)?.enabled, true)
        XCTAssertNil(screen.bar.button(.startPlot))
        XCTAssertEqual(screen.checklist[2].title, "Pen height")
        XCTAssertEqual(screen.checklist[2].tone, .warning)
        // A pen already clamped would be pushed into the paper by the lift coming down.
        XCTAssertEqual(screen.callout?.title, "Before the lift comes down")
        XCTAssertEqual(
            screen.callout?.body,
            "Loosen the clamp so the pen can slide up, or take the pen out. The lift lowers by a fixed distance: "
                + "a pen clamped while it was raised is driven into the paper by that distance."
        )
        XCTAssertFalse(Workspace.canStart(inputs))

        // Even a framed job does not start with an unseated pen.
        inputs.framed = true
        XCTAssertEqual(Workspace.check(inputs).id, "check.alignPen")
        XCTAssertFalse(Workspace.canStart(inputs))
        inputs.penSeat = .seated
        XCTAssertEqual(Workspace.check(inputs).id, "check.ready")
        XCTAssertTrue(Workspace.canStart(inputs))
    }

    func testASeatedPenCanBeAlignedAgain() {
        // A pen swapped by hand for another of the same kind looks the same to the app.
        var inputs = readyJob()
        inputs.penSeat = .seated
        inputs.penSeatingInUse = true
        XCTAssertEqual(
            Workspace.check(inputs).bar.buttons.map(\.title),
            ["Back to artwork", "Realign pen", "Frame plot area"]
        )
        inputs.framed = true
        let ready = Workspace.check(inputs)
        XCTAssertEqual(ready.bar.buttons.map(\.title), ["Realign pen", "Frame again", "Start plot"])
        XCTAssertEqual(ready.bar.button(.alignPen)?.enabled, true)
        XCTAssertTrue(Workspace.canAlignPen(inputs))
        XCTAssertEqual(ready.checklist[2].detail, "Pen 1 · Fineliner · 1 pass. Seated at its drawing height.")
        // Where seating is not in use, the screens are as they were.
        inputs.penSeatingInUse = false
        XCTAssertEqual(Workspace.check(inputs).bar.buttons.map(\.title), ["Frame again", "Start plot"])
    }

    func testWhileTheLiftHoldsThePenNothingElseMoves() {
        var inputs = readyJob()
        inputs.penSeat = .holding
        let screen = Workspace.check(inputs)
        XCTAssertEqual(screen.id, "check.seatPen")
        XCTAssertEqual(screen.title, "Seat the pen")
        XCTAssertEqual(screen.bar.buttons.map(\.title), ["Cancel", "Pen is seated"])
        XCTAssertEqual(
            screen.callout?.body,
            "Loosen the clamp, let the tip rest on the paper under its own weight, then tighten the clamp. Do not press down."
        )
        XCTAssertFalse(Workspace.canFrame(inputs))
        XCTAssertFalse(Workspace.canAlignPen(inputs))
        XCTAssertEqual(Workspace.lockedStage(inputs), .check)

        inputs.penSeatNote = "The pen is as low as it goes. Seat it again so its tip rests on the paper."
        XCTAssertTrue(Workspace.check(inputs).callout?.body.hasPrefix("The pen is as low as it goes.") == true)
    }

    func testLoweringAndMarkingOfferNothingToPress() {
        var inputs = readyJob()
        inputs.penSeat = .lowering
        XCTAssertEqual(Workspace.check(inputs).id, "check.penLowering")
        XCTAssertTrue(Workspace.check(inputs).bar.buttons.isEmpty)
        inputs.penSeat = .marking
        XCTAssertEqual(Workspace.check(inputs).id, "check.penMarking")
        XCTAssertTrue(Workspace.check(inputs).bar.buttons.isEmpty)
        XCTAssertEqual(Workspace.lockedStage(inputs), .check)
    }

    func testATestMarkIsJudgedInThreeWays() {
        var inputs = readyJob()
        inputs.penSeat = .judging
        let screen = Workspace.check(inputs)
        XCTAssertEqual(screen.id, "check.judgeMark")
        XCTAssertEqual(screen.bar.buttons.map(\.title), ["Too faint", "Too heavy", "Looks good"])
        XCTAssertEqual(screen.bar.buttons.map(\.action), [.markTooFaint, .markTooHeavy, .markLooksGood])
        XCTAssertTrue(screen.bar.buttons.allSatisfy(\.enabled))
    }

    func testAKnifeIsSeatedInItsOwnWords() {
        var inputs = readyJob()
        inputs.seatingKnife = true
        inputs.penSeat = .needed
        XCTAssertEqual(Workspace.check(inputs).title, "Align the knife")
        XCTAssertEqual(Workspace.check(inputs).bar.buttons.map(\.title), ["Already seated", "Align knife"])
        inputs.penSeat = .holding
        XCTAssertEqual(
            Workspace.check(inputs).callout?.body,
            "Loosen the clamp, let the blade rest on the material under its own weight, then tighten the clamp. Do not press down."
        )
    }

    func testAPlotterThatIsNotReadyComesBeforeThePen() {
        var inputs = readyJob()
        inputs.penSeat = .needed
        inputs.homed = false
        XCTAssertEqual(Workspace.check(inputs).id, "check.machineNotReady")
        XCTAssertFalse(Workspace.canAlignPen(inputs))
    }

    // MARK: At a pen change

    func testAPenChangeThatHoldsTheLiftSaysHowToSeatTheNewPen() {
        var inputs = readyJob()
        inputs.framed = true
        var run = PlotRun(kind: .plot, estimatedTotal: 600, now: 0)
        run.streamerReported(.waitingForPenChange, progress: 0.5, now: 100)
        inputs.run = run
        inputs.pauseLabel = "Fineliner 0.3 mm, blue"
        inputs.pauseSeatsPen = true
        let screen = Workspace.plot(inputs)
        XCTAssertEqual(screen.title, "Load Fineliner 0.3 mm, blue")
        XCTAssertEqual(screen.callout?.title, "Seat the new pen")
        XCTAssertEqual(
            screen.callout?.body,
            "The lift is holding at the seating height over the corner of the sheet. Swap the pen, let its tip rest "
                + "on the paper, tighten the clamp, then continue."
        )
    }

    func testThePenChangeNoticeAsksForThePenToBeSeated() {
        XCTAssertEqual(
            PenChangeAlert.make(for: "Fineliner 0.3 mm, blue", seatsPen: true).body,
            "Load Fineliner 0.3 mm, blue and rest its tip on the paper, then tap Continue."
        )
        // A job from a file leaves the pen raised: nothing is said about seating.
        XCTAssertEqual(PenChangeAlert.make(for: "Fineliner 0.3 mm, blue").body, "Load Fineliner 0.3 mm, blue, then tap Continue.")
    }
}
