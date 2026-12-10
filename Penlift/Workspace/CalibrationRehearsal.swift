import CNCCore
import Foundation

/// Runs the calibration commands through the app model against a simulated plotter,
/// and checks what the app shows against what the plotter then holds.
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
    /// - Parameter reversalConfirmed: called with the model as it stands once the
    ///   plotter has confirmed a reversed axis, so a snapshot can draw that moment.
    static func run(reversalConfirmed: ((AppModel) async -> Void)? = nil) async -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        let plotter = SimulatedPlotter()
        plotter.homingSeconds = 0.4
        // Y homes to its low end. X does too once it has been reversed below, which
        // flips its homing bit along with its direction.
        plotter.set("$23", 2)
        let model = AppModel(transport: plotter)
        model.savesMachineProfile = false
        model.machine = .ta4

        let client = model.client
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
        model.confirmMotorsPowered(true)
        // The settings are read once the plotter first reports its status.
        if !(await settled(within: 5) { model.controllerSettingsRead }) {
            model.refreshControllerSettingsLight()
        }
        check(
            await settled { model.controllerSettingsRead && model.controllerTask == nil },
            "the plotter's settings were not read"
        )

        // The reported fault: an axis reversed while the test jog is still moving.
        model.jog(dx: 5, dy: 0)
        model.flipAxisInvert(.x)
        check(model.controllerTask != nil, "reversing X did not show as in progress")
        check(!model.machine.invertX, "X showed as reversed before the plotter confirmed it")
        check(await settled { model.controllerTask == nil }, "reversing X never finished")
        check(plotter.setting("$3") == 1, "the plotter does not hold the reversed X direction")
        check(model.machine.invertX, "the app does not show X as reversed after the plotter confirmed it")
        check(model.lastError == nil, "reversing X reported: \(model.lastError ?? "")")
        check(model.calibrationNote != nil, "reversing X showed no confirmation")
        check(!client.consoleLines.contains("error:8"), "a setting was sent while the head was moving")
        await reversalConfirmed?(model)

        // A reversal the plotter refuses must leave the app showing what the plotter has.
        plotter.refuses = ["$3"]
        model.flipAxisInvert(.y)
        check(await settled { model.controllerTask == nil }, "the refused reversal never finished")
        check(!model.machine.invertY, "Y shows as reversed although the plotter refused it")
        check(plotter.setting("$3") == 1, "a refused reversal changed the plotter")
        check(model.lastError != nil, "a refused reversal was not reported")
        plotter.refuses = []
        model.lastError = nil

        // Safe travel is read back before the app adopts it.
        model.applySafeTravelAndLimits(travelX: 195, travelY: 185, enableSoftLimits: false)
        check(await settled { model.controllerTask == nil }, "saving safe travel never finished")
        check(plotter.setting("$130") == 195 && plotter.setting("$131") == 185, "safe travel did not reach the plotter")
        check(model.machine.travelX == 195 && model.machine.travelY == 185, "the app does not show the saved safe travel")
        check(model.lastError == nil, "saving safe travel reported: \(model.lastError ?? "")")

        // Homing counts as done when the plotter says so, and not before.
        model.jog(dx: 5, dy: 0)
        model.homeXY()
        check(!model.xyHomedThisSession, "the app showed homed before the cycle ended")
        check(await settled { model.controllerTask == nil }, "homing never finished")
        check(model.xyHomedThisSession, "the plotter homed but the app does not show it: \(model.lastError ?? "")")
        check(model.workZeroKnown, "work zero was not set after homing")
        check(plotter.homingCycles == 1, "the plotter ran \(plotter.homingCycles) homing cycles, not one")
        check(!plotter.homingBeganDuringMove, "homing was sent while the head was still moving")

        // A stock GRBL build homes to a negative machine position. The app must still
        // place the head at the homed corner and accept a job drawn forward from it.
        check(plotter.machinePosition.x < -100, "the simulated plotter did not home as a stock GRBL build does")
        check(model.machine.homingForcesOrigin == false, "the app did not learn where this plotter's machine zero is")
        check(await settled { model.liveHeadPosition != nil }, "the head position is not shown after homing")
        if let head = model.liveHeadPosition {
            check(
                abs(head.x) < 0.01 && abs(head.y) < 0.01,
                String(format: "the head is shown at %.1f, %.1f instead of the homed corner", head.x, head.y)
            )
        }
        let travelFindings = model
            .assessJobPreflight(gcode: "G21\nG90\nG0 Z5\nG0 X10 Y10\nG1 Z0 F1500\nG1 X100 Y100\nG0 Z5\n")
            .issues
            .filter { $0.message.contains("machine position") || $0.message.contains("work offset") || $0.message.contains("machine zero") }
        check(
            travelFindings.isEmpty,
            "a job inside the bed was refused: \(travelFindings.map { $0.message }.joined(separator: " "))"
        )

        // The ruler move lifts the pen and then jogs. GRBL refuses a jog sent while the
        // lift is still running, so the jog has to wait for it.
        let beforeMove = plotter.machinePosition.x
        model.runCalibrationMove(axis: .x, distanceMm: 10)
        check(await settled { model.controllerTask == nil }, "the ruler move never finished")
        check(model.lastError == nil, "the ruler move reported: \(model.lastError ?? "")")
        check(abs(plotter.machinePosition.x - beforeMove - 10) < 0.001, "the ruler move did not reach the plotter")
        check(!client.consoleLines.contains("error:8"), "the jog was sent before the pen lift had finished")
        model.lastError = nil

        failures += await penAndJobChecks(model: model, plotter: plotter)

        // A cycle that finds no switch must not leave the app trusting the position.
        plotter.homingOutcome = .findsNoSwitch
        model.homeXY()
        check(await settled { model.controllerTask == nil }, "the failed homing never finished")
        check(!model.xyHomedThisSession, "a failed homing cycle left the app showing the plotter as homed")
        check(
            model.lastError?.contains("ALARM:9") == true,
            "the failed homing was not explained: \(model.lastError ?? "nothing shown")"
        )

        model.disconnect()
        return failures
    }

    /// The pen, soft limits and the start of a job, on a homed stock-build plotter.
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
        func alarmed() -> Bool { client.consoleLines.contains { $0.hasPrefix("ALARM") } }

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
        check(await settled { plotter.machinePosition.z == 0 }, "the pen did not come down")

        // Soft limits on. The job is inside the bed, so only the pen lift is at stake.
        model.applySafeTravelAndLimits(travelX: 195, travelY: 185, enableSoftLimits: true)
        check(await settled { model.controllerTask == nil }, "switching soft limits on never finished")
        check(plotter.setting("$20") == 1 && model.machine.softLimitsEnabled, "soft limits were not switched on")
        model.page.format = .placeCard
        let job = "G0 Z5\nG0 X20 Y20\nG1 Z0 F1500\nG1 X30 Y20\nG0 Z5\n"
        let linesBefore = plotter.lines.count
        _ = await settled(within: 2) { model.status.state == "Idle" && model.status.hasReliableWorkOffset }
        check(!model.startStream(gcode: job), "a job whose pen lift the soft limits forbid was started")
        check(model.machine.softLimitsBlockPenLift, "the refused pen lift was not remembered")
        check(
            model.lastError?.contains("do not let the pen rise") == true,
            "the refused pen lift was not explained: \(model.lastError ?? "nothing shown")"
        )
        check(!alarmed(), "the refused pen lift locked the plotter")
        check(
            !plotter.lines.dropFirst(linesBefore).contains("G0 X20 Y20"),
            "part of the job was sent although its pen lift was refused"
        )
        check(model.coordinator.busyReason == nil, "the refused start left the plotter marked as busy")
        check(plotter.machinePosition.z == 0, "the pen moved although its lift was refused")

        // The same lift by hand is refused the same way.
        model.lastError = nil
        model.penUp()
        check(
            await settled { model.lastError?.contains("do not let the pen rise") == true },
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
        model.lastError = nil
        return failures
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
