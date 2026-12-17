import CNCCore
import Foundation

/// A plot is stopped on purpose while the pen is on the paper, with the app model against
/// the simulated plotter. The plotter is expected homed, powered and ready to plot.
///
/// A stop holds the plotter where it is and resets it, which leaves the pen where it was:
/// down, resting on the sheet. The app raises it once the plotter has acknowledged.
@MainActor
enum StopRehearsal {
    /// One long stroke, so the stop always lands with the pen down.
    private static let job = """
    G0 Z5
    G0 X10 Y10
    G1 Z0 F1500
    G1 X60 Y10 F1500
    G1 X60 Y40 F1500
    G1 X10 Y40 F1500
    G1 X10 Y12 F1500
    G1 X58 Y12 F1500
    G1 X58 Y38 F1500
    G0 Z5
    G0 X5 Y5

    """

    static func run(model: AppModel, plotter: SimulatedPlotter) async -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        func head() -> SIMD3<Double> { plotter.machinePosition - plotter.workOffset }

        let moveSeconds = plotter.moveSeconds
        plotter.plannerBlocks = 2
        defer {
            plotter.moveSeconds = moveSeconds
            plotter.plannerBlocks = nil
        }

        model.lastError = nil
        guard await settled({ model.status.state == "Idle" && model.status.hasReliableWorkOffset }) else {
            return ["the plotter did not report its work offset before the stop job"]
        }
        guard model.importArtwork(text: job, name: "Stop.gcode", isSVG: false, url: nil) else {
            return ["Stop.gcode did not load"]
        }
        model.openCheck()
        model.framePlotArea()
        guard await settled({
            model.run?.kind == .frame && model.run?.phase == .completed && model.busyReason == nil
        }) else {
            return ["the frame pass for Stop.gcode did not complete: \(model.lastError ?? "")"]
        }
        plotter.moveSeconds = 0.25
        model.startPlot()
        guard await settled({ model.run?.kind == .plot && abs(head().z - model.machine.penDownZ) < 0.01 && head().x > 20 }) else {
            return ["the plot of Stop.gcode did not put the pen down: \(model.lastError ?? ""), head \(head())"]
        }

        model.requestStop()
        check(model.showStopConfirmation, "Stop did not ask first")
        model.stopRun()
        guard await settled({ if case .stopped? = model.run?.phase { return true } else { return false } }) else {
            return failures + ["the stop was not acknowledged: \(String(describing: model.run?.phase)), \(model.lastError ?? "")"]
        }
        check(model.run?.phase == .stopped(alarm: false), "the stop left the plotter locked: \(String(describing: model.run?.phase))")
        check(await settled(within: 6) { abs(head().z - model.machine.penUpZ) < 0.01 },
              "a stopped plot left the pen at Z \(head().z), not raised to \(model.machine.penUpZ)")
        check(model.lastError == nil, "raising the pen after a stop reported: \(model.lastError ?? "")")
        check(await settled { model.controllerTask == nil && model.busyReason == nil },
              "the plotter was still busy after the stop")
        model.motionWarning = nil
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
