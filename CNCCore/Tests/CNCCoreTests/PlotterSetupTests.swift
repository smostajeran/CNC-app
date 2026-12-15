import XCTest
@testable import CNCCore

/// The rules of the plotter setup: which step comes next, what stops one, and what
/// is read from the answers.
final class PlotterSetupTests: XCTestCase {
    private func connected() -> SetupFacts {
        var facts = SetupFacts()
        facts.connected = true
        facts.bedX = 390
        facts.bedY = 200
        facts.stepsPerMmX = 80
        facts.stepsPerMmY = 80
        return facts
    }

    private func finished() -> SetupFacts {
        var facts = connected()
        facts.powerConfirmed = true
        facts.homed = true
        facts.guardOn = true
        facts.completedBefore = true
        return facts
    }

    // MARK: Order

    func testANewPlotterGoesThroughEveryStepInOrder() {
        var facts = connected()
        var progress = SetupProgress()
        XCTAssertEqual(PlotterSetup.firstOpenStep(facts, progress), .power)

        facts.powerConfirmed = true
        XCTAssertEqual(PlotterSetup.firstOpenStep(facts, progress), .direction)

        progress.directionX = .confirmed
        XCTAssertEqual(PlotterSetup.firstOpenStep(facts, progress), .direction, "one rail is not both")
        progress.directionY = .confirmed
        XCTAssertEqual(PlotterSetup.firstOpenStep(facts, progress), .home)

        facts.homed = true
        XCTAssertEqual(PlotterSetup.firstOpenStep(facts, progress), .bedSize)

        progress.bedSaved = true
        XCTAssertEqual(PlotterSetup.firstOpenStep(facts, progress), .bedSize, "the guard is not settled yet")
        facts.guardOn = true
        XCTAssertEqual(PlotterSetup.firstOpenStep(facts, progress), .pen)

        XCTAssertFalse(PlotterSetup.readyToFinish(facts, progress))
        progress.penSet = true
        XCTAssertEqual(PlotterSetup.firstOpenStep(facts, progress), .finish)
        XCTAssertTrue(PlotterSetup.readyToFinish(facts, progress))
        XCTAssertFalse(PlotterSetup.isDone(.finish, facts, progress), "Done has not been tapped")
    }

    /// After a power cycle only home has to be found again.
    func testAPlotterSetUpBeforeOnlyNeedsHome() {
        var facts = finished()
        facts.homed = false
        let progress = SetupProgress()
        XCTAssertEqual(PlotterSetup.firstOpenStep(facts, progress), .home)
        facts.homed = true
        XCTAssertEqual(PlotterSetup.firstOpenStep(facts, progress), .finish)
        XCTAssertTrue(PlotterSetup.summary(facts, progress).allSatisfy(\.done))
    }

    func testTheStepsFollowOneAnother() {
        XCTAssertNil(SetupStep.power.previous)
        XCTAssertEqual(SetupStep.power.next, .direction)
        XCTAssertEqual(SetupStep.finish.previous, .pen)
        XCTAssertNil(SetupStep.finish.next)
    }

    // MARK: Direction

    func testAnAnswerDecidesWhatHappensToTheRail() {
        XCTAssertEqual(PlotterSetup.answer(.awayFromSwitch).check, .confirmed)
        XCTAssertFalse(PlotterSetup.answer(.awayFromSwitch).reverse)
        XCTAssertTrue(PlotterSetup.answer(.towardSwitch).reverse)
        XCTAssertEqual(PlotterSetup.answer(.didNotMove).check, .stuck)
        XCTAssertFalse(PlotterSetup.answer(.didNotMove).reverse)
        XCTAssertFalse(PlotterSetup.answer(.awayFromSwitch).exchangeRails)
    }

    /// On the Bachin 3C TA4 the "left–right" test move goes front–back: the plotter's X
    /// and Y motors are the other way round. Both rails are then tested again.
    func testThePenMovingAlongTheOtherRailExchangesTheRails() {
        let outcome = PlotterSetup.answer(.otherRail)
        XCTAssertTrue(outcome.exchangeRails)
        XCTAssertFalse(outcome.reverse)
        XCTAssertEqual(outcome.check, .untested)

        var facts = SetupFacts()
        facts.connected = true
        var progress = SetupProgress()
        XCTAssertFalse(PlotterSetup.lead(.direction, facts, progress).contains("exchanged"))
        progress.railsExchanged = true
        XCTAssertTrue(PlotterSetup.lead(.direction, facts, progress).contains("exchanged"))
        XCTAssertEqual(SetupAxis.x.other, .y)
        XCTAssertEqual(SetupAxis.y.other, .x)
    }

