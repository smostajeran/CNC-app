import Foundation

/// Ends a streamed run without losing position.
///
/// GRBL only flushes its planner and serial buffer on a soft reset, and a reset while
/// the steppers are moving raises ALARM:3 and discards the position. So a stop is a
/// feed hold, a wait for the hold to settle, then the reset. The run counts as stopped
/// only once the controller answers that reset — never on the host's say-so.
public struct ControlledStop: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        /// `!` sent; waiting for motion to end.
        case awaitingHold
        /// Ctrl-X sent; waiting for the controller to answer.
        case awaitingReset
        case acknowledged(alarm: Bool)
        /// The controller did not answer in time. Its state is unknown.
        case unconfirmed
    }

    public enum Command: Equatable, Sendable {
        case feedHold
        case softReset
        case requestStatus
    }

    public private(set) var phase: Phase = .idle
    public var holdTimeout: TimeInterval
    public var resetTimeout: TimeInterval

    private var phaseStartedAt: TimeInterval = 0
    private var lastHoldPosition: SIMD3<Double>?
    private var idleReports = 0
    private var sawBanner = false
    private var sawAlarm = false

    public init(holdTimeout: TimeInterval = 6, resetTimeout: TimeInterval = 3) {
        self.holdTimeout = holdTimeout
        self.resetTimeout = resetTimeout
    }

    public var isInProgress: Bool {
        phase == .awaitingHold || phase == .awaitingReset
    }

    /// Starts (or retries) the sequence.
    public mutating func begin(now: TimeInterval) -> [Command] {
        phase = .awaitingHold
        phaseStartedAt = now
        lastHoldPosition = nil
        idleReports = 0
        sawBanner = false
        sawAlarm = false
        return [.feedHold, .requestStatus]
    }

    public mutating func cancel() {
        phase = .idle
    }

    public mutating func handle(status: GRBLStatus, now: TimeInterval) -> [Command] {
        let state = status.state.lowercased()
        switch phase {
        case .awaitingHold:
            guard motionHasEnded(state: state, position: status.mpos) else { return [] }
            phase = .awaitingReset
            phaseStartedAt = now
            return [.softReset]
        case .awaitingReset:
            let alarm = state.hasPrefix("alarm")
            // Reports already in flight when the reset went out prove nothing. Only a
            // report that follows the controller's startup banner counts as its answer.
            guard sawBanner, !state.hasPrefix("hold") else { return [] }
            phase = .acknowledged(alarm: alarm || sawAlarm)
            return []
        case .idle, .acknowledged, .unconfirmed:
            return []
        }
    }

    public mutating func handle(line: String, now: TimeInterval) -> [Command] {
        guard phase == .awaitingReset else { return [] }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("ALARM") {
            sawAlarm = true
            return []
        }
        if trimmed.hasPrefix("Grbl ") {
            sawBanner = true
            return [.requestStatus]
        }
        return []
    }

    /// Call a few times a second: keeps status flowing and gives up when the controller is silent.
    public mutating func tick(now: TimeInterval) -> [Command] {
        switch phase {
        case .awaitingHold:
            if now - phaseStartedAt > holdTimeout {
                phase = .unconfirmed
                return []
            }
            return [.requestStatus]
        case .awaitingReset:
            if now - phaseStartedAt > resetTimeout {
                phase = .unconfirmed
                return []
            }
            return [.requestStatus]
        case .idle, .acknowledged, .unconfirmed:
            return []
        }
    }

    private mutating func motionHasEnded(state: String, position: SIMD3<Double>) -> Bool {
        if state.hasPrefix("hold:0") || state.hasPrefix("alarm") {
            return true
        }
        if state.hasPrefix("idle") {
            // GRBL answers `?` before it acts on a `!` sent just ahead of it, so one Idle
            // report can predate the hold. A second one cannot.
            idleReports += 1
            return idleReports >= 2
        }
        idleReports = 0
        if state == "hold" {
            // Firmware older than 1.1 reports no sub-state: settled once two
            // consecutive reports agree on the position.
            if let last = lastHoldPosition, last == position { return true }
            lastHoldPosition = position
            return false
        }
        if state.hasPrefix("hold") {
            // `Hold:1` — still decelerating; a reset now would raise ALARM:3.
            return false
        }
        lastHoldPosition = nil
        return false
    }
}
