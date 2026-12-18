import CNCCore
import Foundation

/// A plot that lost its link, and what is known about picking it up again.
struct InterruptedPlot: Equatable {
    /// The plotter was reached again but is not where the plot stopped.
    struct Moved: Error {}

    let gcode: String
    let point: PlotResumePoint
    /// The job and sheet the plot was started for. Resume is refused if they changed.
    let signature: String
    /// Share of the drawing done before the stroke that will be drawn again.
    let redrawFrom: Double
    /// The plotter's work offset while the plot ran. Reports that leave the offset out
    /// are read with it.
    let offsetAtStart: SIMD3<Double>?
    /// Status reports in a row that showed the plotter at rest.
    var restReports = 0
    var penRaiseSent = false
    var positionRejected = false
    /// When the plotter last went quiet with the port still open.
    var quietSince: TimeInterval?
}

@MainActor
extension AppModel {
    /// How long a plotter may stay silent on an open port before the port is reopened.
    static let quietBeforeReopening: TimeInterval = 8
    static let reconnectInterval: TimeInterval = 3

    /// Where the running plot could be picked up if its link dropped now. Nil for a job
    /// that cannot be picked up part-way.
    func interruptedPlotNow() -> InterruptedPlot? {
        guard let parse = runParse, let gcode = runGCode else { return nil }
        let confirmed = runner.streamer.ackedCount
        guard let point = PlotResumePoint.find(
            in: parse, confirmedLines: confirmed, sentLines: runner.streamer.index
        ) else { return nil }
        let offset: SIMD3<Double>? = status.sawWCO
            ? status.wco
            : (status.sawMPos && status.sawWPos ? status.mpos - status.wpos : nil)
        return InterruptedPlot(
            gcode: gcode, point: point, signature: plotSignature,
            redrawFrom: parse.plottedFraction(ackedLines: point.lineIndex), offsetAtStart: offset
        )
    }

    var resumeOffer: ResumeOffer? {
        guard let plan = interruptedPlot, let run, run.kind == .plot, case .connectionLost = run.phase else {
            return nil
        }
        guard plan.signature == plotSignature else {
            return .unavailable("The artwork or the sheet changed after the plot stopped. Start a new run from preflight.")
        }
        guard isConnected, controllerResponded, !controllerQuiet else { return .reconnecting }
        if preparingStream || awaitingHomeCompletion || controllerTask != nil { return .settling }
        // Home was found again after the plot stopped: the position is known from there.
        if xyHomedThisSession { return .ready }
        let lost: ResumeOffer = machine.homingEnabled
            ? .needsHome
            : .unavailable("The plotter restarted or was moved, and it has no home switches to find its position again. Start a new run from preflight.")
        if isAlarm || plan.positionRejected { return lost }
        switch status.activity {
        case .held:
            // Paused at a pen change, or by hand, when the link dropped. Resume lets it go.
            return .ready
        case .idle:
            guard plan.restReports >= 2,
                  let there = plan.point.stoodStill(at: status, offsetAtStart: plan.offsetAtStart) else {
                return .settling
            }
            return there ? .ready : lost
        case .moving, .alarm, .other:
            return .settling
        }
    }

    /// The interrupted plot split for the preview: done, the stroke that is drawn again,
    /// and the rest.
    var interruptedPreviewParts: (done: PlotJob, redraw: PlotJob, remaining: PlotJob)? {
        guard let plan = interruptedPlot, let job = runPreviewJob, let parts = runPreviewParts else { return nil }
        let before = job.split(atFraction: plan.redrawFrom).done
        let redrawn = parts.done.commands.count - before.commands.count
        guard redrawn > 0 else { return (parts.done, PlotJob(commands: []), parts.remaining) }
        return (before, PlotJob(commands: Array(parts.done.commands.suffix(redrawn))), parts.remaining)
    }

    /// A status report arrived while a plot is waiting to go on.
    func interruptedPlotHeard(_ status: GRBLStatus) {
        guard var plan = interruptedPlot, isConnected else { return }
        plan.quietSince = nil
        plan.restReports = status.activity == .idle ? min(plan.restReports + 1, 2) : 0
        // Raising the pen is the one move made without being asked, and only for a plotter
        // that is standing where the plot stopped: it ends the blot under a resting pen.
        if plan.restReports >= 2, !plan.penRaiseSent, !plan.positionRejected, !xyHomedThisSession,
           controllerTask == nil, plan.point.stoodStill(at: status, offsetAtStart: plan.offsetAtStart) == true {
            plan.penRaiseSent = true
            try? coordinator.penUp(machine)
        }
        if plan != interruptedPlot { interruptedPlot = plan }
    }

    /// The plot is being sent again.
    func plotResumed() {
        guard var current = run else { return }
        let now = Self.now()
        // Trusted as it was before the link dropped.
        xyHomedThisSession = true
        current.resumedAfterLinkLoss(now: now)
        run = current
        linkWatchdog.arm(now: now)
        showStopConfirmation = false
        deviceTool = nil
        stage = .plot
    }

    /// Find home is the user's word that the plotter has power.
    func homeForResume() {
        guard interruptedPlot != nil, resumeOffer == .needsHome else { return }
        motorsPowerConfirmed = true
        homeXY()
    }

    // MARK: - Reaching the plotter again

    func updateReconnectTimer() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        guard interruptedPlot != nil, reachesPlotterAgainByItself else { return }
        reconnectTimer = Timer.scheduledTimer(withTimeInterval: Self.reconnectInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reachPlotterAgain() }
        }
    }

    /// Runs every few seconds while a plot is waiting to go on.
    func reachPlotterAgain() {
        guard var plan = interruptedPlot, !linkWatchPaused else { return }
        if isConnected {
            // The port is open but the plotter says nothing: after a while, open it afresh.
            guard controllerQuiet else { return }
            let now = Self.now()
            guard let since = plan.quietSince else {
                plan.quietSince = now
                interruptedPlot = plan
                return
            }
            if now - since >= Self.quietBeforeReopening { disconnect() }
            return
        }
        if case .connecting = connectionState { return }
        switch linkMedium {
        case .network:
            guard bridgeEndpoint != nil else { return }
        case .usb:
            refreshPorts()
            guard let selectedPort, ports.contains(where: { $0.path == selectedPort }) else { return }
        case .simulated:
            break
        }
        connect()
        // Trying again is not something the user asked for; a failed try is not an error.
        lastError = nil
    }
}