    /// A rail that was turned around is moved once more before it counts, even on a
    /// plotter that was set up before.
    func testARailThatWasTurnedAroundIsTestedAgain() {
        let facts = finished()
        var progress = SetupProgress()
        XCTAssertTrue(PlotterSetup.isDone(.direction, facts, progress))

        progress.setDirection(.y, .reversed)
        XCTAssertFalse(PlotterSetup.isDone(.direction, facts, progress))
        progress.setDirection(.y, .moved)
        XCTAssertFalse(PlotterSetup.isDone(.direction, facts, progress))
        progress.setDirection(.y, .stuck)
        XCTAssertFalse(PlotterSetup.isDone(.direction, facts, progress))
        progress.setDirection(.y, .confirmed)
        XCTAssertTrue(PlotterSetup.isDone(.direction, facts, progress))
        XCTAssertEqual(progress.direction(.x), .untested)
    }

    // MARK: What stops a step

    func testNothingMovesWithoutConnectionAndPower() {
        var facts = SetupFacts()
        let progress = SetupProgress()
        for step in SetupStep.allCases {
            XCTAssertNotNil(PlotterSetup.blocker(step, facts, progress), "\(step)")
        }
        facts.connected = true
        XCTAssertNil(PlotterSetup.blocker(.power, facts, progress))
        for step in [SetupStep.direction, .home, .bedSize, .pen] {
            XCTAssertEqual(
                PlotterSetup.blocker(step, facts, progress)?.contains("Power step"), true,
                "a link does not confirm motor power: \(step)"
            )
        }
        facts.powerConfirmed = true
        XCTAssertNil(PlotterSetup.blocker(.direction, facts, progress))
        XCTAssertNil(PlotterSetup.blocker(.home, facts, progress))
    }

    func testTheBedIsMeasuredOnlyFromAHomeThatWasFound() {
        var facts = connected()
        facts.powerConfirmed = true
        let progress = SetupProgress()
        XCTAssertEqual(PlotterSetup.blocker(.bedSize, facts, progress)?.contains("Find home"), true)
        facts.homed = true
        XCTAssertNil(PlotterSetup.blocker(.bedSize, facts, progress))
        facts.locked = true
        XCTAssertNotNil(PlotterSetup.blocker(.bedSize, facts, progress))
        XCTAssertFalse(PlotterSetup.isDone(.home, facts, progress), "a locked plotter has lost its place")
    }

    /// A locked plotter refuses every move but finding home.
    func testALockedPlotterCanStillFindHome() {
        var facts = connected()
        facts.powerConfirmed = true
        facts.locked = true
        let progress = SetupProgress()
        XCTAssertNil(PlotterSetup.blocker(.home, facts, progress))
        XCTAssertNotNil(PlotterSetup.blocker(.direction, facts, progress))
        XCTAssertNotNil(PlotterSetup.blocker(.pen, facts, progress))
    }

    func testASwitchThatIsAlreadyPressedStopsFindingHome() {
        var facts = connected()
        facts.powerConfirmed = true
        facts.homed = true
        facts.switchPressed = true
        XCTAssertNotNil(PlotterSetup.blocker(.home, facts, SetupProgress()))
        XCTAssertNotNil(PlotterSetup.blocker(.bedSize, facts, SetupProgress()))
        XCTAssertFalse(PlotterSetup.isDone(.home, facts, SetupProgress()))
        facts.switchPressed = false
        XCTAssertNil(PlotterSetup.blocker(.home, facts, SetupProgress()))
        XCTAssertNil(PlotterSetup.blocker(.bedSize, facts, SetupProgress()))
    }

    func testHomingRefusalsDoNotSuggestReversingTheRail() {
        for reply in ["error:8", "error:9"] {
            let failure = SetupHomeFailure(GRBLClientError.rejected(command: "$H", reply: reply))
            XCTAssertFalse(failure.canReverseDirection)
            XCTAssertFalse(failure.requiresSwitchCheck)
            XCTAssertTrue(failure.message.contains(reply))
        }
        XCTAssertTrue(SetupHomeFailure(GRBLClientError.alarm(command: "$H", reply: "ALARM:9")).canReverseDirection)
        XCTAssertFalse(SetupHomeFailure(GRBLClientError.alarm(command: "$$", reply: "ALARM:9")).canReverseDirection)
    }

