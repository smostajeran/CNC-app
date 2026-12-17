import CNCCore
import Foundation

/// Goes through the plotter setup with the app model against a simulated plotter, and
/// checks what the app shows against what the plotter then holds.
///
/// The simulated plotter keeps the rules of the GRBL 1.1 source: it refuses settings and
/// jogs while a move runs, answers homing only when the cycle ends, leaves the work offset
/// out of most status reports, and homes to a negative machine position as a stock build
/// does. It can refuse or fail on request.
/// Nothing here opens a port or the network, and the saved machine profile is not touched.
@MainActor
enum CalibrationRehearsal {
    /// Returns what went wrong; empty when every step did what it should.
    ///
    /// - Parameter shot: called with a name and the model at moments worth drawing:
    ///   "direction", "home-not-found", "measuring" and "finish".
    static func run(shot: ((String, AppModel) async -> Void)? = nil) async -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        let plotter = SimulatedPlotter()
        plotter.homingSeconds = 0.4
        // As an earlier calibration can leave a plotter: X homing to its high end, and
        // soft limits on, which on a stock build refuse every pen lift.
        plotter.set("$23", 2)
        plotter.set("$20", 1)
        let model = AppModel(transport: plotter, workStore: nil)
        // The pen's seating has its own run-through, which switches this on.
        model.requiresPenSeating = false
        model.savesMachineProfile = false
        model.machine = .ta4

        let client = model.client
        func jogsSent() -> Int { plotter.lines.filter { $0.hasPrefix("$J=") }.count }
        func idle() async -> Bool { await settled { model.controllerTask == nil } }
        func headIs(_ x: Double, _ y: Double) -> Bool {
            guard let head = model.liveHeadPosition else { return false }
            return abs(head.x - x) < 0.01 && abs(head.y - y) < 0.01
        }

        let address = PlotterEndpoint.scheme + "rehearsal:23"
        let connecting = Task.detached { try client.connect(path: address) }
        do {
            try await connecting.value
        } catch {
            return ["the simulated plotter did not connect: \(error.localizedDescription)"]
        }
        guard await settled({ model.isConnected }) else {
            model.disconnect()
            return ["the app did not show the simulated plotter as connected"]
        }
        // The settings are read once the plotter first reports its status.
        if !(await settled(within: 5) { model.controllerSettingsRead }) {
            model.refreshControllerSettingsLight()
        }
        check(
            await settled { model.controllerSettingsRead && model.controllerTask == nil },
            "the plotter's settings were not read"
        )

        // Power. A link alone does not confirm motor power: nothing moves before it is.
        model.openSetup()
        check(model.showCalibrationWizard, "the setup did not open")
        check(model.setupStep == .power, "a new plotter's setup did not open at Power")
        model.setupTestMove(.x)
        check(model.lastError?.contains("Power step") == true, "a move before power was confirmed was not refused")
        check(jogsSent() == 0, "a move was sent before power was confirmed")
        model.lastError = nil
        model.confirmMotorsPowered(true)
        check(
            PlotterSetup.firstOpenStep(model.setupFacts, model.setupProgress) == .direction,
            "Direction did not follow Power"
        )
        model.setupStep = .direction

        // The plotter's soft limits refuse the pen. The setup says so and offers the way
        // out, and the plotter is not locked by it.
        model.setupTestMove(.x)
        check(await idle(), "the refused test move never finished")
        check(model.machine.softLimitsBlockPenLift, "the refused pen lift was not remembered")
        check(
            model.lastError?.contains("does not let the pen rise") == true,
            "the refused pen lift was not explained: \(model.lastError ?? "nothing shown")"
        )
        check(model.setupFacts.guardStopsPen && model.setupFacts.guardOn, "the setup does not show that the guard stops the pen")
        check(model.setupProgress.directionX == .untested, "a move that was refused counts as made")
        check(plotter.alarmCount == 0, "the refused pen lift locked the plotter")
        model.lastError = nil
        model.turnSoftLimitsOff()
        check(await idle(), "turning the guard off never finished")
        check(plotter.setting("$20") == 0 && !model.machine.softLimitsEnabled, "the guard was not turned off")

