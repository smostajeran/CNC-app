import CNCCore
import Foundation

/// Seating the pen at its drawing height before a plot.
///
/// The lift lowers a pen by a fixed distance, so a pen fitted while the lift is raised is
/// driven into the paper by that distance. Before a plot starts, the lift is lowered over
/// the corner of the sheet and held there; the pen is fitted with its tip resting on the
/// paper; and a short test mark shows whether it draws.
extension AppModel {
    /// What identifies the pen that must be in the clamp when the job starts, and the
    /// height it is seated at. A seating belongs to one of these.
    var penSeatKey: String? {
        if let file = fileArtwork, !pageHasVisiblePlotContent { return "file:\(file.name)" }
        guard pageHasVisiblePlotContent, let pen = plotLayers.first?.pen else { return nil }
        let down = pen.penDownZ ?? machine.penDownZ
        return "\(pen.tool == .knife ? "knife" : "pen"):\(pen.id.uuidString):\(String(format: "%.2f", down))"
    }

    /// Where seating stands for the job as it is now.
    var penSeatPhase: PenSeating.Phase {
        guard requiresPenSeating else { return .seated }
        if penSeating.isActive { return penSeating.phase }
        return penSeating.phase == .seated && penSeatedKey != nil && penSeatedKey == penSeatKey ? .seated : .needed
    }

    var seatingKnife: Bool {
        pageHasVisiblePlotContent && plotLayers.first?.pen.tool == .knife
    }

    /// The place and the heights for seating the first pen of the job.
    var penSeatPlan: PenSeatPlan? {
        let paper = page.pageBoundsOnBed
        if let file = fileArtwork, !pageHasVisiblePlotContent {
            return PenSeatPlan.forFile(
                lowestZ: GCodeParser.parse(file.gcode).lowestCommandedZ,
                profile: machine, paper: paper, artwork: artworkDrawBounds
            )
        }
        guard pageHasVisiblePlotContent, let pen = plotLayers.first?.pen else { return nil }
        return PenSeatPlan.forPen(
            pen, profile: machine, paper: paper, artwork: artworkDrawBounds, jobLowestZ: firstPenLowestZ
        )
    }

    /// The lowest height the first pen's strokes go to in the composed job, without the
    /// trim a test mark may have added. Nil once a trim is in the job.
    private var firstPenLowestZ: Double? {
        guard machine.penHeightTrimMm == 0, let gcode = plotGCode else { return nil }
        // The first pen's part ends at the first pen change.
        let first = gcode.components(separatedBy: "\nM0").first ?? gcode
        return GCodeParser.parse(first).lowestCommandedZ
    }

    // MARK: - Steps

    /// Takes the head to the corner of the sheet and lowers the lift to the seating height.
    func alignPen() {
        guard Workspace.canAlignPen(workspaceInputs), let plan = penSeatPlan else { return }
        setPenHeightTrim(0)
        penSeating.begin()
        penSeatedKey = penSeatKey
        lowerForSeating(plan)
    }

    /// The pen was seated earlier at the lowered height and has not been touched since.
    func penAlreadySeated() {
        guard Workspace.canAlignPen(workspaceInputs), penSeatPhase == .needed else { return }
        setPenHeightTrim(0)
        penSeating.skip()
        penSeatedKey = penSeatKey
        console.append("--- Pen taken as already seated ---")
    }

    /// The pen rests on the paper and the clamp is tight.
    func penIsSeated() {
        guard penSeating.phase == .holding, let plan = penSeatPlan else { return }
        seatSimulatedPen()
        if penSeating.confirmSeated(ticksAvailable: plan.ticks) {
            drawSeatMark(plan)
        } else {
            raisePenAfterSeating()
        }
    }

    /// Gives up the seating: the lift is raised and the pen counts as not seated.
    func cancelPenSeating() {
        guard penSeating.phase == .holding else { return }
        penSeating.reset()
        penSeatedKey = nil
        raisePenAfterSeating()
    }

    func judgeSeatMark(_ verdict: PenSeating.Verdict) {
        guard penSeating.phase == .judging, let plan = penSeatPlan else { return }
        penSeating.judge(
            verdict,
            canLower: plan.canLower(trim: penSeating.trimMm),
            canRaise: plan.canRaise(trim: penSeating.trimMm),
            ticksAvailable: plan.ticks
        )
        switch penSeating.phase {
        case .seated:
            setPenHeightTrim(penSeating.trimMm)
            console.append(String(format: "--- Pen seated: drawing height %.3f mm ---", plan.drawZ(trim: penSeating.trimMm)))
        case .marking:
            drawSeatMark(plan)
        case .lowering:
            setPenHeightTrim(0)
            lowerForSeating(plan)
        case .needed, .holding, .judging:
            break
        }
    }

    /// The plotter's position or link was lost: a lift that was holding a pen may have
    /// moved, and a pen that was seated may have been taken out.
    func penSeatingLost() {
        guard penSeating.phase != .needed || penSeatedKey != nil else { return }
        penSeating.reset()
        penSeatedKey = nil
    }

    /// A pen was loaded at a pen change. It was seated where the lift waited, but it is
    /// not the pen the next job starts with.
    func penChangedDuringPlot() {
        penSeating.reset()
        penSeatedKey = nil
    }

    // MARK: - Moves

    private func lowerForSeating(_ plan: PenSeatPlan) {
        let coordinator = self.coordinator
        let machine = self.machine
        runOnController("Lowering the pen lift") { () throws -> Bool in
            try coordinator.holdPenForSeating(machine: machine, x: plan.spot.x, y: plan.spot.y, z: plan.seatZ)
            return true
        } done: { (_: Bool) in
            self.penSeating.lowered()
            self.requestStatus()
        } failed: { failure in
            self.penSeatingFailed(failure)
        }
    }

    private func drawSeatMark(_ plan: PenSeatPlan) {
        let coordinator = self.coordinator
        let machine = self.machine
        let tick = plan.spot.tick(penSeating.ticksDrawn)
        let z = plan.drawZ(trim: penSeating.trimMm)
        runOnController("Drawing a test mark") { () throws -> Bool in
            try coordinator.drawSeatMark(machine: machine, from: tick.from, to: tick.to, z: z)
            return true
        } done: { (_: Bool) in
            self.penSeating.marked()
            self.requestStatus()
        } failed: { failure in
            self.penSeatingFailed(failure)
        }
    }

    private func raisePenAfterSeating() {
        let coordinator = self.coordinator
        let machine = self.machine
        runOnController("Raising the pen") { () throws -> Bool in
            try coordinator.liftPen(machine)
            return true
        } done: { (_: Bool) in
            self.requestStatus()
        } failed: { failure in
            self.penSeatingFailed(failure)
        }
    }

    private func penSeatingFailed(_ failure: ControllerFailure) {
        penSeating.reset()
        penSeatedKey = nil
        lastError = "The pen was not seated: \(failure.message)"
    }

    /// The nudge found with the test mark goes into the job's drawing heights.
    private func setPenHeightTrim(_ trim: Double) {
        guard machine.penHeightTrimMm != trim else { return }
        machine.penHeightTrimMm = trim
        recomposePage()
    }
}