    func testFailedPullOffRequiresSwitchCheckBeforeRetry() {
        var facts = connected()
        facts.powerConfirmed = true
        var progress = SetupProgress()
        progress.homeProblem = SetupHomeFailure(GRBLClientError.alarm(command: "$H", reply: "ALARM:8"))
        XCTAssertFalse(progress.homeProblem!.canReverseDirection)
        XCTAssertNotNil(PlotterSetup.blocker(.home, facts, progress))
        progress.homeProblem = nil
        XCTAssertNil(PlotterSetup.blocker(.home, facts, progress))
    }

    func testARunningPlotStopsEveryMove() {
        var facts = finished()
        facts.jobRunning = true
        for step in [SetupStep.direction, .home, .bedSize, .pen] {
            XCTAssertNotNil(PlotterSetup.blocker(step, facts, SetupProgress()), "\(step)")
        }
    }

    // MARK: Bed size

    func testTheBedIsReadFromWhereThePenStands() {
        var facts = connected()
        XCTAssertNotEqual(PlotterSetup.measuredBed(facts), .ready(x: 0, y: 0))

        facts.headX = 286.7
        facts.headY = 191.2
        XCTAssertEqual(PlotterSetup.measuredBed(facts), .ready(x: 286, y: 191), "rounded down, never up")

        facts.headX = 30
        guard case .notYet(let tooNear) = PlotterSetup.measuredBed(facts) else {
            return XCTFail("30 mm is not a bed")
        }
        XCTAssertTrue(tooNear.contains("farther"))

        facts.headX = -40
        guard case .notYet(let wrongSide) = PlotterSetup.measuredBed(facts) else {
            return XCTFail("a pen behind home measures nothing")
        }
        XCTAssertTrue(wrongSide.contains("wrong side"))

        facts.headX = 5_000
        guard case .notYet = PlotterSetup.measuredBed(facts) else {
            return XCTFail("five metres is not believed")
        }
    }

    /// While measuring, the plotter's own guard is off: the app must not send the pen
    /// back into the switches.
    func testMeasuringNeverMovesThePenBackPastHome() {
        var facts = connected()
        XCTAssertEqual(PlotterSetup.measuringMove(dx: 10, dy: 0, facts: facts).dx, 0, "position not known yet")

        facts.headX = 4
        facts.headY = 120
        var move = PlotterSetup.measuringMove(dx: -10, dy: -50, facts: facts)
        XCTAssertEqual(move.dx, -4)
        XCTAssertEqual(move.dy, -50)

        move = PlotterSetup.measuringMove(dx: 50, dy: 1, facts: facts)
        XCTAssertEqual(move.dx, 50)
        XCTAssertEqual(move.dy, 1)

        facts.headX = -0.2
        XCTAssertEqual(PlotterSetup.measuringMove(dx: -1, dy: 0, facts: facts).dx, 0)
    }

    func testTheBedStepIsOpenWhileMeasuringAndUntilTheGuardIsSettled() {
        var facts = finished()
        var progress = SetupProgress()
        XCTAssertTrue(PlotterSetup.isDone(.bedSize, facts, progress))

        progress.measuring = true
        XCTAssertFalse(PlotterSetup.isDone(.bedSize, facts, progress))
        progress.measuring = false

        // The guard refused the pen and is still on: nothing can be drawn like that.
        facts.guardStopsPen = true
        XCTAssertFalse(PlotterSetup.isDone(.bedSize, facts, progress))
        facts.guardOn = false
        XCTAssertTrue(PlotterSetup.isDone(.bedSize, facts, progress))
        XCTAssertTrue(PlotterSetup.guardText(facts).contains("stays off"))
    }

    // MARK: Ruler check

    func testLinesOfTheRightLengthChangeNothing() {
        XCTAssertEqual(PlotterSetup.rulerPlan(measuredX: 100.3, measuredY: 99.6, facts: finished()), .fine)
    }

    /// A line that came out 2 % long: 2 % fewer steps per millimetre, and the bed, which
    /// was measured in the same stretched millimetres, is 2 % larger than its number.
    func testALongLineLowersTheScaleAndGrowsTheBed() {
        let plan = PlotterSetup.rulerPlan(measuredX: 102, measuredY: 100, facts: finished())
        guard case .correct(let stepsX, let stepsY, let bedX, let bedY) = plan else {
            return XCTFail("\(plan)")
        }
        XCTAssertEqual(try XCTUnwrap(stepsX), 80 * 100 / 102, accuracy: 0.001)
        XCTAssertNil(stepsY, "the other rail was right")
        XCTAssertEqual(bedX, 397)
        XCTAssertEqual(bedY, 200)
    }