        // Direction. The reported fault: a rail turned around while the test move is
        // still running.
        let beforeMove = plotter.machinePosition.x
        model.setupTestMove(.x)
        check(await idle(), "the test move never finished")
        check(model.setupProgress.directionX == .moved, "the test move did not ask which way the pen went")
        model.setupAnswer(.x, .towardSwitch)
        check(model.controllerTask != nil, "turning X around did not show as in progress")
        check(!model.machine.invertX, "X showed as turned around before the plotter confirmed it")
        check(await idle(), "turning X around never finished")
        check(abs(plotter.machinePosition.x - beforeMove - PlotterSetup.testMove) < 0.001, "the test move did not reach the plotter")
        check(plotter.setting("$3") == 1, "the plotter does not hold the new X direction")
        check(model.machine.invertX, "the app does not show X as turned around after the plotter confirmed it")
        check(model.setupProgress.directionX == .reversed, "a rail that was turned around is not tested again")
        check(model.lastError == nil, "turning X around reported: \(model.lastError ?? "")")
        check(!client.consoleLines.contains("error:8"), "a setting was sent while the head was moving")
        check(!model.xyHomedThisSession, "a turned rail left the position trusted")
        await shot?("direction", model)
        model.setupTestMove(.x)
        check(await idle(), "the second test move never finished")
        model.setupAnswer(.x, .awayFromSwitch)
        check(model.setupProgress.directionX == .confirmed, "X was not confirmed")

        // A turn the plotter refuses must leave the app showing what the plotter has.
        plotter.refuses = ["$3"]
        model.setupTestMove(.y)
        check(await idle(), "the Y test move never finished")
        model.setupAnswer(.y, .towardSwitch)
        check(await idle(), "the refused turn never finished")
        check(!model.machine.invertY, "Y shows as turned around although the plotter refused it")
        check(plotter.setting("$3") == 1, "a refused turn changed the plotter")
        check(model.lastError != nil, "a refused turn was not reported")
        check(model.setupProgress.directionY == .moved, "after a refused turn the question was not asked again")
        plotter.refuses = []
        model.lastError = nil
        model.setupAnswer(.y, .didNotMove)
        check(
            !PlotterSetup.isDone(.direction, model.setupFacts, model.setupProgress),
            "a rail that did not move counted as checked"
        )
        model.setupTestMove(.y)
        check(await idle(), "the Y test move never finished")
        model.setupAnswer(.y, .awayFromSwitch)
        check(
            PlotterSetup.isDone(.direction, model.setupFacts, model.setupProgress),
            "Direction is not done after both rails were confirmed"
        )

        // A switch that does not release needs a fresh input check, not a direction change.
        plotter.set("$22", 0)
        model.setupStep = .home
        plotter.homingOutcome = .switchDoesNotRelease
        model.setupFindHome()
        check(await idle(), "the failed switch pull-off never finished")
        check(model.setupProgress.homeProblem == .switchDidNotRelease, "the switch pull-off failure was misclassified")
        let directionBeforeCheck = plotter.setting("$3")
        model.setupHomeWentWrongWay(.x)
        check(plotter.setting("$3") == directionBeforeCheck, "the app reversed a rail after a switch pull-off failure")
        model.setupCheckHomeSwitches()
        check(await idle(), "checking the pressed switch never finished")
        check(model.status.pins.x && model.lastError?.contains("inputs: X") == true, "the active X switch was not shown")
        model.setupFindHome()
        check(plotter.homingCycles == 1, "the app retried homing with a switch still active")
        plotter.limitPins = ""
        model.setupCheckHomeSwitches()
        check(await idle(), "checking the released switch never finished")
        check(model.setupProgress.homeProblem == nil && !model.status.pins.anyXYLimit, "a clear report did not allow retry")

        // The next try seeks the wrong end and finds no switch.
        plotter.homingOutcome = .findsNoSwitch
        model.setupFindHome()
        check(await idle(), "the failed search for home never finished")
        check(!model.xyHomedThisSession, "a failed search left the app showing home as found")
        check(model.setupProgress.homeProblem == .switchNotFound, "the failed search was not explained in the step")
        check(plotter.setting("$22") == 1, "homing was not switched on")
        check(Int(plotter.setting("$23") ?? 0) & 3 == 3, "home does not seek the low end of both rails")
        await shot?("home-not-found", model)

