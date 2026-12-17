import CNCCore
import Foundation

/// A plot loses its link part-way and goes on, with the app model against the simulated
/// plotter. The plotter is expected homed, powered and ready to plot when this begins.
///
/// Three cases: the link comes back to a plotter that was left alone; the plotter was
/// switched off meanwhile and has to find home first; and the link dropped while the
/// plotter was waiting for a pen.
@MainActor
enum ResumeRehearsal {
    /// Two strokes, each long enough to be cut off part-way, parked away from zero so
    /// that a restarted plotter's own zero is never mistaken for where the plot stopped.
    private static let job = """
    G0 Z5
    G0 X10 Y10
    G1 Z0 F1500
    G1 X20 Y10 F1500
    G1 X20 Y20 F1500
    G1 X10 Y20 F1500
    G0 Z5
    G0 X40 Y10
    G1 Z0 F1500
    G1 X50 Y10 F1500
    G1 X50 Y20 F1500
    G1 X40 Y20 F1500
    G1 X40 Y12 F1500
    G0 Z5
    G0 X5 Y5

    """

    static func run(model: AppModel, plotter: SimulatedPlotter) async -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        func free() async -> Bool { await settled { model.controllerTask == nil && model.busyReason == nil } }
        func resets() -> Int { plotter.realtimeCommands.filter { $0 == GRBLRealtime.softReset }.count }
        func head() -> SIMD3<Double> { plotter.machinePosition - plotter.workOffset }
        func at(_ x: Double, _ y: Double) -> Bool { abs(head().x - x) < 0.01 && abs(head().y - y) < 0.01 }

        let moveSeconds = plotter.moveSeconds
        // A plotter that plans only two moves ahead answers a short job line by line, so
        // the link can be cut with the job part sent.
        plotter.plannerBlocks = 2
        defer {
            plotter.moveSeconds = moveSeconds
            plotter.plannerBlocks = nil
        }
        // The app reaches the plotter again through its own Connect, over the network.
        let medium = model.linkMedium
        let address = model.bridgeAddress
        model.linkMedium = .network
        model.bridgeAddress = "rehearsal:23"
        defer {
            model.linkMedium = medium
            model.bridgeAddress = address
        }

        /// Frames and starts `text`, then cuts the link once the plot is under way.
        func startAndDrop(_ text: String, name: String, when ready: @MainActor () -> Bool) async -> Bool {
            model.lastError = nil
            // A plotter that was reached again a moment ago says where work zero is only
            // in some of its reports, and a new job is not checked without it.
            guard await settled({ model.status.state == "Idle" && model.status.hasReliableWorkOffset }) else {
                failures.append("the plotter did not report its work offset before \(name)")
                return false
            }
            guard model.importArtwork(text: text, name: name, isSVG: false, url: nil) else {
                failures.append("\(name) did not load")
                return false
            }
            model.openCheck()
            model.framePlotArea()
            guard await settled({
                model.run?.kind == .frame && model.run?.phase == .completed && model.busyReason == nil
            }) else {
                failures.append("the frame pass for \(name) did not complete: \(model.lastError ?? "")")
                return false
            }
            plotter.moveSeconds = 0.25
            model.startPlot()
            guard await settled({ model.run?.kind == .plot && ready() }) else {
                failures.append("the plot of \(name) did not get under way: \(model.lastError ?? "")")
                return false
            }
            plotter.dropLink()
            guard await settled({ if case .connectionLost? = model.run?.phase { return true } else { return false } }) else {
                failures.append("the app did not notice that the link to the plotter dropped")
                return false
            }
            return true
        }

        // 1. The link drops and comes back; the plotter was left alone.
        guard await startAndDrop(job, name: "Resume.gcode", when: { (model.run?.progress ?? 0) >= 0.5 }) else {
            return failures
        }
        let stoppedAt = model.run?.progress ?? 0
        check(model.interruptedPlot != nil, "a plot that lost its link was not kept to go on with")
        check(model.interruptedPlot?.point.lineIndex == 7,
              "the plot would go on from line \(model.interruptedPlot?.point.lineIndex ?? -1), not from the second stroke's travel move")
        check(model.resumeOffer == .reconnecting, "with the link down the offer was \(String(describing: model.resumeOffer))")
        check(model.workspaceScreen.bar.title == "Trying to reconnect",
              "with the link down the Plot screen said: \(model.workspaceScreen.bar.title)")
        check(!model.motorsPowerConfirmed, "motor power was still taken as confirmed after the link dropped")
        let resetsBefore = resets()
        let alarmsBefore = plotter.alarmCount
        let linesBefore = plotter.lines.count

        // Nobody presses Connect: the app reaches the plotter again by itself.
        check(await settled(within: 12) { model.isConnected && model.controllerResponded },
              "the app did not reach the plotter again by itself")
        check(resets() == resetsBefore, "the plotter was reset when it was reached again")
        check(await settled(within: 12) { model.resumeOffer == .ready },
              "the plot was not offered to resume: \(String(describing: model.resumeOffer)), \(model.lastError ?? ""), "
                + "busy with \(model.controllerTask ?? "nothing"), last report \(model.status.raw)")
        check(plotter.alarmCount == alarmsBefore, "reaching the plotter again locked it")
        check(model.workspaceScreen.id == "plot.interrupted", "the Plot screen was \(model.workspaceScreen.id)")
        check(await settled(within: 4) { head().z == 5 }, "the pen was not raised once the plotter answered")
        check(model.interruptedPlot?.point.isStopPosition(x: head().x, y: head().y) == true,
              "the plotter stopped at \(head()), which is not where the plot was taken to have stopped")
        let parts = model.interruptedPreviewParts
        check(parts?.redraw.commands.isEmpty == false, "the preview does not show the stroke that is drawn again")
        check(!plotter.lines.dropFirst(linesBefore).contains { $0.hasPrefix("G") },
              "part of the job was sent before Resume was pressed")

