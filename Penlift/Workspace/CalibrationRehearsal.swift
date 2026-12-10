import CNCCore
import Foundation

/// Runs the calibration commands through the app model against a simulated plotter,
/// and checks what the app shows against what the plotter then holds.
///
/// The simulated plotter keeps a real controller's rules: it refuses settings while it
/// moves, answers homing only when the cycle ends, and can refuse or fail on request.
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