        // The pen went away from the Y switch: that rail is turned around, with the
        // plotter still locked, and home then runs the other way.
        model.setupHomeWentWrongWay(.y)
        check(await idle(), "turning Y around never finished")
        check(plotter.setting("$3") == 3, "the plotter does not hold the new Y direction")
        check(Int(plotter.setting("$23") ?? 0) & 3 == 3, "turning a rail after a failed search moved the home end")
        check(model.setupProgress.homeTurned == .y && model.setupProgress.homeProblem == nil, "the step does not say that Y was turned around")
        check(model.lastError == nil, "turning Y around reported: \(model.lastError ?? "")")

        // Home counts as found when the plotter says so, and not before.
        plotter.homingOutcome = .succeeds
        model.setupFindHome()
        check(!model.xyHomedThisSession, "the app showed home as found before the cycle ended")
        check(await idle(), "finding home never finished")
        check(model.xyHomedThisSession, "the plotter found home but the app does not show it: \(model.setupProgress.homeProblem?.message ?? "")")
        check(model.workZeroKnown, "work zero was not set at home")
        check(plotter.homingCycles == 3, "the plotter ran \(plotter.homingCycles) homing cycles, not three")
        check(!plotter.homingBeganDuringMove, "homing was sent while the head was still moving")

        // A stock GRBL build homes to a negative machine position. The app must still
        // place the head at the home corner and accept a job drawn forward from it.
        check(plotter.machinePosition.x < -100, "the simulated plotter did not home as a stock GRBL build does")
        check(model.machine.homingForcesOrigin == false, "the app did not learn where this plotter's machine zero is")
        check(await settled { headIs(0, 0) }, "the head is not shown at the home corner")
        let travelFindings = model
            .assessJobPreflight(gcode: "G21\nG90\nG0 Z5\nG0 X10 Y10\nG1 Z0 F1500\nG1 X100 Y100\nG0 Z5\n")
            .issues
            .filter { $0.message.contains("machine position") || $0.message.contains("work offset") || $0.message.contains("machine zero") }
        check(
            travelFindings.isEmpty,
            "a job inside the bed was refused: \(travelFindings.map { $0.message }.joined(separator: " "))"
        )

        // Bed size. The pen is taken to the far corner; it is never sent back past home.
        model.setupStep = .bedSize
        plotter.set("$20", 1)
        model.setupBeginMeasuring()
        model.setCalibrationWizardOpen(false)
        check(model.showCalibrationWizard, "Close abandoned an in-flight guard change")
        check(await idle(), "the trial measurement never began")
        check(plotter.setting("$20") == 0 && model.setupProgress.guardWasOn, "the plotter's actual guard setting was lost")
        model.setupCancelMeasuring()
        check(await idle(), "cancelling the trial measurement never finished")
        check(plotter.setting("$20") == 1 && !model.setupProgress.measuring, "cancelling left the guard off")
        model.setupBeginMeasuring()
        check(await idle(), "getting ready to measure never finished")
        check(model.setupProgress.measuring, "measuring did not begin: \(model.lastError ?? "")")
        check(plotter.machinePosition.z == 5, "the pen was not raised before measuring")
        let jogsBefore = jogsSent()
        model.setupJog(dx: -10, dy: 0)
        check(await idle(), "checking the home corner never finished")
        check(jogsSent() == jogsBefore, "the pen was sent back past the home corner")
        model.setupJog(dx: 10, dy: 0)
        check(await idle(), "the first measurement step never finished")
        model.setupJog(dx: -10, dy: 0)
        model.setupJog(dx: -10, dy: 0)
        check(await idle(), "returning to the home corner never finished")
        check(headIs(0, 0) && jogsSent() == jogsBefore + 2, "two quick taps moved the pen past home")
        model.setupJog(dx: 285.6, dy: 190.3)
        check(await idle(), "moving to the far corner never finished")
        check(await settled { headIs(285.6, 190.3) }, "the pen did not reach the far corner")
        check(
            PlotterSetup.measuredBed(model.setupFacts) == .ready(x: 285, y: 190),
            "the bed was not read from where the pen stands"
        )
        await shot?("measuring", model)

