import Foundation

/// What a streamed run is for.
public enum RunKind: String, Equatable, Sendable {
    /// Pen-raised pass around the drawing's bounds.
    case frame
    case plot
}

/// Where a run stands, as far as the controller has told us.
public enum RunPhase: Equatable, Sendable {
    case running
    /// Feed hold sent. `confirmed` once the controller reports the hold has settled.
    case holding(confirmed: Bool)
    case waitingForPenChange
    /// Stop sent; the controller has not acknowledged it yet.
    case stopping
    /// Stop sent but never acknowledged. Motion may or may not have ended.
    case stopUnconfirmed
    /// The controller acknowledged the stop. `alarm` when it came back locked.
    case stopped(alarm: Bool)
    case emergencyStopped
    /// The plotter went quiet mid-run. `portOpen` is false once the USB port has closed.
    case connectionLost(portOpen: Bool)
    case faulted(String)
    case completed
}

/// One frame pass or plot, tracked from Start to its end state.
///
/// Progress and elapsed time freeze when the run stops being live, so a lost
/// connection keeps showing the last values the controller reported.
public struct PlotRun: Equatable, Sendable {
    public let kind: RunKind
    /// Only the plot that actually started for a queued record may finish it.
    public let batchPageID: UUID?
    public private(set) var phase: RunPhase
    public private(set) var progress: Double
    public private(set) var elapsed: TimeInterval
    public let estimatedTotal: TimeInterval?
    private var clockStartedAt: TimeInterval?

    public init(kind: RunKind, estimatedTotal: TimeInterval? = nil, now: TimeInterval, batchPageID: UUID? = nil) {
        self.kind = kind
        self.batchPageID = kind == .plot ? batchPageID : nil
        self.phase = .running
        self.progress = 0
        self.elapsed = 0
        self.estimatedTotal = estimatedTotal
        self.clockStartedAt = now
    }

    /// True while the run owns the machine, including an unresolved stop.
    public var isActive: Bool {
        switch phase {
        case .running, .holding, .waitingForPenChange, .stopping, .stopUnconfirmed:
            return true
        case .stopped, .emergencyStopped, .connectionLost, .faulted, .completed:
            return false
        }
    }

    public var canHold: Bool { phase == .running }

    /// Only a held run or a pen-change pause can continue. Nothing else can.
    public var canResume: Bool {
        switch phase {
        case .holding(confirmed: true), .waitingForPenChange: return true
        default: return false
        }
    }

    public var canRequestStop: Bool {
        switch phase {
        case .running, .holding, .waitingForPenChange, .stopUnconfirmed: return true
        default: return false
        }
    }

    /// Estimated time left, while the run is moving.
    public var remaining: TimeInterval? {
        guard phase == .running else { return nil }
        if progress >= 0.05, elapsed >= 10 {
            return elapsed * (1 - progress) / progress
        }
        guard let estimatedTotal else { return nil }
        return max(0, estimatedTotal * (1 - progress))
    }

    public mutating func tick(now: TimeInterval) {
        guard let started = clockStartedAt else { return }
        elapsed += max(0, now - started)
        clockStartedAt = now
    }

    public mutating func streamerReported(_ state: StreamerState, progress newProgress: Double, now: TimeInterval) {
        guard isActive else { return }
        switch state {
        case .idle:
            return
        case .running:
            progress = max(progress, min(newProgress, 1))
            switch phase {
            case .holding, .waitingForPenChange:
                setPhase(.running, now: now)
            default:
                break
            }
        case .paused:
            progress = max(progress, min(newProgress, 1))
            if phase == .running {
                setPhase(.holding(confirmed: false), now: now)
            }
        case .waitingForPenChange:
            progress = max(progress, min(newProgress, 1))
            if phase == .running {
                setPhase(.waitingForPenChange, now: now)
            }
        case .completed:
            guard phase != .stopping, phase != .stopUnconfirmed else { return }
            progress = 1
            setPhase(.completed, now: now)
        case .cancelled:
            // A cancel is the echo of a stop or emergency stop; those set the phase themselves.
            return
        case .fault(let message):
            guard phase != .stopping, phase != .stopUnconfirmed else { return }
            if message.contains("send_failed") {
                setPhase(.connectionLost(portOpen: true), now: now)
            } else {
                setPhase(.faulted(message), now: now)
            }
        }
    }

    /// Feed a controller status report so a hold is only shown as settled once it is.
    public mutating func controllerReported(state: String) {
        if case .holding(confirmed: false) = phase, GRBLStatus.isSettledHold(state) {
            phase = .holding(confirmed: true)
        }
    }

    public mutating func stopRequested(now: TimeInterval) {
        guard canRequestStop else { return }
        setPhase(.stopping, now: now)
    }

    public mutating func stopResolved(_ outcome: StopOutcome, now: TimeInterval) {
        guard phase == .stopping || phase == .stopUnconfirmed else { return }
        switch outcome {
        case .acknowledged(let alarm):
            setPhase(.stopped(alarm: alarm), now: now)
        case .unconfirmed:
            setPhase(.stopUnconfirmed, now: now)
        }
    }

    public mutating func emergencyStopped(now: TimeInterval) {
        guard isActive else { return }
        setPhase(.emergencyStopped, now: now)
    }

    public mutating func linkLost(portOpen: Bool, now: TimeInterval) {
        if case .connectionLost(let wasOpen) = phase {
            if wasOpen && !portOpen { phase = .connectionLost(portOpen: false) }
            return
        }
        guard isActive else { return }
        setPhase(.connectionLost(portOpen: portOpen), now: now)
    }

    /// A plot that lost its link is being sent again from where it stopped. Progress is
    /// kept, and the time spent offline is not counted as plot time.
    public mutating func resumedAfterLinkLoss(now: TimeInterval) {
        guard kind == .plot, case .connectionLost = phase else { return }
        phase = .running
        clockStartedAt = now
    }

    private mutating func setPhase(_ next: RunPhase, now: TimeInterval) {
        tick(now: now)
        phase = next
        clockStartedAt = next == .running ? now : nil
    }
}

/// Start stays locked until a pen-raised frame pass has finished for exactly the job
/// that is about to run. Any change to the job or its placement locks it again.
public struct FrameGate: Equatable, Sendable {
    public private(set) var framedSignature: String?

    public init() {}

    public mutating func framePassCompleted(for signature: String) {
        framedSignature = signature
    }

    public mutating func invalidate() {
        framedSignature = nil
    }

    public func isSatisfied(for signature: String) -> Bool {
        framedSignature != nil && framedSignature == signature
    }
}

/// Decides when a run has gone quiet for too long to trust.
///
/// A pulled USB cable does not always fail a read, so silence is the only reliable sign.
public struct LinkWatchdog: Equatable, Sendable {
    public var timeout: TimeInterval
    private var lastHeardAt: TimeInterval?

    public init(timeout: TimeInterval = 4) {
        self.timeout = timeout
    }

    public mutating func arm(now: TimeInterval) {
        lastHeardAt = now
    }

    public mutating func disarm() {
        lastHeardAt = nil
    }

    public mutating func heardFromController(now: TimeInterval) {
        if lastHeardAt != nil { lastHeardAt = now }
    }

    public func hasExpired(now: TimeInterval) -> Bool {
        guard let lastHeardAt else { return false }
        return now - lastHeardAt > timeout
    }
}
