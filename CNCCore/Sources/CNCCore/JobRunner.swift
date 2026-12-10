import Foundation

/// How a controlled stop ended.
public enum StopOutcome: Equatable, Sendable {
    /// The controller answered the reset. `alarm` is true when it came back locked.
    case acknowledged(alarm: Bool)
    /// The controller did not answer; whether motion stopped is unknown.
    case unconfirmed
}

/// Drives a `GCodeStreamer` through a `CommandCoordinator` (exclusive serial ownership).
///
/// Streamer mutations and `pump()` always run on `queue` so the main thread (UI /
/// start/pause/cancel) cannot race the timer / serial-response path.
public final class JobRunner: @unchecked Sendable {
    public let streamer = GCodeStreamer()
    private weak var coordinator: CommandCoordinator?
    private weak var client: GRBLClient?
    private var pumpTimer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "cnc.job.runner")
    private var lastProgressEmit = Date.distantPast
    private var statusPollCount = 0
    private var stopSequence = ControlledStop()
    private var stopTickCount = 0
    /// Completed-hold reports in a row while a pause line is in flight.
    private var holdReportsDuringPause = 0
    /// The stop sequence is running because the controller refused a line, not because
    /// the user asked for a stop.
    private var haltingAfterRefusal = false

    /// Reports the result of `stop()`. Delivered on the main queue.
    public var onStopOutcome: ((StopOutcome) -> Void)?

    public var onProgress: ((Double, StreamerState) -> Void)?
    public var onState: ((StreamerState) -> Void)?
    public var onPenChange: (() -> Void)?

    public init() {}

    public func attach(coordinator: CommandCoordinator, client: GRBLClient) {
        self.coordinator = coordinator
        self.client = client
        client.onLine = { [weak self] line in
            self?.queue.async {
                self?.handleIncoming(line)
            }
        }
        // Note: AppModel also observes status; Idle completion is polled via requestStatus.
    }

    /// Test helper without coordinator.
    public func attach(client: GRBLClient) {
        self.client = client
        client.onLine = { [weak self] line in
            self?.queue.async {
                self?.handleIncoming(line)
            }
        }
    }

    /// The speed asked of the pen lift that precedes a job. GRBL caps it at the pen
    /// axis's own top rate.
    public var penLiftFeed: Double = 3_000

    /// The pen heights the loaded job names. `start()` moves the pen to the highest.
    private var penHeights: ClosedRange<Double>?

    public func loadGCode(_ text: String) {
        let heights = GCodeParser.parse(text).commandedPenHeights
        queue.sync {
            streamer.load(text: text)
            penHeights = heights
            emit(force: true)
        }
    }

    /// Starts sending the loaded job.
    ///
    /// The plotter is first made ready (`GRBLClient.prepareForJob`): at rest, in the modal
    /// state the job was checked against, and with the pen raised to the highest point the
    /// job reaches. Throws, with nothing of the job sent, when it cannot be made ready.
    public func start() throws {
        if let coordinator {
            let fresh = queue.sync { () -> Bool in
                switch streamer.state {
                case .paused, .waitingForPenChange, .running: return false
                default: return true
                }
            }
            if fresh {
                let heights = queue.sync { penHeights }
                try coordinator.prepareForJob(penHeights: heights, liftFeed: penLiftFeed)
            }
            try coordinator.beginStreaming()
        }
        queue.sync {
            streamer.start()
            emit(force: true)
            startPump()
            pump()
        }
    }

    public func pause() {
        queue.sync {
            guard stopSequence.phase == .idle else { return }
            streamer.pause()
            try? feedHold()
            emit(force: true)
        }
    }

    public func resume() {
        queue.sync {
            // A run that is being stopped, or whose stop went unanswered, must not continue.
            guard stopSequence.phase == .idle else { return }
            do {
                if streamer.state == .waitingForPenChange, let coordinator {
                    try coordinator.resumeStreamingAfterPenChange()
                }
                streamer.resume()
                if streamer.state != .waitingForPenChange {
                    try cycleStart()
                }
                emit(force: true)
                pump()
            } catch {
                streamer.handleResponse("error:resume_blocked")
                emit(force: true)
            }
        }
    }

    /// Controlled stop: feed hold, wait for motion to end, then reset the controller.
    ///
    /// The streamer only becomes `.cancelled` once the controller answers, and
    /// `onStopOutcome` reports whether it did. Unlike `cancel()`, the position survives.
    public func stop() {
        queue.sync {
            guard !stopSequence.isInProgress else { return }
            switch streamer.state {
            case .running, .paused, .waitingForPenChange:
                break
            default:
                return
            }
            streamer.pause()
            stopTickCount = 0
            perform(stopSequence.begin(now: Self.now()))
            if pumpTimer == nil { startPump() }
            emit(force: true)
        }
    }

    /// How long a stop waits for the hold to settle and for the reset to be answered.
    public func setStopTimeouts(hold: TimeInterval, reset: TimeInterval) {
        queue.sync {
            stopSequence.holdTimeout = hold
            stopSequence.resetTimeout = reset
        }
    }

    public var isStopping: Bool {
        queue.sync { stopSequence.isInProgress }
    }

    /// The link is gone, so nothing can be sent: release the port and keep the last
    /// acknowledged progress for the UI.
    public func abandonKeepingProgress() {
        queue.sync {
            haltingAfterRefusal = false
            stopSequence.cancel()
            streamer.cancel()
            coordinator?.endStreaming()
            stopPump()
            emit(force: true)
        }
    }

    /// Emergency path: feed hold and reset at once, even mid-motion.
    public func cancel() {
        queue.sync {
            haltingAfterRefusal = false
            stopSequence.cancel()
            streamer.cancel()
            try? halt()
            coordinator?.endStreaming()
            stopPump()
            emit(force: true)
        }
    }

    /// Drop job ownership and clear Fault/Cancelled without soft-resetting the controller.
    /// Use before Unlock — `cancel()` calls halt/soft-reset and re-triggers GRBL ALARM:3.
    public func abandonWithoutReset() {
        queue.sync {
            haltingAfterRefusal = false
            stopSequence.cancel()
            streamer.reset()
            coordinator?.endStreaming()
            stopPump()
            emit(force: true)
        }
    }

    /// Call when a status report shows Idle (finalizes ack-complete jobs).
    public func noteStatus(_ status: GRBLStatus) {
        queue.async { [weak self] in
            guard let self, !self.stopSequence.isInProgress else { return }
            if self.streamer.awaitingIdleForCompletion,
               status.state.lowercased().contains("idle") {
                self.streamer.noteMachineIdle()
                if self.streamer.state == .completed {
                    self.coordinator?.endStreaming()
                    self.stopPump()
                }
                self.emit(force: true)
            }
        }
    }

    private func handleIncoming(_ line: String) {
        if stopSequence.isInProgress {
            // Replies now belong to the stop, not the stream: an ALARM or late `ok`
            // must not turn the run into a fault or advance its progress.
            let now = Self.now()
            var commands = stopSequence.handle(line: line, now: now)
            if let status = GRBLStatus.parse(line) {
                commands += stopSequence.handle(status: status, now: now)
            }
            perform(commands)
            resolveStopIfFinished()
            return
        }
        let previous = streamer.state
        streamer.handleResponse(line)
        let status = GRBLStatus.parse(line)
        if let status {
            // GRBL holds for `M0` and answers it only after the resume, so the hold is
            // the sign that the pen change has begun. Two reports in a row: one could be
            // left over from a pause the user has just resumed.
            if streamer.pauseInFlight, status.state.lowercased() == "hold:0" {
                holdReportsDuringPause += 1
                if holdReportsDuringPause >= 2 { streamer.noteControllerHeld() }
            } else {
                holdReportsDuringPause = 0
            }
        }
        // Only a job that was being sent has lines queued in the plotter. A refused manual
        // command reaches this handler too and must not be answered with a hold and reset.
        let jobWasBeingSent = previous == .running || previous == .paused || previous == .waitingForPenChange
        if jobWasBeingSent, case .fault(let reason) = streamer.state, reason.hasPrefix("error:") {
            // GRBL skips the line it refused and carries on with the ones already in its
            // buffer: a lost pen lift would be followed by a move with the pen down. Hold,
            // let the head come to rest, then reset to drop what is still queued.
            haltingAfterRefusal = true
            stopTickCount = 0
            perform(stopSequence.begin(now: Self.now()))
            if pumpTimer == nil { startPump() }
            emit(force: true)
            return
        }
        if streamer.state == .waitingForPenChange, previous != .waitingForPenChange {
            try? coordinator?.enterPenChangeWait()
            // Pen-change UI callback — hop to main so SwiftUI updates are safe.
            let callback = onPenChange
            DispatchQueue.main.async { callback?() }
        }
        // Status reports also arrive on the line stream — finalize Idle-gated completion
        // even when AppModel has not wired `noteStatus`.
        if let status,
           streamer.awaitingIdleForCompletion,
           status.state.lowercased().contains("idle") {
            streamer.noteMachineIdle()
            if streamer.state == .completed {
                coordinator?.endStreaming()
                stopPump()
            }
        }
        emit(force: true)
        pump()
    }

    private func startPump() {
        stopPump()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.02)
        timer.setEventHandler { [weak self] in
            self?.pump()
        }
        timer.resume()
        pumpTimer = timer
    }

    private func stopPump() {
        pumpTimer?.cancel()
        pumpTimer = nil
    }

    private func pump() {
        if stopSequence.isInProgress {
            stopTickCount += 1
            if stopTickCount % 10 == 0 {
                perform(stopSequence.tick(now: Self.now()))
                resolveStopIfFinished()
            }
            return
        }
        statusPollCount += 1
        // Five reports a second while waiting for the plotter to go idle at the end, or
        // to hold at a pause line. Otherwise the app's own, slower polling is enough.
        let watching = streamer.awaitingIdleForCompletion
            || (streamer.pauseInFlight && streamer.state == .running)
        if watching, statusPollCount % 10 == 0 {
            try? requestStatus()
        }

        while let line = streamer.nextLineToSend() {
            do {
                if let coordinator {
                    try coordinator.sendJobLine(line)
                } else if let client {
                    try client.sendLine(line)
                } else {
                    return
                }
            } catch {
                streamer.handleResponse("error:send_failed")
                coordinator?.endStreaming()
                stopPump()
                emit(force: true)
                return
            }
        }

        switch streamer.state {
        case .completed, .cancelled, .fault:
            coordinator?.endStreaming()
            stopPump()
        default:
            break
        }
        emit(force: false)
    }

    private func emit(force: Bool) {
        let now = Date()
        if !force && now.timeIntervalSince(lastProgressEmit) < 0.08 {
            return
        }
        lastProgressEmit = now
        var progress = streamer.progress
        if streamer.awaitingIdleForCompletion {
            progress = min(progress, 0.99)
        }
        let state = streamer.state
        let progressHandler = onProgress
        let stateHandler = onState
        // Always deliver UI callbacks on the main queue.
        DispatchQueue.main.async {
            progressHandler?(progress, state)
            stateHandler?(state)
        }
    }

    private func perform(_ commands: [ControlledStop.Command]) {
        for command in commands {
            switch command {
            case .feedHold: try? feedHold()
            case .softReset: try? softReset()
            case .requestStatus: try? requestStatus()
            }
        }
    }

    private func resolveStopIfFinished() {
        if haltingAfterRefusal {
            switch stopSequence.phase {
            case .acknowledged, .unconfirmed:
                // The run already ended as a fault; nothing more to report.
                haltingAfterRefusal = false
                stopSequence.cancel()
                coordinator?.endStreaming()
                stopPump()
                emit(force: true)
            case .idle, .awaitingHold, .awaitingReset:
                break
            }
            return
        }
        let outcome: StopOutcome
        switch stopSequence.phase {
        case .acknowledged(let alarm):
            stopSequence.cancel()
            streamer.cancel()
            coordinator?.endStreaming()
            outcome = .acknowledged(alarm: alarm)
        case .unconfirmed:
            // Stay paused and keep the port: the user can retry or use Emergency Stop.
            outcome = .unconfirmed
        case .idle, .awaitingHold, .awaitingReset:
            return
        }
        stopPump()
        // Outcome first, so observers never see a cancelled stream that nobody has vouched for.
        let handler = onStopOutcome
        DispatchQueue.main.async { handler?(outcome) }
        emit(force: true)
    }

    private static func now() -> TimeInterval {
        Date().timeIntervalSinceReferenceDate
    }

    private func softReset() throws {
        // Sent through the client, not the coordinator, so the port stays reserved for
        // this run until the controller answers. Jogging stays blocked meanwhile.
        try client?.softReset()
    }

    private func feedHold() throws {
        if let coordinator { try coordinator.feedHold() }
        else if let client { try client.feedHold() }
    }

    private func cycleStart() throws {
        if let coordinator { try coordinator.cycleStart() }
        else if let client { try client.cycleStart() }
    }

    private func halt() throws {
        if let coordinator { try coordinator.halt() }
        else if let client { try client.halt() }
    }

    private func requestStatus() throws {
        if let coordinator { try coordinator.requestStatus() }
        else if let client { try client.requestStatus() }
    }
}