        // Saving: home is found again, and the guard is tried and left off, because on
        // this build it refuses the pen.
        let alarmsBefore = plotter.alarmCount
        model.setupSaveBed(x: 285, y: 190)
        check(!model.xyHomedThisSession, "home showed as found while the bed size was being saved")
        check(await idle(), "saving the bed size never finished")
        check(model.lastError == nil, "saving the bed size reported: \(model.lastError ?? "")")
        check(plotter.setting("$130") == 285 && plotter.setting("$131") == 190, "the bed size did not reach the plotter")
        check(model.machine.travelX == 285 && model.machine.travelY == 190, "the app does not show the saved bed size")
        check(plotter.setting("$20") == 0 && !model.machine.softLimitsEnabled, "the guard was left on although it stops the pen")
        check(model.machine.softLimitsBlockPenLift && model.machine.softLimitsSetForPlotting, "the app does not accept the guard as settled")
        check(model.xyHomedThisSession && plotter.homingCycles == 4, "home was not found again with the new bed size")
        check(await settled { headIs(0, 0) }, "the head is not shown at the home corner after saving")
        check(plotter.alarmCount == alarmsBefore, "saving the bed size locked the plotter")
        check(!model.setupProgress.measuring, "measuring did not end with the save")
        check(
            PlotterSetup.isDone(.bedSize, model.setupFacts, model.setupProgress),
            "Bed size is not done after the save"
        )

        // Pen.
        model.setupStep = .pen
        model.penDown()
        // Pen down is the seating height, where a seated pen's tip rests on the paper.
        check(await settled { abs(plotter.machinePosition.z - model.machine.penSeatZ) < 0.001 }, "the pen did not come down")
        model.setupPenIsSet()
        check(await settled { plotter.machinePosition.z == 5 }, "the pen was not left raised")
        check(model.setupProgress.penSet, "the pen does not count as set")

        // The size check: two lines of 100 mm, one measured at 102 mm. The scale drops
        // by that ratio and the bed, measured in the old millimetres, grows by it.
        model.setupStep = .finish
        model.setupDrawRulerLines()
        check(await idle(), "drawing the test lines never finished")
        check(model.lastError == nil, "drawing the test lines reported: \(model.lastError ?? "")")
        check(model.setupProgress.linesDrawn, "the test lines do not wait to be measured")
        check(await settled { headIs(110, 110) }, "the test lines did not end where they should")
        check(plotter.machinePosition.z == 5, "the pen was left down after the test lines")
        model.setupApplyRuler(measuredX: 102, measuredY: 100)
        check(await idle(), "correcting the size never finished")
        check(model.lastError == nil, "correcting the size reported: \(model.lastError ?? "")")
        check(abs((plotter.setting("$100") ?? 0) - 80 * 100 / 102) < 0.001, "the corrected scale did not reach the plotter")
        check(plotter.setting("$101") == 80, "the rail that measured right was changed")
        check(plotter.setting("$130") == 290 && model.machine.travelX == 290, "the bed was not saved again with the corrected scale")
        check(model.xyHomedThisSession && model.setupProgress.sizeCorrected, "the correction did not end with home found")

        // The edge of the bed, traced with the pen up.
        let tracedFrom = plotter.lines.count
        model.setupTraceEdge()
        check(await idle(), "tracing the edge never finished")
        check(model.lastError == nil, "tracing the edge reported: \(model.lastError ?? "")")
        check(
            plotter.lines.dropFirst(tracedFrom).filter { $0.hasPrefix("$J=G53") }.count == 5,
            "the edge was not traced corner by corner"
        )
        check(await settled { headIs(0, 0) }, "tracing the edge did not end at home")

        // Finish.
        let stillOpen = PlotterSetup.summary(model.setupFacts, model.setupProgress)
            .filter { !$0.done }
            .map { $0.step.name }
            .joined(separator: ", ")
        check(
            PlotterSetup.readyToFinish(model.setupFacts, model.setupProgress),
            "the setup is not ready to finish: \(stillOpen)"
        )
        await shot?("finish", model)
        model.finishSetup()
        check(!model.showCalibrationWizard, "the setup did not close")
        check(model.machine.commissioningComplete, "the plotter does not count as set up")
        check(model.coordinator.busyReason == nil, "the closed setup left the plotter marked as busy")
        check(
            PlotterSetup.firstOpenStep(model.setupFacts, SetupProgress()) == .finish,
            "a plotter that was just set up asks for a step again"
        )

        failures += await penAndJobChecks(model: model, plotter: plotter)