    func testNumbersThatCannotBeRightAreNotUsed() {
        for (x, y) in [(0.0, 100.0), (100.0, -3.0), (10.0, 100.0), (100.0, 300.0)] {
            guard case .unusable = PlotterSetup.rulerPlan(measuredX: x, measuredY: y, facts: finished()) else {
                return XCTFail("\(x), \(y)")
            }
        }
        var unread = finished()
        unread.stepsPerMmX = nil
        guard case .unusable = PlotterSetup.rulerPlan(measuredX: 103, measuredY: 100, facts: unread) else {
            return XCTFail("the scale has not been read")
        }
    }

    func testTheTestLinesNeedRoom() {
        var facts = finished()
        XCTAssertTrue(PlotterSetup.rulerLinesFit(facts))
        facts.bedY = 110
        XCTAssertFalse(PlotterSetup.rulerLinesFit(facts))
    }

    // MARK: Wording

    /// The setup is for someone who has never heard of a controller setting.
    func testNothingIsSaidInControllerTerms() {
        var texts: [String] = []
        var variants: [(SetupFacts, SetupProgress)] = []
        var measuring = SetupProgress()
        measuring.measuring = true
        var locked = finished()
        locked.locked = true
        locked.switchPressed = true
        locked.homed = false
        var guardOff = finished()
        guardOff.guardStopsPen = true
        var running = finished()
        running.jobRunning = true
        var away = connected()
        away.powerConfirmed = true
        away.homed = true
        away.headX = 12
        away.headY = -30
        variants.append((SetupFacts(), SetupProgress()))
        variants.append((connected(), SetupProgress()))
        variants.append((finished(), measuring))
        variants.append((locked, SetupProgress()))
        variants.append((guardOff, SetupProgress()))
        variants.append((running, SetupProgress()))
        variants.append((away, measuring))

        for (facts, progress) in variants {
            for step in SetupStep.allCases {
                texts.append(step.name)
                texts.append(PlotterSetup.title(step))
                texts.append(PlotterSetup.lead(step, facts, progress))
                if let blocker = PlotterSetup.blocker(step, facts, progress) { texts.append(blocker) }
            }
            texts.append(PlotterSetup.guardText(facts))
            texts += PlotterSetup.summary(facts, progress).map(\.value)
            if case .notYet(let why) = PlotterSetup.measuredBed(facts) { texts.append(why) }
            for (x, y) in [(0.0, 100.0), (100.0, 300.0), (103.0, 100.0)] {
                if case .unusable(let why) = PlotterSetup.rulerPlan(measuredX: x, measuredY: y, facts: facts) {
                    texts.append(why)
                }
            }
        }
        for check in [DirectionCheck.untested, .moved, .confirmed, .reversed, .stuck] {
            texts.append(PlotterSetup.directionNote(check))
        }
        texts += SetupAxis.allCases.flatMap { [$0.name, $0.title] }

        let jargon = ["$", "GRBL", "soft limit", "Soft limit", "G54", "steps/mm", "Alarm", "firmware", "wizard", "calibrat"]
        for text in texts {
            XCTAssertFalse(text.isEmpty)
            for word in jargon {
                XCTAssertFalse(text.contains(word), "“\(word)” in: \(text)")
            }
        }
    }

    func testTheSummaryNamesTheBedAndTheGuard() {
        var facts = finished()
        var rows = PlotterSetup.summary(facts, SetupProgress())
        XCTAssertEqual(rows.map(\.step), [.power, .direction, .home, .bedSize, .pen])
        XCTAssertEqual(rows[3].value, "390 × 200 mm, edge guard on")

        facts.guardStopsPen = true
        facts.guardOn = false
        rows = PlotterSetup.summary(facts, SetupProgress())
        XCTAssertEqual(rows[3].value, "390 × 200 mm, edge guard off for the pen")
        XCTAssertTrue(rows[3].done)

        facts.completedBefore = false
        rows = PlotterSetup.summary(facts, SetupProgress())
        XCTAssertFalse(rows[3].done)
        XCTAssertEqual(rows[3].value, "390 × 200 mm, not saved yet")
    }
}
