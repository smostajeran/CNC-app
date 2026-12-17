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
    private var holdConfirmed = false
    private var awaitingResume = false
    private var completionIdleReports = 0
    /// The stop sequence is running because the controller refused a line, not because
    /// the user asked for a stop.
    private var haltingAfterRefusal = false

    /// Reports the result of `stop()`. Delivered on the main queue.
    public var onStopOutcome: ((StopOutcome) -> Void)?

    public var onProgress: ((Double, StreamerState) -> Void)?
    public var onState: ((StreamerState) -> Void)?
    public var onPenChange: (() -> Void)?
    /// The controller restarted during an active job, outside a requested stop.
    public var onUnexpectedRestart: (() -> Void)?

    public init() {}

    public func attach(coordinator: CommandCoordinator, client: GRBLClient) {
        self.coordinator = coordinator
        attach(client: client)
    }

    /// Process reports on the same queue as acknowledgements, in wire order.
    public func attach(client: GRBLClient) {
        self.client = client
        client.onLine = { [weak self] line in
            self?.queue.async { [weak self] in
                self?.handleIncoming(line)
            }
        }
    }

    /// The speed asked of the pen lift that precedes a job. GRBL caps it at the pen
    /// axis's own top rate.
    public var penLiftFeed: Double = 3_000

    private var penHeights: ClosedRange<Double>?
    private var loadError: GRBLClientError?
    private var preparationID: UUID?

    private struct Preparation: Sendable {
        let id = UUID()
        let client: GRBLClient?
        let resetCount: Int?
        let penHeights: ClosedRange<Double>?
        let liftFeed: Double
        /// Set when a plot that lost its link is picked up part-way.
        var resumeLine: Int?
    }

    public func loadGCode(_ text: String) {
        let parse = GCodeParser.parse(text)
        queue.sync {
            // A file watcher must never replace a reserved or running stream.
            guard preparationID == nil, !isStreaming else { return }
            streamer.load(text: text)
            penHeights = parse.commandedPenHeights
            if parse.hasCommandsAfterProgramEnd {
                loadError = .notReady("The file contains commands after M2 or M30. Use one program per file.")
            } else if parse.dependsOnStartZ {
                loadError = .notReady("Set an absolute pen height before moving Z relatively.")
            } else {
                loadError = nil
            }
            emit(force: true)
        }
    }

    private var isStreaming: Bool {
        switch streamer.state {
        case .paused, .waitingForPenChange, .running: return true
        default: return false
        }
    }

    /// Reserve the port before leaving the UI thread. A stop can revoke this particular
    /// start even while the worker is waiting for the pen to finish rising.
    private func reserveStart(from line: Int? = nil) throws -> Preparation {
        try queue.sync {
            guard preparationID == nil, !isStreaming, stopSequence.phase == .idle else {
                throw CommandCoordinatorError.busy(.streaming)
            }
            if let loadError { throw loadError }
            try coordinator?.beginStreaming()
            stopPump()
            let preparation = Preparation(
                client: coordinator == nil ? nil : client, resetCount: client?.currentResetCount,
                penHeights: penHeights, liftFeed: penLiftFeed, resumeLine: line
            )
            preparationID = preparation.id
            return preparation
        }
    }

    private func prepare(_ start: Preparation, expectedStatus: GRBLStatus?) throws {
        guard let client = start.client else { return }
        if start.resumeLine != nil { try client.releaseHold() }
        try client.prepareForJob(
            penHeights: start.penHeights, liftFeed: start.liftFeed, expectedStatus: expectedStatus,
            checkStart: {
                guard self.queue.sync(execute: { self.preparationID == start.id }) else {
                    throw CancellationError()
                }
                guard client.currentResetCount == start.resetCount else {
                    throw GRBLClientError.interrupted("The plotter restarted. Find home and check the job again.")
                }
            }
        )
    }

    private func commitStart(_ start: Preparation) throws {
        try queue.sync {
            guard preparationID == start.id else { throw CancellationError() }
            if let client = start.client {
                guard client.connectionState == .connected, client.currentResetCount == start.resetCount,
                      coordinator?.busyReason == .streaming else {
                    throw GRBLClientError.interrupted("The connection changed. Find home and check the job again.")
                }
            }
            preparationID = nil
            if let line = start.resumeLine {
                streamer.start(from: line)
            } else {
                streamer.start()
            }
            emit(force: true)
            startPump()
            pump()
        }
    }

    private func releaseStart(_ start: Preparation) {
        queue.sync {
            guard preparationID == start.id else { return }
            preparationID = nil
            coordinator?.endStreaming()
        }
    }

    /// Blocking entry point for callers without a UI.
    ///
    /// `line` picks up a plot that lost its link: the lines before it are not sent again.
    public func start(from line: Int? = nil) throws {
        let start = try reserveStart(from: line)
        defer { releaseStart(start) }
        try prepare(start, expectedStatus: nil)
        try commitStart(start)
    }

    /// Prepare off both the main thread and the runner queue. Recheck the UI's
    /// prerequisites on the main actor before committing any drawing commands.
    @MainActor
    public func startInBackground(
        from line: Int? = nil,
        expectedStatus: GRBLStatus?,
        validate: @escaping @MainActor () throws -> Void,
        completion: @escaping @MainActor (Result<Void, Error>) -> Void
    ) throws {
        let start = try reserveStart(from: line)
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try self.prepare(start, expectedStatus: expectedStatus)
                }.value
                try validate()
                try commitStart(start)
                completion(.success(()))
            } catch {
                releaseStart(start)
                completion(.failure(error))
            }
        }
    }

    public func pause() {
        queue.sync {
            guard stopSequence.phase == .idle, streamer.state == .running else { return }
            holdConfirmed = false
            awaitingResume = false
            streamer.pause()
            try? feedHold()
            emit(force: true)
        }
    }

    public func resume() {
        queue.sync {
            // A run that is being stopped, or whose stop went unanswered, must not continue.
            guard stopSequence.phase == .idle else { return }
            guard streamer.state == .waitingForPenChange || (streamer.state == .paused && holdConfirmed) else {
                return
            }
            do {
                if streamer.state == .paused {
                    // Cycle start is a realtime byte with no acknowledgement. Keep
                    // the stream paused until the controller leaves Hold.
                    try cycleStart()
                    awaitingResume = true
                    holdConfirmed = false
                    try? requestStatus()
                    return
                }
                try coordinator?.resumeStreamingAfterPenChange()
                streamer.resume()
                try cycleStart()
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
            preparationID = nil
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
        try? cancelAndHalt()
    }

    /// Invalidate any pending start and send one emergency halt. Keep a failed
    /// write visible to the operator even when the stream itself was cancelled.
    public func cancelAndHalt() throws {
        try queue.sync {
            preparationID = nil
            haltingAfterRefusal = false
            stopSequence.cancel()
            streamer.cancel()
            defer {
                coordinator?.endStreaming()
                stopPump()
                emit(force: true)
            }
            try halt()
        }
    }

    /// Drop job ownership and clear Fault/Cancelled without soft-resetting the controller.
    /// Use before Unlock — `cancel()` calls halt/soft-reset and re-triggers GRBL ALARM:3.
    public func abandonWithoutReset() {
        queue.sync {
            preparationID = nil
            haltingAfterRefusal = false
            stopSequence.cancel()
            streamer.reset()
            coordinator?.endStreaming()
            stopPump()
            emit(force: true)
        }
    }

    /// An external observer may deliver a pre-job Idle after the last acknowledgement.
    /// Ask for a fresh report and let the ordered line stream decide completion.
    public func noteStatus(_ status: GRBLStatus) {
        guard status.activity == .idle else { return }
        queue.async { [weak self] in
            guard let self, self.stopSequence.phase == .idle, self.streamer.awaitingIdleForCompletion else { return }
            try? self.requestStatus()
        }
    }

    private func handleIncoming(_ line: String) {
        // The GRBL conversation owns these replies, including any refusal of the lift.
        guard preparationID == nil else { return }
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
        let jobWasBeingSent = isStreaming
        if jobWasBeingSent, stopSequence.phase == .idle, line.hasPrefix("Grbl ") {
            streamer.controllerRestarted()
            coordinator?.endStreaming()
            stopPump()
            let callback = onUnexpectedRestart
            DispatchQueue.main.async { callback?() }
            emit(force: true)
            return
        }
        streamer.handleResponse(line)
        let status = GRBLStatus.parse(line)
        if let status {
            if previous == .paused {
                holdConfirmed = GRBLStatus.isSettledHold(status.state)
                if awaitingResume, status.state.lowercased() == "run" || status.activity == .idle {
                    awaitingResume = false
                    streamer.resume()
                }
            }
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
        // The first Idle after the last ok may cross a move that is still starting.
        if let status, streamer.awaitingIdleForCompletion {
            completionIdleReports = status.activity == .idle ? completionIdleReports + 1 : 0
            if completionIdleReports >= 2 { streamer.noteMachineIdle() }
        }
        emit(force: true)
        pump()
    }

    private func startPump() {
        stopPump()
        completionIdleReports = 0
        holdReportsDuringPause = 0
        awaitingResume = false
        holdConfirmed = false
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
        // Watch for idle at the end and for a settled hold during manual or program pauses.
        let watching = streamer.awaitingIdleForCompletion
            || (streamer.pauseInFlight && streamer.state == .running)
            || (streamer.state == .paused && (!holdConfirmed || awaitingResume))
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
