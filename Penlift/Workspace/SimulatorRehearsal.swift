import CNCCore
import Foundation

/// Penlift used with no plotter: the app model against its own simulated plotter, as a
/// person reaches it from the Connect screen.
///
/// The real plotter's setup is put aside and comes back untouched; the simulated plotter
/// is connected, homed, a pen is seated and a drawing plotted; and the sheet shows the ink
/// the simulated pen laid, where the drawing was placed.
@MainActor
enum SimulatorRehearsal {
    /// Twelve squares in a 4 × 3 grid, 80 × 58 mm over all: enough pen lifts and travel
    /// for the time it takes to mean something.
    private static let drawing: String = {
        var paths = ""
        for row in 0..<3 {
            for column in 0..<4 {
                let x = column * 20
                let y = row * 20
                paths += "<path d=\"M\(x) \(y) h18 v18 h-18 Z\" fill=\"none\" stroke=\"black\" stroke-width=\"0.3\"/>"
            }
        }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"78mm\" height=\"58mm\" viewBox=\"0 0 78 58\">\(paths)</svg>"
    }()

    static func run() async -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        let model = AppModel(workStore: nil)
        model.savesMachineProfile = false
        let plotter = model.simulator
        func screen() -> String { model.workspaceScreen.id }
        func free() async -> Bool { await settled { model.controllerTask == nil && model.busyReason == nil } }
        defer { model.disconnect() }

        let saved = MachineProfile.loadFromDefaults()
        let real = model.machine
        let realMedium = model.linkMedium

        // 1. The simulated plotter takes the real one's place, and its setup with it.
        model.perform(.useSimulatedPlotter)
        check(model.isSimulated, "the simulated plotter was not chosen")
        check(model.machine == .simulatedBachin3CTA4, "the simulated plotter's setup was not loaded")
        check(screen() == "connect.simulated", "the simulated plotter showed \(screen()) before connecting")
        check(model.workspaceScreen.bar.button(.connect)?.enabled == true, "the simulated plotter could not be connected")
        // Sixteen times real time, unless a slower run is asked for to time the plot closely.
        let speed = ProcessInfo.processInfo.environment["PENLIFT_SIMULATOR_SPEED"].flatMap(Double.init) ?? 16
        model.setSimulationSpeed(speed)
        // The clamp is empty until a pen is seated in it.
        plotter.removePen()

        // 2. It connects with no cable, no address and no motor power to confirm.
        model.perform(.connect)
        guard await settled({ model.isConnected }) else {
            return failures + ["the simulated plotter did not connect: \(model.lastError ?? "")"]
        }
        check(model.motorsPowerConfirmed, "the simulated plotter asked for motor power")
        let chip = Workspace.chrome(model.workspaceInputs, selected: .connect).connection.text
        check(chip == "Simulated", "the top bar said \(chip)")
        if !(await settled(within: 5) { model.controllerSettingsRead }) { model.refreshControllerSettingsLight() }
        check(await settled { model.controllerSettingsRead && model.controllerTask == nil }, "its settings were not read")
        if screen() == "connect.awaitingController" { model.perform(.checkMachine) }
        check(await settled { screen() == "connect.ready" }, "a connected simulated plotter showed \(screen()): \(model.lastError ?? "")")
        check(model.machine.travelX == 298 && model.machine.travelY == 199, "its bed became \(model.machine.travelX) × \(model.machine.travelY)")
        check(model.machine.axesSwapped, "reading its settings turned its rails round")

        // 3. It is homed as a real one is.
        check(await free(), "the simulated plotter was busy after connecting")
        model.homeXY()
        guard await settled(within: 20, { model.xyHomedThisSession && model.controllerTask == nil && model.busyReason == nil }) else {
            return failures + ["the simulated plotter did not find home: \(model.lastError ?? ""), \(model.motionWarning ?? "")"]
        }
        check(plotter.homingCycles == 1, "home was sought \(plotter.homingCycles) times")
        guard await settled({ model.status.state == "Idle" && model.status.hasReliableWorkOffset }) else {
            return failures + ["the simulated plotter did not report where it is after homing"]
        }

