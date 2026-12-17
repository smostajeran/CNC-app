import CNCCore
import Foundation

/// The pen is seated at its drawing height before a plot, with the app model against the
/// simulated plotter. The plotter is expected homed, powered and ready to plot.
///
/// A plot does not start with an unseated pen; the lift comes down over the corner of the
/// sheet and waits; a faint test mark lowers the drawing height and that height is the
/// one the plot draws at; and a change of pen waits with the lift at the seating height.
@MainActor
enum PenSeatRehearsal {
    private static let drawing = """
    <svg xmlns="http://www.w3.org/2000/svg" width="40mm" height="20mm" viewBox="0 0 40 20">\
    <path d="M0 0 L40 0 L40 20 L0 20 Z" fill="none" stroke="black" stroke-width="0.3"/></svg>
    """

    static func run(model: AppModel, plotter: SimulatedPlotter) async -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        func free() async -> Bool { await settled { model.controllerTask == nil && model.busyReason == nil } }
        func head() -> SIMD3<Double> { plotter.machinePosition - plotter.workOffset }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.01 }
        func screen() -> String { model.workspaceScreen.id }

        let moveSeconds = plotter.moveSeconds
        model.requiresPenSeating = true
        defer {
            plotter.moveSeconds = moveSeconds
            model.requiresPenSeating = false
            model.penSeatingLost()
            if model.machine.penHeightTrimMm != 0 {
                model.machine.penHeightTrimMm = 0
                model.recomposePage()
            }
        }

        model.lastError = nil
        guard await settled({ model.status.state == "Idle" && model.status.hasReliableWorkOffset }) else {
            return ["the plotter did not report its work offset before the pen was seated"]
        }
        guard model.importArtwork(text: drawing, name: "Seat.svg", isSVG: true, url: nil) else {
            return ["Seat.svg did not load"]
        }
        model.centerArtworkOnSheet()
        model.openCheck()
        guard let plan = model.penSeatPlan else { return ["there was no plan for seating the pen"] }
        func lowest(_ gcode: String?) -> Double { GCodeParser.parse(gcode ?? "").lowestCommandedZ ?? .nan }
        let lowestUnseated = lowest(model.plotGCode)
        check(plan.ticks > 0, "the margin had no room for a test mark")

        // 1. Nothing starts with a pen that was not seated, framed or not.
        check(screen() == "check.alignPen", "an unseated pen showed \(screen())")
        model.framePlotArea()
        guard await settled({
            model.workspaceInputs.framed && model.run?.kind == .frame && model.run?.phase == .completed
                && model.busyReason == nil
        }) else {
            return failures + ["the frame pass did not complete: \(model.lastError ?? "")"]
        }
        check(screen() == "check.alignPen", "a framed job with an unseated pen showed \(screen())")
        model.startPlot()
        check(model.run?.kind != .plot, "a plot started with an unseated pen")

        // 2. The lift comes down over the corner of the sheet and waits there.
        plotter.moveSeconds = 0.05
        model.perform(.alignPen)
        check(await settled { model.penSeating.phase == .holding },
              "the lift did not come down for the pen: \(model.penSeating.phase), \(model.lastError ?? "")")
        check(near(head().x, plan.spot.x) && near(head().y, plan.spot.y), "the pen was held at \(head()), not over the margin")
        check(near(head().z, plan.seatZ), "the lift held at Z \(head().z), not the seating height \(plan.seatZ)")
        check(screen() == "check.seatPen", "a held pen showed \(screen())")
        let framesBefore = plotter.lines.count
        model.framePlotArea()
        model.startPlot()
        check(plotter.lines.count == framesBefore && model.run?.isActive != true, "the plotter was moved while it held the pen")

        // 3. A test mark is drawn at the drawing height, and the pen is raised.
        check(await free(), "the plotter was busy after the lift came down")
        model.perform(.penIsSeated)
        check(await settled { model.penSeating.phase == .judging },
              "no test mark was drawn: \(model.penSeating.phase), \(model.lastError ?? "")")
        check(near(head().z, model.machine.penUpZ), "the pen was left at Z \(head().z) after its test mark")
        check(near(head().x, plan.spot.tick(0).to.x), "the test mark ended at \(head())")
        check(plotter.lines.contains { $0.hasPrefix("$J=") && $0.contains(String(format: "Z%.3f F300", plan.drawZ(trim: 0))) },
              "the test mark was not drawn at \(plan.drawZ(trim: 0)) with a slow landing")
        check(screen() == "check.judgeMark", "a drawn test mark showed \(screen())")

        // 4. Too faint: a tenth lower, and another mark beside the first.
        check(await free(), "the plotter was busy after the test mark")
        model.perform(.markTooFaint)
        check(await settled { model.penSeating.phase == .judging && model.penSeating.ticksDrawn == 2 },
              "no second mark after a faint one: \(model.penSeating.phase), \(model.lastError ?? "")")
        check(near(head().y, plan.spot.tick(1).to.y), "the second mark was drawn over the first, at \(head())")
        check(near(model.penSeating.trimMm, -0.1), "a faint mark moved the height by \(model.penSeating.trimMm)")
        check(await free(), "the plotter was busy after the second mark")
        model.perform(.markLooksGood)
        check(model.penSeatPhase == .seated, "a good mark left the pen \(model.penSeatPhase)")
        // A stroke's height follows its pressure, so the whole plot moves down by the tenth.
        check(near(model.machine.penHeightTrimMm, -0.1), "the plot's heights were moved by \(model.machine.penHeightTrimMm)")
        check(abs(lowest(model.plotGCode) - (lowestUnseated - 0.1)) < 0.002,
              "the plot's lowest height went from \(lowestUnseated) to \(lowest(model.plotGCode)) after a faint mark")
        check(abs(lowestUnseated - plan.drawZ(trim: 0)) < 0.001,
              "the test mark was drawn at \(plan.drawZ(trim: 0)), but the plot goes down to \(lowestUnseated)")

        // 5. The height changed the job, so it is framed again; then it plots at that height.
        check(screen() == "check.frameRequired", "a seated pen with a changed job showed \(screen())")
        model.framePlotArea()
        guard await settled({
            model.workspaceInputs.framed && model.run?.kind == .frame && model.run?.phase == .completed
                && model.busyReason == nil
        }) else {
            return failures + ["the frame pass after seating did not complete: \(model.lastError ?? "")"]
        }
        check(screen() == "check.ready", "a seated pen and a framed job showed \(screen())")
        let before = plotter.lines.count
        model.startPlot()
        check(await settled(within: 30) { model.run?.kind == .plot && model.run?.phase == .completed },
              "the plot did not finish: \(String(describing: model.run?.phase)), \(model.lastError ?? "")")
        let sent = plotter.lines.dropFirst(before)
        let landings = sent.filter { $0.hasPrefix("G1 Z") }
        check(!landings.isEmpty, "the plot put the pen down without a landing of its own")
        check(landings.allSatisfy { $0.hasSuffix("F300.000") }, "a pen-down was sent at drawing speed: \(landings.prefix(3))")
        check(abs(lowest(sent.joined(separator: "\n")) - (lowestUnseated - 0.1)) < 0.002,
              "the plotter was sent a lowest height of \(lowest(sent.joined(separator: "\n")))")
        model.motionWarning = nil
        model.lastError = nil

        // 6. The same pen is not asked for again. A second pen is seated at its pen change.
        check(await free(), "the plotter was busy after the plot")
        let detail = model.page.addLayer(named: "Detail", pen: .fineliner)
        model.page.elements.append(
            PageElement(
                name: "B", kind: .text("B", heightMm: 8),
                xMm: model.page.format.widthMm / 4, yMm: model.page.format.heightMm / 4, layerID: detail
            )
        )
        model.recomposePage()
        model.openCheck()
        check(model.penSeatPhase == .seated, "the pen already in the clamp was asked for again: \(model.penSeatPhase)")
        guard let second = model.penSeatPlan else { return failures + ["there was no plan for the two-pen page"] }
        model.framePlotArea()
        guard await settled({
            model.workspaceInputs.framed && model.run?.kind == .frame && model.run?.phase == .completed
                && model.busyReason == nil
        }) else {
            return failures + ["the two-pen frame did not complete: \(screen()), \(model.page.format.name), \(model.lastError ?? "")"]
        }
        model.startPlot()
        check(await settled(within: 30) { model.run?.phase == .waitingForPenChange },
              "the two-pen plot did not reach its pen change: \(String(describing: model.run?.phase)), \(model.lastError ?? "")")
        check(await settled { near(head().z, MachineProfile.maxPressMm + model.machine.penDownZ) },
              "the lift waited for the new pen at Z \(head().z)")
        check(near(head().x, second.spot.x) && near(head().y, second.spot.y), "the new pen was waited for at \(head())")
        check(model.workspaceScreen.callout?.title == "Seat the new pen",
              "the pen change said: \(model.workspaceScreen.callout?.title ?? "nothing")")
        model.continueAfterPenChange()
        check(await settled(within: 30) { model.run?.phase == .completed },
              "the plot did not finish after the pen change: \(model.lastError ?? "")")
        check(near(head().z, model.machine.penUpZ), "the plot ended with the pen at Z \(head().z)")
        check(model.penSeatPhase == .needed, "after a pen change the next job took the pen as seated")
        model.motionWarning = nil
        model.lastError = nil

        // 7. Cancelling raises the pen and leaves it unseated.
        check(await free(), "the plotter was busy after the two-pen plot")
        model.openCheck()
        model.perform(.alignPen)
        check(await settled { model.penSeating.phase == .holding }, "the lift did not come down again: \(model.lastError ?? "")")
        check(await free(), "the plotter was busy while holding the pen")
        model.perform(.cancelPenSeating)
        check(await settled { near(head().z, model.machine.penUpZ) }, "cancelling left the pen at Z \(head().z)")
        check(model.penSeatPhase == .needed, "cancelling left the pen \(model.penSeatPhase)")
        check(await free(), "the plotter was busy after cancelling")

        // 8. A pen seated earlier is taken as it is, without a move.
        let lines = plotter.lines.filter { $0.hasPrefix("$J=") }.count
        model.perform(.penAlreadySeated)
        check(model.penSeatPhase == .seated, "a pen said to be seated was left \(model.penSeatPhase)")
        check(plotter.lines.filter { $0.hasPrefix("$J=") }.count == lines, "taking the pen as seated moved the plotter")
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