        let beforeResume = plotter.lines.count
        model.perform(.resumeInterruptedPlot)
        check(model.motorsPowerConfirmed, "Resume was not taken as the word that the plotter has power")
        check(await settled(within: 20) { model.run?.phase == .completed },
              "the resumed plot did not finish: \(String(describing: model.run?.phase)), \(model.lastError ?? "")")
        let sent = Array(plotter.lines.dropFirst(beforeResume))
        check(sent.contains("G0 X40 Y10"), "the interrupted stroke was not started again")
        check(!sent.contains("G0 X10 Y10"), "a stroke that was finished was drawn again")
        if let travel = sent.firstIndex(of: "G0 X40 Y10") {
            check(sent[..<travel].contains { $0.hasPrefix("$J=") && $0.contains("Z") } || head().z == 5,
                  "the pen was not up before the head went back to the stroke")
            check(Array(sent[travel...].prefix(8)) == Array(job.split(separator: "\n").map(String.init)[7...]),
                  "the rest of the job was not sent as it stands: \(sent[travel...])")
        }
        check(at(5, 5) && head().z == 5, "the resumed plot ended at \(head())")
        check((model.run?.progress ?? 0) >= stoppedAt, "progress went backwards when the plot went on")
        check(model.interruptedPlot == nil, "the interrupted plot was still kept after it finished")
        check(plotter.alarmCount == alarmsBefore, "resuming locked the plotter")
        check(model.lastError == nil, "the resumed plot reported: \(model.lastError ?? "")")
        check(await free(), "the plotter was still busy after the resumed plot")

        // 2. The plotter was switched off and on while the link was down.
        guard await startAndDrop(job, name: "Resume.gcode", when: { (model.run?.progress ?? 0) >= 0.5 }) else {
            return failures
        }
        _ = await settled(within: 6) { plotter.catchUp(); return plotter.isAtRest }
        plotter.powerCycle()
        let jogsBefore = plotter.lines.filter { $0.hasPrefix("$J=") }.count
        check(await settled(within: 12) { model.resumeOffer == .needsHome },
              "a plotter that restarted was offered: \(String(describing: model.resumeOffer))")
        check(model.workspaceScreen.id == "plot.interrupted.needsHome", "the Plot screen was \(model.workspaceScreen.id)")
        check(plotter.lines.filter { $0.hasPrefix("$J=") }.count == jogsBefore,
              "the pen was moved on a plotter whose position is not known")
        model.perform(.resumeInterruptedPlot)
        check(!model.preparingStream, "Resume started a plot on a plotter that has not found home")
        let homesBefore = plotter.homingCycles
        model.perform(.homeForResume)
        check(await settled(within: 20) { plotter.homingCycles == homesBefore + 1 && model.resumeOffer == .ready },
              "after finding home the offer was \(String(describing: model.resumeOffer)): \(model.lastError ?? "")")
        model.perform(.resumeInterruptedPlot)
        check(await settled(within: 20) { model.run?.phase == .completed },
              "the plot did not finish after finding home: \(String(describing: model.run?.phase)), \(model.lastError ?? "")")
        check(at(5, 5), "the plot resumed after finding home ended at \(head())")
        check(model.lastError == nil, "the plot resumed after finding home reported: \(model.lastError ?? "")")
        check(await free(), "the plotter was still busy after the second resumed plot")

        // 3. The link drops while the plotter waits for a pen.
        let twoPens = """
        G0 Z5
        G0 X10 Y10
        G1 Z0 F1500
        G1 X20 Y10 F1500
        G0 Z5
        ; PEN CHANGE: Fineliner 0.3 mm, blue — click Resume
        M0
        G0 X40 Y10
        G1 Z0 F1500
        G1 X50 Y10 F1500
        G0 Z5
        G0 X5 Y5

        """
        guard await startAndDrop(twoPens, name: "ResumeTwoPens.gcode", when: { model.run?.phase == .waitingForPenChange }) else {
            return failures
        }
        check(model.interruptedPlot?.point.isPause == true, "a plot that stopped at a pen change would not go back to it")
        check(await settled(within: 12) { model.resumeOffer == .ready },
              "a plot that stopped at a pen change was offered: \(String(describing: model.resumeOffer))")
        let beforePens = plotter.lines.count
        model.perform(.resumeInterruptedPlot)
        check(await settled(within: 20) { model.run?.phase == .waitingForPenChange },
              "the pen change was not asked for again: \(String(describing: model.run?.phase)), \(model.lastError ?? "")")
        check(model.pauseLabel?.contains("blue") == true, "the pen to load was shown as: \(model.pauseLabel ?? "nothing")")
        check(!plotter.lines.dropFirst(beforePens).contains("G0 X40 Y10"), "the second pen's stroke was sent before Continue")
        check(!plotter.lines.dropFirst(beforePens).contains("G0 X10 Y10"), "the first pen's stroke was drawn again")
        model.continueAfterPenChange()
        check(await settled(within: 20) { model.run?.phase == .completed },
              "the plot did not finish after the pen change: \(model.lastError ?? "")")
        check(at(5, 5), "the two-pen plot ended at \(head())")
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