        // A cycle that finds no switch must not leave the app trusting the position.
        plotter.homingOutcome = .findsNoSwitch
        model.homeXY()
        check(await idle(), "the failed homing never finished")
        check(!model.xyHomedThisSession, "a failed homing cycle left the app showing the plotter as homed")
        check(
            model.lastError?.contains("ALARM:9") == true,
            "the failed homing was not explained: \(model.lastError ?? "nothing shown")"
        )

        model.disconnect()
        return failures
    }

    /// The pen, soft limits and the start of a job, on a stock-build plotter that has
    /// just been set up.
    ///
    /// GRBL's soft limits cover the pen axis, which is never homed. A stock build lets
    /// nothing rise above the height the pen had at power-up, so with soft limits on the
    /// pen cannot be lifted. The app has to find that out without locking the plotter,
    /// say so, and plot once they are off.
    private static func penAndJobChecks(model: AppModel, plotter: SimulatedPlotter) async -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        let client = model.client
        // Check alarms emitted during this test, even if the console drops old lines.
        let alarmsBefore = plotter.alarmCount
        func alarmed() -> Bool { plotter.alarmCount != alarmsBefore }

        // The firmware's own word on its travel is read at every connection.
        check(
            model.firmwareSummary?.contains("Standard build") == true,
            "the firmware's travel rule was not read: \(model.firmwareSummary ?? "nothing shown")"
        )

        // A pen move by hand and a jog straight after it are both jogs, and queue.
        let startX = plotter.machinePosition.x
        model.penDown()
        model.penUp()
        model.jog(dx: 5, dy: 0)
        check(
            await settled { plotter.machinePosition.z == 5 && abs(plotter.machinePosition.x - startX - 5) < 0.001 },
            "a jog straight after a pen lift did not reach the plotter"
        )
        check(!client.consoleLines.contains("error:8"), "a jog straight after a pen lift was refused")
        check(model.lastError == nil, "a jog straight after a pen lift reported: \(model.lastError ?? "")")
        model.penDown()
        // Pen down is the seating height, where a seated pen's tip rests on the paper.
        check(await settled { abs(plotter.machinePosition.z - model.machine.penSeatZ) < 0.001 }, "the pen did not come down")

        // Soft limits switched on behind the app's back, on a profile that does not know
        // yet that they stop the pen. The job is inside the bed, so only the lift is at stake.
        let coordinator = model.coordinator
        let switching = Task.detached { () throws -> [String: Double] in
            try coordinator.writeSettings([(key: "$20", value: 1)])
        }
        let switched = try? await switching.value
        check(switched?["$20"] == 1 && plotter.setting("$20") == 1, "soft limits were not switched on")
        model.machine.softLimitsBlockPenLift = false
        model.refreshControllerSettingsLight()
        check(
            await settled { model.machine.softLimitsEnabled && model.controllerTask == nil },
            "the app does not show soft limits as on"
        )
        model.page.format = .placeCard
        let job = "G0 Z5\nG0 X20 Y20\nG1 Z0 F1500\nG1 X30 Y20\nG0 Z5\n"
        let linesBefore = plotter.lines.count
        _ = await settled(within: 2) { model.status.state == "Idle" && model.status.hasReliableWorkOffset }
        check(model.startStream(gcode: job), "the pen lift check did not begin")
        check(await settled { !model.preparingStream }, "the pen lift check did not finish")
        check(model.machine.softLimitsBlockPenLift, "the refused pen lift was not remembered")
        check(
            model.lastError?.contains("does not let the pen rise") == true,
            "the refused pen lift was not explained: \(model.lastError ?? "nothing shown")"
        )
        check(!alarmed(), "the refused pen lift locked the plotter")
        check(
            !plotter.lines.dropFirst(linesBefore).contains("G0 X20 Y20"),
            "part of the job was sent although its pen lift was refused"
        )
        check(model.coordinator.busyReason == nil, "the refused start left the plotter marked as busy")
        check(abs(plotter.machinePosition.z - model.machine.penSeatZ) < 0.001, "the pen moved although its lift was refused")

        // The same lift by hand is refused the same way.
        model.lastError = nil
        model.penUp()
        check(
            await settled { model.lastError?.contains("does not let the pen rise") == true },
            "a pen lift by hand that the soft limits forbid was not explained"
        )
        check(!alarmed(), "a pen lift by hand locked the plotter")

        // With soft limits on, the app asks for them to be off; once they are, it plots.
        model.lastError = nil
        check(!model.startStream(gcode: job), "a job was started while the soft limits still stop the pen")
        check(model.lastError == JobPreflight.softLimitsBlockPenMessage, "the way forward was not shown: \(model.lastError ?? "nothing shown")")
        model.lastError = nil
        model.turnSoftLimitsOff()
        check(await settled { model.controllerTask == nil }, "switching soft limits off never finished")
        check(plotter.setting("$20") == 0 && !model.machine.softLimitsEnabled, "soft limits were not switched off")
        check(model.machine.softLimitsSetForPlotting, "the app still asks for soft limits it knows stop the pen")

        // An imported job that names neither G90 nor G91, after the console left the
        // plotter in G91: it must run as it was checked, in absolute positions.
        model.sendConsole("G91")
        _ = await settled(within: 2) { model.status.state == "Idle" && model.status.hasReliableWorkOffset }
        check(model.startStream(gcode: job), "the job did not start: \(model.lastError ?? "")")
        check(await settled { model.streamState == .completed }, "the job never finished")
        check(plotter.lines.contains(GRBLClient.jobModalState), "the plotter's modal state was not set before the job")
        let offset = plotter.workOffset
        let end = plotter.machinePosition
        check(
            abs(end.x - offset.x - 30) < 0.001 && abs(end.y - offset.y - 20) < 0.001 && end.z == 5,
            String(format: "the job ended at %.1f, %.1f instead of 30, 20", end.x - offset.x, end.y - offset.y)
        )
        check(!alarmed(), "the job locked the plotter")
        check(model.lastError == nil, "the job reported: \(model.lastError ?? "")")
        // Frame a relative file from (30, 20) on a 100 × 50 mm sheet. The end
        // of the outline is not the start of the file.
        model.page.bedOriginX = 0
        model.page.bedOriginY = 0
        let relative = "G90 G0 Z5\nG91 G0 X30 Y-10\nG90 G1 Z0 F500\nG91 G1 X30 Y10\nG90 G0 Z5"
        check(model.importArtwork(text: relative, name: "Relative.gcode", isSVG: false, url: nil),
              "the relative file did not load")
        model.openCheck()
        let expected = PlotBounds(minX: 60, minY: 10, maxX: 90, maxY: 20)
        check(model.artworkDrawBounds == expected, "the relative preview started at the wrong position")
        model.framePlotArea()
        check(model.preparingStream && model.run == nil, "the frame was marked running before preparation finished")
        check(await settled { model.run?.phase == .completed && model.busyReason == nil },
              "the frame did not complete: \(model.lastError ?? "")")
        check(plotter.machinePosition - offset == SIMD3(30, 20, 5), "the frame changed the relative starting point")
        model.startPlot()
        check(await settled { model.run?.kind == .plot && model.run?.phase == .completed },
              "the relative plot did not finish: \(model.lastError ?? "")")
        check(model.runParse?.plotJob.drawBounds == expected, "the run preview disagreed with the frame")
        check(plotter.machinePosition - offset == SIMD3(90, 20, 5), "the plot left its frame")
        model.lastError = nil

        // A plot stopped on purpose ends with the pen raised.
        failures += await StopRehearsal.run(model: model, plotter: plotter).map { "stop: " + $0 }
        check(
            await settled { model.controllerTask == nil && model.busyReason == nil },
            "the plotter was still busy after the stopped plot"
        )

        // The pen is seated at its drawing height before a plot, and at each pen change.
        failures += await PenSeatRehearsal.run(model: model, plotter: plotter).map { "pen: " + $0 }
        check(
            await settled { model.controllerTask == nil && model.busyReason == nil },
            "the plotter was still busy after the pen was seated"
        )

        // A plot that loses its link goes on from where it stopped.
        failures += await ResumeRehearsal.run(model: model, plotter: plotter).map { "resume: " + $0 }
        check(
            await settled { model.controllerTask == nil && model.busyReason == nil },
            "the plotter was still busy after the resumed plots"
        )
        // The plotter was reached again a moment ago, and says where work zero is only in
        // some of its reports. The jobs below are checked against it.
        check(
            await settled { model.status.state == "Idle" && model.status.hasReliableWorkOffset },
            "the plotter did not report its work offset after it was reached again"
        )

        // A job that stops for a pen says so through the announcer (a notification on
        // iPhone and iPad), and Continue from there carries on.
        let announcer = RecordingAnnouncer()
        model.penChangeAnnouncer = announcer
        check(model.startStream(gcode: job), "the one-pen job did not start: \(model.lastError ?? "")")
        check(await settled { model.streamState == .completed }, "the one-pen job never finished")
        check(announcer.prepared == 0 && announcer.announced.isEmpty, "a job with no pen change asked to notify")
        model.continueAfterPenChange()
        check(model.streamState == .completed, "Continue did something with no job waiting for a pen")

        // A finished job still has the plotter for a moment while it parks the pen.
        func free() async -> Bool { await settled { model.controllerTask == nil && model.busyReason == nil } }
        check(await free(), "the plotter was still busy after the one-pen job")
        let twoPens = job + "; PEN CHANGE: Fineliner 0.3 mm, blue — click Resume\nM0\n"
            + "G0 X20 Y25\nG1 Z0 F1500\nG1 X30 Y25\nG0 Z5\n"
        check(model.startStream(gcode: twoPens), "the two-pen job did not start: \(model.lastError ?? "")")
        check(announcer.prepared == 1, "a job with a pen change did not ask to be allowed to notify")
        check(await settled { model.streamState == .waitingForPenChange && !announcer.announced.isEmpty },
              "the pen change was not announced")
        check(announcer.announced.map(\.body) == ["Load Fineliner 0.3 mm, blue, then tap Continue."],
              "the announcement was \(announcer.announced)")
        check(announcer.withdrawn == 0, "the announcement was taken back while the job still waits")
        let drawnBefore = plotter.lines.filter { $0.contains("Y25") }.count
        check(drawnBefore == 0, "the second pen's lines were sent before Continue")
        model.continueAfterPenChange()
        check(announcer.withdrawn == 1, "Continue left the announcement up")
        check(await settled { model.streamState == .completed }, "the job did not finish after Continue")
        check(plotter.lines.contains { $0.contains("Y25") }, "the second pen's lines were never sent")

        // The same job as a plot. Pulling down Notification Centre, or locking the phone,
        // takes the app off screen: a plot that waits for a pen keeps waiting, its notice
        // stays up, and Continue still carries on once the app is back.
        check(await free(), "the plotter was still busy after the two-pen job")
        check(model.importArtwork(text: twoPens, name: "TwoPens.gcode", isSVG: false, url: nil),
              "the two-pen file did not load")
        model.openCheck()
        model.framePlotArea()
        check(await settled { model.run?.kind == .frame && model.run?.phase == .completed && model.busyReason == nil },
              "the two-pen frame did not complete: \(model.lastError ?? "")")
        model.startPlot()
        check(await settled { model.run?.phase == .waitingForPenChange && announcer.announced.count == 2 },
              "the two-pen plot did not reach its pen change: \(model.lastError ?? "")")
        model.appMovedToBackground()
        check(model.run?.phase == .waitingForPenChange && model.streamState == .waitingForPenChange,
              "leaving the screen ended the wait for a pen")
        check(announcer.withdrawn == 1, "leaving the screen took the announcement back")
        model.appReturnedToForeground()
        model.continueAfterPenChange()
        check(announcer.withdrawn == 2, "Continue after returning left the announcement up")
        check(await settled { model.run?.phase == .completed },
              "the plot did not finish after Continue from off screen: \(model.lastError ?? "")")
        model.motionWarning = nil
        model.lastError = nil

        // Stopping instead of continuing takes the announcement back too.
        check(await free(), "the plotter was still busy after the two-pen plot")
        check(model.startStream(gcode: twoPens), "the last two-pen job did not start: \(model.lastError ?? "")")
        check(await settled { model.streamState == .waitingForPenChange && announcer.announced.count == 3 },
              "the third pen change was not announced")
        model.halt()
        check(await settled { announcer.withdrawn == 3 }, "stopping at a pen change left the announcement up")
        model.lastError = nil
        return failures
    }

    /// Stands in for the notification centre.
    private final class RecordingAnnouncer: PenChangeAnnouncing {
        var prepared = 0
        var announced: [PenChangeAlert] = []
        var withdrawn = 0

        func prepare() { prepared += 1 }
        func announce(_ alert: PenChangeAlert) { announced.append(alert) }
        func withdraw() { withdrawn += 1 }
    }

    private static func settled(
        within seconds: TimeInterval = 15,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }
}