        // 4. A drawing, and the pen seated for it: the test mark is ink on the sheet.
        guard model.importArtwork(text: drawing, name: "Box.svg", isSVG: true, url: nil) else {
            return failures + ["Box.svg did not load"]
        }
        model.centerArtworkOnSheet()
        model.openCheck()
        guard let bounds = model.artworkDrawBounds, let plan = model.penSeatPlan else {
            return failures + ["the drawing was not ready to plot: \(screen()), \(model.jobIssues)"]
        }
        check(screen() == "check.alignPen", "a drawing with an unseated pen showed \(screen()): \(model.jobIssues)")
        model.perform(.alignPen)
        guard await settled(within: 20, { model.penSeating.phase == .holding }) else {
            return failures + ["the lift did not come down: \(model.penSeating.phase), \(model.lastError ?? "")"]
        }
        check(plotter.ink.isEmpty, "the pen drew on its way to being seated: \(plotter.ink)")
        check(await free(), "the plotter was busy with the lift down")
        model.perform(.penIsSeated)
        guard await settled(within: 20, { model.penSeating.phase == .judging }) else {
            return failures + ["no test mark was drawn: \(model.penSeating.phase), \(model.lastError ?? "")"]
        }
        model.refreshSimulatedInk()
        check(model.simulatedInk.count == 1, "the test mark left \(model.simulatedInk.count) strokes")
        if let mark = model.simulatedInk.first, let from = mark.first, let to = mark.last {
            let tick = plan.spot.tick(0)
            check(
                abs(from.x - tick.from.x) < 0.01 && abs(from.y - tick.from.y) < 0.01
                    && abs(to.x - tick.to.x) < 0.01 && abs(to.y - tick.to.y) < 0.01,
                "the test mark was inked from \(from) to \(to), not \(tick.from) to \(tick.to)"
            )
        }
        check(await free(), "the plotter was busy after the test mark")
        model.perform(.markLooksGood)
        check(model.penSeatPhase == .seated, "a good mark left the pen \(model.penSeatPhase)")

        // 5. The frame pass leaves no ink. The plot leaves the drawing, where it was placed.
        model.framePlotArea()
        guard await settled(within: 30, {
            model.workspaceInputs.framed && model.run?.kind == .frame && model.run?.phase == .completed
                && model.busyReason == nil
        }) else {
            return failures + ["the frame pass did not complete: \(screen()), \(model.lastError ?? "")"]
        }
        check(plotter.ink.count == 1, "the frame pass, pen raised, left ink: \(plotter.ink.count) strokes")
        check(screen() == "check.ready", "a seated pen and a framed job showed \(screen())")
        let began = Date()
        model.startPlot()
        // Part-way through, the sheet has some of the drawing and not all of it.
        check(await settled(within: 30) { model.run?.kind == .plot && plotter.ink.count > 1 }, "no ink appeared while it plotted")
        guard await settled(within: 240, { model.run?.kind == .plot && model.run?.phase == .completed }) else {
            return failures + ["the plot did not finish: \(String(describing: model.run?.phase)), \(model.lastError ?? "")"]
        }
        let took = Date().timeIntervalSince(began) * model.simulationSpeed
        let estimated = model.run?.estimatedTotal ?? 0
        print(String(format: "simulator: the plot was estimated at %.0f s and took %.0f s of the plotter's time", estimated, took))
        model.refreshSimulatedInk()
        let drawn = model.simulatedInk.dropFirst().flatMap { $0 }
        if let minX = drawn.map(\.x).min(), let maxX = drawn.map(\.x).max(),
           let minY = drawn.map(\.y).min(), let maxY = drawn.map(\.y).max() {
            check(
                abs(minX - bounds.minX) < 0.05 && abs(maxX - bounds.maxX) < 0.05
                    && abs(minY - bounds.minY) < 0.05 && abs(maxY - bounds.maxY) < 0.05,
                "the ink covers \(minX)…\(maxX) × \(minY)…\(maxY), but the drawing was placed at \(bounds)"
            )
        } else {
            check(false, "the plot left no ink")
        }
        // The preview shows the ink, not the plan's own idea of what is drawn.
        let preview = model.previewContent(for: model.workspaceScreen)
        check(preview.ink == model.simulatedInk && preview.done == nil, "the plot preview did not show the simulated ink")
        model.motionWarning = nil
        model.lastError = nil

        // 6. A fresh sheet is blank.
        check(await free(), "the plotter was busy after the plot")
        model.loadFreshSimulatedSheet()
        check(model.simulatedInk.isEmpty && plotter.ink.isEmpty, "a fresh sheet still had ink")

        // 7. A practised fault locks it, as a real alarm does.
        model.simulate(.alarm)
        check(await settled { model.isAlarm }, "a practised alarm did not lock the plotter")

        // 8. Back to the real plotter: its setup is as it was, in the app and where it is saved.
        model.perform(.useRealPlotter)
        check(!model.isSimulated && model.linkMedium == realMedium, "the real plotter did not come back")
        check(!model.isConnected, "the simulated plotter stayed connected")
        check(model.machine == real, "the real plotter's setup came back changed")
        check(MachineProfile.loadFromDefaults() == saved, "using the simulated plotter changed the saved setup")
        check(model.simulatedInk.isEmpty, "the simulated sheet stayed on the real plotter's preview")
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
