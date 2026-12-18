import Foundation

public enum GRBLClientError: Error, LocalizedError, Equatable {
    case unlockFailed(String)
    case commandTimeout(String)
    /// Another exchange with the plotter is still running, so nothing was sent.
    case busy(String)
    /// The plotter is moving, paused or in a state that refuses the command, so nothing was sent.
    case notReady(String)
    /// The plotter answered `error:N`.
    case rejected(command: String, reply: String)
    /// The plotter raised `ALARM:N` while the command was running.
    case alarm(command: String, reply: String)
    /// The plotter restarted before it answered.
    case interrupted(String)
    /// The plotter accepted a setting but reads back a different value.
    case notApplied(String)
    /// The plotter's soft limits do not allow the pen to rise to this work height. It
    /// answered the lift with `error:15`: nothing moved and it is not locked.
    case penLiftRefused(height: Double)

    public var errorDescription: String? {
        switch self {
        case .penLiftRefused(let height):
            return String(
                format: "The plotter's soft limits do not let the pen rise to Z %.1f mm, so it was not lifted and nothing else was sent. The plotter is not locked.",
                height
            )
        case .unlockFailed(let detail): return detail
        case .commandTimeout(let detail): return detail
        case .busy(let detail): return detail
        case .notReady(let detail): return detail
        case .rejected(let command, let reply):
            return "The plotter refused “\(command)”. \(GRBLCodes.describe(reply))"
        case .alarm(let command, let reply):
            return "\(GRBLCodes.describe(reply)) It happened during “\(command)”."
        case .interrupted(let detail): return detail
        case .notApplied(let detail): return detail
        }
    }

    /// The number of the `error:N` or `ALARM:N` reply behind this error.
    public var code: Int? {
        switch self {
        case .rejected(_, let reply), .alarm(_, let reply): return GRBLCodes.number(in: reply)
        case .penLiftRefused: return 15
        default: return nil
        }
    }
}

public protocol GRBLTransport: AnyObject {
    var isOpen: Bool { get }
    func open(path: String, baudRate: Int) throws
    func close()
    func write(_ data: Data) throws
    func read(maxLength: Int, timeout: TimeInterval) throws -> Data
}

extension SerialPort: GRBLTransport {}

/// The outcome of `setDirectionInverted`: the plotter's settings as read back afterwards.
public struct GRBLDirectionChange: Equatable, Sendable {
    public var settings: [String: Double]
    /// False when the plotter already had the wanted direction and nothing was written.
    public var changed: Bool
    /// The homing direction bit was flipped with it, so Home seeks the same end as before.
    public var homingDirectionFollowed: Bool
}

/// High-level GRBL session over a serial transport.
///
/// Two kinds of traffic share the link:
///
/// - Lines sent with `sendLine` (a job's G-code) and `sendManualLine` (jog, pen moves,
///   the console). They return at once and their replies arrive later, on the poll timer.
///   A manual line the plotter would refuse because of the move it is making is held
///   back until that move has ended, so manual moves run in the order they were asked for.
/// - Conversations: a command whose reply decides what happens next (a setting, `$$`,
///   homing, unlock). A conversation owns the incoming data from start to finish, first
///   waits for the replies still owed to earlier lines, and where the plotter would
///   refuse the command while moving, waits for it to stand still.
///
/// Only one conversation runs at a time, and `sendLine` is refused while one is running,
/// so a reply is never credited to the wrong command. Realtime bytes (status request,
/// feed hold, reset) always pass.
public final class GRBLClient: @unchecked Sendable {
    private let transport: GRBLTransport
    private let queue = DispatchQueue(label: "cnc.grbl.client")
    private var pollTimer: DispatchSourceTimer?

    /// Held by whoever reads the transport: the poll timer for one read, a conversation
    /// for its whole length. `readBuffer` is only touched with it held.
    private let readLock = NSLock()
    private var readBuffer = Data()

    /// Makes "is a conversation running?" and writing a line a single step.
    private let writeLock = NSLock()
    private var conversationLabel: String?

    private let stateLock = NSLock()
    private var _connectionState: GRBLConnectionState = .disconnected
    private var _lastStatus = GRBLStatus()
    /// The work offset from the last report that carried one. GRBL leaves it out of most.
    private var lastWorkOffset: SIMD3<Double>?
    private var _consoleLines: [String] = []
    /// Lines sent with `sendLine` whose `ok` or `error:N` has not arrived yet, oldest first.
    private var awaitingReply: [String] = []
    private var closing = false
    /// Counts resets: the ones sent from here and the plotter's own restarts.
    private var resetCount = 0
    /// `resetCount` when the running conversation began. Only its holder touches it.
    private var conversationResetCount = 0

    /// The two kinds of motion GRBL will not mix: it refuses a jog while a G-code move
    /// runs (`error:8`) and G-code while a jog runs (`error:9`).
    enum MotionKind: Equatable { case jog, program }

    private struct WaitingLine {
        var line: String
        var kind: MotionKind
        var expires: Date
    }

    /// Manual lines held back until the plotter can take them, oldest first.
    private var waitingLines: [WaitingLine] = []
    /// The kind of the last motion line sent, until the plotter has been seen at rest
    /// after it.
    private var motionInFlight: MotionKind?
    private var lastMotionSentAt = Date.distantPast
    private var restReportsSinceMotion = 0
    private var lastWaitingStatusRequest = Date.distantPast
    private var unansweredWaitingRequests = 0
    private static let maxWaitingLines = 64

    public var connectionState: GRBLConnectionState {
        stateLock.lock(); defer { stateLock.unlock() }
        return _connectionState
    }

    public var lastStatus: GRBLStatus {
        stateLock.lock(); defer { stateLock.unlock() }
        return _lastStatus
    }

    public var consoleLines: [String] {
        stateLock.lock(); defer { stateLock.unlock() }
        return _consoleLines
    }

    public var onConsole: ((String) -> Void)?
    public var onStatus: ((GRBLStatus) -> Void)?
    public var onConnectionChange: ((GRBLConnectionState) -> Void)?
    public var onLine: ((String) -> Void)?
    /// The plotter answered `error:N` to a line sent with `sendLine`. The first argument
    /// is the line it refused, when that is known.
    public var onCommandRejected: ((String?, String) -> Void)?
    /// A manual line was held back for a move to end and then given up on. The arguments
    /// are the line and the reason.
    public var onManualLineDropped: ((String, String) -> Void)?

    /// How long a command that needs the plotter at rest waits for it to stop moving.
    public var standstillTimeout: TimeInterval = 15

    private let swapLock = NSLock()
    private var _axisSwap = false
    private var _penWorkOffsetZ: Double?
    private var penOffsetConfirmed = false

    /// The plotter's work offset for Z (G54) that Penlift's pen heights are counted
    /// from, or nil to leave it as it is (`MachineProfile.penWorkOffsetZ`). Before the
    /// first pen move of a connection the plotter's own value is read (`$#`), and set
    /// (`G10 L2 P1 Z…`) only when it differs.
    public var penWorkOffsetZ: Double? {
        get {
            swapLock.lock(); defer { swapLock.unlock() }
            return _penWorkOffsetZ
        }
        set {
            swapLock.lock(); defer { swapLock.unlock() }
            if _penWorkOffsetZ != newValue { penOffsetConfirmed = false }
            _penWorkOffsetZ = newValue
        }
    }

    /// The plotter's X and Y motors are the other way round from Penlift's bed axes, as on
    /// the Bachin 3C TA4. Every line to and from the plotter then has its X and Y exchanged
    /// (`AxisSwap`), so everything above this client, the console included, works in bed
    /// axes. Turning it on or off converts the last report to the new axes.
    public var axisSwap: Bool {
        get {
            swapLock.lock(); defer { swapLock.unlock() }
            return _axisSwap
        }
        set {
            swapLock.lock()
            let changed = _axisSwap != newValue
            _axisSwap = newValue
            swapLock.unlock()
            guard changed else { return }
            stateLock.lock()
            _lastStatus = Self.exchangingAxes(of: _lastStatus)
            if let offset = lastWorkOffset { lastWorkOffset = SIMD3(offset.y, offset.x, offset.z) }
            stateLock.unlock()
            appendConsole(newValue
                ? "--- X and Y are exchanged between Penlift and the plotter ---"
                : "--- X and Y are no longer exchanged ---")
        }
    }

    private static func exchangingAxes(of status: GRBLStatus) -> GRBLStatus {
        var status = status
        status.mpos = SIMD3(status.mpos.y, status.mpos.x, status.mpos.z)
        status.wpos = SIMD3(status.wpos.y, status.wpos.x, status.wpos.z)
        status.wco = SIMD3(status.wco.y, status.wco.x, status.wco.z)
        swap(&status.pins.x, &status.pins.y)
        return status
    }

    public init(transport: GRBLTransport = SerialPort()) {
        self.transport = transport
    }

    public func connect(path: String, baudRate: Int = 115_200, reset: Bool = true) throws {
        setConnection(.connecting)
        stateLock.lock()
        closing = false
        awaitingReply.removeAll()
        forgetMotionUnlocked()
        lastWorkOffset = nil
        _lastStatus = GRBLStatus()
        stateLock.unlock()
        swapLock.lock()
        penOffsetConfirmed = false
        swapLock.unlock()
        do {
            try transport.open(path: path, baudRate: baudRate)
        } catch {
            setConnection(.fault(error.localizedDescription))
            throw error
        }

        // Opening a USB serial port resets the Nano; wait out its bootloader. A network
        // bridge keeps its own serial port open, so nothing resets, and a simulated
        // plotter has no bootloader.
        let noBootloader = PlotterEndpoint.isEndpoint(path) || SimulatedLink.isSimulated(path)
        Thread.sleep(forTimeInterval: noBootloader ? 0.3 : 2.0)
        readLock.lock()
        defer { readLock.unlock() }
        readBuffer.removeAll()
        do {
            // A plot that lost its link is reached again without a reset: the plotter
            // may still be running the moves it was sent, and a reset during a move ends
            // in ALARM:3 with the position gone.
            if reset {
                try softReset()
                Thread.sleep(forTimeInterval: 0.4)
            }
            _ = try drain(timeout: 0.5)
        } catch {
            transport.close()
            setConnection(.fault(error.localizedDescription))
            throw error
        }
        setConnection(.connected)
        startPolling()
    }

    public func disconnect() {
        stopPolling()
        stateLock.lock()
        closing = true
        awaitingReply.removeAll()
        forgetMotionUnlocked()
        stateLock.unlock()
        transport.close()
        setConnection(.disconnected)
    }

    /// Sends a line without waiting for its reply.
    ///
    /// Refused while a conversation is running: the reply could not be told apart from
    /// the conversation's own.
    public func sendLine(_ line: String) throws {
        guard transport.isOpen else { throw SerialPortError.notOpen }
        writeLock.lock()
        defer { writeLock.unlock() }
        if let label = conversationLabel {
            throw GRBLClientError.busy(Self.busyMessage(label))
        }
        try writeLine(line, awaitReply: true)
    }

    /// Sends a manual line (a jog, a pen move, a console line) without waiting for its
    /// reply, in an order GRBL accepts.
    ///
    /// GRBL takes a jog only while idle or jogging, and G-code only while not jogging. A
    /// line of one kind sent while a move of the other kind is still running is held back
    /// and sent once the plotter reports that it has come to rest. Lines behind it wait
    /// their turn. A reset, a feed hold, an alarm or a closed link drops what is waiting.
    public func sendManualLine(_ line: String) throws {
        guard transport.isOpen else { throw SerialPortError.notOpen }
        writeLock.lock()
        defer { writeLock.unlock() }
        if let label = conversationLabel {
            throw GRBLClientError.busy(Self.busyMessage(label))
        }
        guard let kind = Self.motionKind(of: line) else {
            try writeLine(line, awaitReply: true)
            return
        }
        stateLock.lock()
        if !waitingLines.isEmpty || mustWaitUnlocked(kind) {
            guard waitingLines.count < Self.maxWaitingLines else {
                stateLock.unlock()
                throw GRBLClientError.busy(
                    "The plotter is still finishing earlier moves. Try again when it has stopped."
                )
            }
            waitingLines.append(WaitingLine(
                line: line,
                kind: kind,
                expires: Date().addingTimeInterval(standstillTimeout)
            ))
            stateLock.unlock()
            return
        }
        stateLock.unlock()
        try writeLine(line, awaitReply: true)
    }

    /// Whether a line is a jog, G-code, or neither (a `$` command, which moves nothing).
    static func motionKind(of line: String) -> MotionKind? {
        let trimmed = line.trimmingCharacters(in: .whitespaces).uppercased()
        if trimmed.hasPrefix("$J=") { return .jog }
        if trimmed.isEmpty || trimmed.hasPrefix("$") { return nil }
        return .program
    }

    /// True when the plotter would refuse a line of this kind because of the move it is
    /// making, or may still be making. Call with `stateLock` held.
    private func mustWaitUnlocked(_ kind: MotionKind) -> Bool {
        let state = _lastStatus.state.lowercased()
        switch kind {
        case .jog: return motionInFlight == .program || state.hasPrefix("run")
        case .program: return motionInFlight == .jog || state.hasPrefix("jog")
        }
    }

    /// Call with `stateLock` held.
    private func forgetMotionUnlocked() {
        waitingLines.removeAll()
        motionInFlight = nil
        restReportsSinceMotion = 0
        unansweredWaitingRequests = 0
    }

    public func sendRealtime(_ byte: UInt8) throws {
        guard transport.isOpen else { throw SerialPortError.notOpen }
        try transport.write(Data([byte]))
    }

    public func softReset() throws {
        try sendRealtime(GRBLRealtime.softReset)
        // A reset empties the plotter's buffers: nothing sent before it will be answered.
        stateLock.lock()
        awaitingReply.removeAll()
        forgetMotionUnlocked()
        resetCount += 1
        stateLock.unlock()
        appendConsole("> <soft-reset>")
    }

    public func feedHold() throws {
        try sendRealtime(GRBLRealtime.feedHold)
        // A hold is a request to stop: a move that was waiting its turn must not follow it.
        stateLock.lock()
        waitingLines.removeAll()
        stateLock.unlock()
        appendConsole("> !")
    }

    public func cycleStart() throws {
        try sendRealtime(GRBLRealtime.cycleStart)
        appendConsole("> ~")
    }

    public func requestStatus() throws {
        try sendRealtime(GRBLRealtime.status)
    }

    /// Reads the switch inputs from a new report without issuing a motion command.
    public func readSwitchStatus() throws -> GRBLStatus {
        guard readLock.lock(before: Date().addingTimeInterval(1)) else {
            throw GRBLClientError.busy("The plotter is answering another command. Check the switches when it finishes.")
        }
        defer { readLock.unlock() }
        try absorbArrivedLines()
        try requestStatus()
        guard try nextStatus(within: 1) != nil else {
            throw GRBLClientError.commandTimeout("The plotter did not report its switch inputs. Check the connection. If it stopped in a limit alarm, use Soft Reset in Advanced once it is stationary, then check the switches again.")
        }
        return lastStatus
    }

    /// Clear Alarm (`$X`).
    ///
    /// If the controller is already in Alarm (typical after E-Stop → ALARM:3), send `$X`
    /// first — another soft-reset only re-locks the machine. Soft-reset then `$X` is used
    /// when the buffer may be stuck and Alarm is not already reported, and when `$X` gets
    /// no answer: after a hard or soft limit alarm GRBL reads nothing until it is reset.
    public func unlock() throws {
        try conversation("unlocking", wait: 4.0, sendingWaitingLines: false) {
            if lastStatus.activity == .alarm {
                do {
                    if try sendUnlockAndConfirm() { return }
                } catch GRBLClientError.commandTimeout {
                    appendConsole("--- No answer to $X: resetting the plotter, then unlocking ---")
                } catch GRBLClientError.alarm {
                    appendConsole("--- The plotter raised an alarm: resetting it, then unlocking ---")
                }
            }

            try softReset()
            Thread.sleep(forTimeInterval: 0.4)
            _ = try drain(timeout: 0.35)
            continueAfterOwnReset()
            guard try sendUnlockAndConfirm() else {
                throw GRBLClientError.unlockFailed(
                    "Controller did not leave Alarm after $X. Check the connection and power, then try Unlock again."
                )
            }
        }
    }

    /// Returns true when `$X` is accepted and a fresh status (if any) is not Alarm.
    private func sendUnlockAndConfirm() throws -> Bool {
        do {
            try ask("$X", timeout: 2.5)
        } catch GRBLClientError.rejected(_, let reply) {
            throw GRBLClientError.unlockFailed("Unlock rejected: \(GRBLCodes.describe(reply))")
        }
        try requestStatus()
        if let status = try nextStatus(within: 0.35) {
            return status.activity != .alarm
        }
        // `$X` ok with no status report yet — treat as unlocked (E-Stop ALARM:3 case).
        stateLock.lock()
        let stale = _lastStatus
        var patched: GRBLStatus?
        if stale.activity == .alarm {
            let idle = GRBLStatus(
                state: "Idle",
                mpos: stale.mpos,
                wpos: stale.wpos,
                wco: stale.wco,
                sawMPos: stale.sawMPos,
                sawWPos: stale.sawWPos,
                sawWCO: stale.sawWCO,
                pins: stale.pins,
                raw: stale.raw
            )
            _lastStatus = idle
            patched = idle
        }
        stateLock.unlock()
        if let patched { onStatus?(patched) }
        return true
    }

    /// Home X and Y against the machine end switches (GRBL `$H`), and wait for the result.
    ///
    /// Waits for the plotter to stand still, lifts the pen and waits for that move to end
    /// (homing clears the plotter's queue, so a lift still queued would be lost), then
    /// sends `$H`. Returns once the plotter reports the cycle complete. Throws when the
    /// plotter refuses, raises an alarm, restarts, or does not finish within `timeout`.
    ///
    /// In Alarm the pen is not lifted: a locked plotter refuses every move but homing.
    /// Check the switches before lifting, then again immediately before homing.
    public func homeXY(machine: MachineProfile, timeout: TimeInterval = 240, requireClearSwitches: Bool = true) throws {
        try conversation("homing") {
            let activity = try requireClearSwitches
                ? waitForClearSwitches().activity
                : waitUntilStill(timeout: max(standstillTimeout, 20))
            if activity != .alarm, try !raisePen(to: machine.penUpZ, feed: machine.penLiftFeed) {
                appendConsole(String(
                    format: "--- The plotter's soft limits do not let the pen rise to Z %.1f mm: homing without lifting it ---",
                    machine.penUpZ
                ))
            }
            if requireClearSwitches { _ = try waitForClearSwitches() }
            appendConsole("--- Homing X/Y ($H) — seeking end switches ---")
            do {
                try ask("$H", timeout: timeout)
            } catch GRBLClientError.commandTimeout {
                throw GRBLClientError.commandTimeout(
                    "Homing did not finish within \(Int(timeout)) seconds. If the head is still moving, press Emergency Stop."
                )
            }
        }
    }

    /// Called inside a conversation, so the status belongs to this check.
    private func waitForClearSwitches() throws -> GRBLStatus {
        guard try waitUntilStill(timeout: max(standstillTimeout, 20)) != nil else {
            throw GRBLClientError.commandTimeout("The plotter did not report its switch inputs. Check the switches before finding home.")
        }
        let status = lastStatus
        guard !status.pins.anyXYLimit else {
            throw GRBLClientError.notReady("An X or Y switch is active. Check the switch inputs before finding home.")
        }
        return status
    }

    public func halt() throws {
        try feedHold()
        Thread.sleep(forTimeInterval: 0.05)
        try softReset()
    }

    /// Jog in the UI sense (+X = right, +Y = up on the bed preview).
    /// Direction invert is applied only by GRBL `$3` — never also in software.
    /// (Host-side negation while `$3` is set made jog look correct but sent Start jobs the opposite way.)
    public func jog(dx: Double, dy: Double, dz: Double = 0, feed: Double, machine: MachineProfile) throws {
        // `machine` kept for API stability; jog feed is passed explicitly by callers.
        try sendManualLine(relativeJog(dx: dx, dy: dy, dz: dz, feed: feed))
    }

    private func relativeJog(dx: Double, dy: Double, dz: Double = 0, feed: Double) -> String {
        var parts = ["$J=G91 G21"]
        if dx != 0 { parts.append("X\(fmt(dx))") }
        if dy != 0 { parts.append("Y\(fmt(dy))") }
        if dz != 0 { parts.append("Z\(fmt(dz))") }
        parts.append("F\(fmt(feed))")
        return parts.joined(separator: " ")
    }

    /// Lifts the pen, waits for the lift to finish, then jogs.
    ///
    /// GRBL accepts a jog only while it is idle or already jogging (`error:8` otherwise),
    /// so a jog sent straight after the lift is refused whenever the lift is still running.
    public func liftPenThenJog(dx: Double, dy: Double, feed: Double, machine: MachineProfile) throws {
        try conversation("moving") {
            if try waitUntilStill(timeout: standstillTimeout) == .alarm {
                throw GRBLClientError.notReady(
                    "The plotter is locked (Alarm). Home X/Y or unlock it, then try again."
                )
            }
            guard try raisePen(to: machine.penUpZ, feed: machine.penLiftFeed) else {
                throw GRBLClientError.penLiftRefused(height: machine.penUpZ)
            }
            try ask(relativeJog(dx: dx, dy: dy, feed: feed), timeout: 5)
        }
    }

    /// Pen moves made by hand are jogs. A height beyond the plotter's soft limits is then
    /// answered with `error:15` and nothing else happens; as G-code the same move raises
    /// `ALARM:2` and locks the plotter. Jogs also queue behind one another, so a jog sent
    /// straight after a pen lift is not refused.
    public func penUp(_ machine: MachineProfile) throws {
        try settlePenOffsetBeforeManualMove()
        try sendManualLine(Self.penJog(to: machine.penUpZ, feed: machine.penLiftFeed))
    }

    /// Lowers the pen to the seating height, where a seated pen's tip rests on the paper,
    /// slowly over the last millimetre.
    public func penDown(_ machine: MachineProfile) throws {
        try settlePenOffsetBeforeManualMove()
        for jog in Self.penLandingJogs(to: machine.penSeatZ, machine: machine) {
            try sendManualLine(jog)
        }
    }

    private func settlePenOffsetBeforeManualMove() throws {
        swapLock.lock()
        let pending = _penWorkOffsetZ != nil && !penOffsetConfirmed
        swapLock.unlock()
        guard pending else { return }
        try conversation("setting the pen heights") {
            if try waitUntilStill(timeout: standstillTimeout) == .alarm {
                throw GRBLClientError.notReady(
                    "The plotter is locked (Alarm). Home X/Y or unlock it, then try again."
                )
            }
            try settlePenOffset()
        }
    }

    /// Makes the plotter's G54 Z offset the one pen heights are counted from, when
    /// Penlift manages it. Reads it once per connection and writes it only when it
    /// differs, then reads it back. Needs the plotter at rest (`$#` and `G10` wait).
    private func settlePenOffset() throws {
        swapLock.lock()
        let target = _penWorkOffsetZ
        let confirmed = penOffsetConfirmed
        swapLock.unlock()
        guard let target, !confirmed else { return }
        var current = try askWorkOffsetZ()
        if current.map({ abs($0 - target) > 0.0005 }) ?? true {
            appendConsole(String(
                format: "--- Pen heights count from the switch-on height: the plotter's Z work offset goes from %@ to %.3f ---",
                current.map { String(format: "%.3f", $0) } ?? "unknown", target
            ))
            try ask(String(format: "G10 L2 P1 Z%.3f", target), timeout: 3.0)
            current = try askWorkOffsetZ()
            guard let confirmedValue = current, abs(confirmedValue - target) <= 0.0005 else {
                throw GRBLClientError.notReady(
                    "The plotter did not keep the pen's work offset. Nothing else was moved."
                )
            }
        }
        swapLock.lock()
        if _penWorkOffsetZ == target { penOffsetConfirmed = true }
        swapLock.unlock()
    }

    /// The G54 Z offset from the plotter's `$#` answer.
    private func askWorkOffsetZ() throws -> Double? {
        for line in try ask("$#", timeout: 3.0) where line.hasPrefix("[G54:") {
            let values = line.dropFirst(5).prefix { $0 != "]" }.split(separator: ",")
            if values.count >= 3, let z = Double(values[2]) { return z }
        }
        return nil
    }

    /// Raises the pen and returns once it is up.
    ///
    /// Waits first, for up to `wait` seconds, for whatever the plotter is doing to end,
    /// so it can follow a sequence of moves. Throws `penLiftRefused`, with the plotter
    /// still unlocked, when its soft limits do not allow the height.
    public func liftPen(_ machine: MachineProfile, wait: TimeInterval = 60) throws {
        try conversation("lifting the pen") {
            if try waitUntilStill(timeout: max(wait, standstillTimeout)) == .alarm {
                throw GRBLClientError.notReady(
                    "The plotter is locked (Alarm). Home X/Y or unlock it, then try again."
                )
            }
            guard try raisePen(to: machine.penUpZ, feed: machine.penLiftFeed) else {
                throw GRBLClientError.penLiftRefused(height: machine.penUpZ)
            }
        }
    }

    /// Gets the plotter ready to find home, changing only what is not already so.
    ///
    /// Homing is switched on (`$22=1`) and both axes are set to seek their low end
    /// (`$23` bits 0 and 1). Bed positions count up from the home corner, so once an axis
    /// moves away from its switch on a positive move, the switch is at its low end.
    /// Returns the settings as the plotter reports them afterwards.
    public func prepareHoming() throws -> [String: Double] {
        try conversation("getting ready to find home") { () throws -> [String: Double] in
            _ = try waitForClearSwitches()
            let before = try askSettings()
            guard let oldHoming = before["$23"].map({ Int($0) }) else {
                throw GRBLClientError.notApplied(
                    "The plotter did not report its homing settings, so nothing was changed."
                )
            }
            let wantedHoming = oldHoming | 0b11
            return try applySetupSettings([("$22", 1), ("$23", Double(wantedHoming))], from: before)
        }
    }

    /// Keep the guard change and lift together. A failed lift must undo the change
    /// before the app returns to the bed-size step.
    public func beginBedMeasurement(machine: MachineProfile) throws -> (settings: [String: Double], guardWasOn: Bool) {
        try conversation("getting ready to measure") {
            guard try waitForClearSwitches().activity == .idle else {
                throw GRBLClientError.notReady("Find home again before measuring the bed.")
            }
            let before = try askSettings()
            let settings = try applySetupSettings([("$20", 0)], from: before) {
                guard try raisePen(to: machine.penUpZ, feed: machine.penLiftFeed) else {
                    throw GRBLClientError.penLiftRefused(height: machine.penUpZ)
                }
            }
            return (settings, before["$20"] == 1)
        }
    }

    /// Measurement runs without soft limits. Each step must start from the settled
    /// position of the last one, even when two taps arrive between status polls.
    public func jogWhileMeasuring(dx: Double, dy: Double, feed: Double) throws -> GRBLStatus {
        try conversation("measuring the bed") {
            let start = try measurementPosition()
            var facts = SetupFacts()
            facts.headX = start.wpos.x
            facts.headY = start.wpos.y
            let move = PlotterSetup.measuringMove(dx: dx, dy: dy, facts: facts)
            guard move.dx != 0 || move.dy != 0 else { return start }
            try ask(relativeJog(dx: move.dx, dy: move.dy, feed: feed), timeout: 5)
            return try measurementPosition()
        }
    }

    private func measurementPosition() throws -> GRBLStatus {
        let status = try waitForClearSwitches()
        guard status.activity == .idle, status.hasReliableWorkOffset,
              status.wpos.x.isFinite, status.wpos.y.isFinite else {
            throw GRBLClientError.notReady("The pen position could not be confirmed. Find home again before measuring the bed.")
        }
        return status
    }

    /// GRBL persists each write individually. Restore changes in reverse order so
    /// the old travel and scale are back in place before restoring the edge guard.
    private func applySetupSettings(
        _ changes: [(key: String, value: Double)],
        from before: [String: Double],
        prepare: () throws -> Void = {}
    ) throws -> [String: Double] {
        guard changes.allSatisfy({ before[$0.key] != nil }) else {
            throw GRBLClientError.notApplied("The plotter did not report all the settings needed for this change.")
        }
        let writes = changes.filter { before[$0.key] != $0.value }
        do {
            for (key, value) in writes { try write(setting: key, value: value) }
            let after = writes.isEmpty ? before : try askSettings()
            for (key, value) in changes { try verify(after, key, equals: value) }
            try prepare()
            return after
        } catch {
            guard !writes.isEmpty else { throw error }
            try ensureNotReset()
            do {
                let current = try askSettings()
                for (key, _) in writes.reversed() {
                    if let previous = before[key], current[key] != previous {
                        try write(setting: key, value: previous)
                    }
                }
                let restored = try askSettings()
                for (key, _) in writes {
                    if let previous = before[key] { try verify(restored, key, equals: previous) }
                }
            } catch let recovery {
                throw GRBLClientError.notApplied(
                    "\(error.localizedDescription) Restoring the previous settings could not be confirmed. \(recovery.localizedDescription) Check the bed size and edge guard before moving."
                )
            }
            throw error
        }
    }

    /// Saves the size of the bed on the plotter, finds home again and settles the
    /// plotter's own travel guard.
    ///
    /// GRBL's soft limits (`$20`) stop a move beyond the saved travel, but they cover the
    /// pen axis too, which is never homed. Whether a plotter can use them is found out
    /// here by trying, so nobody has to know: they are switched on, the pen is raised as
    /// a jog, and if the plotter refuses that (`error:15`, no alarm) they are switched off
    /// again. Either way the plotter is left able to draw.
    ///
    /// Home is found again in between, with the guard off. A stock build counts its
    /// positions back from the saved travel, so a position kept from before the size
    /// changed would put the bed in the wrong place; and the head may stand beyond the
    /// new size, as it does right after the far corner was measured. Work zero is set at
    /// the home corner afterwards, as after every homing.
    ///
    /// Homing (`$22`) is switched on with the size: the plotter refuses soft limits
    /// without it.
    public func saveBedSize(
        travelX: Double,
        travelY: Double,
        machine: MachineProfile,
        stepsX: Double? = nil,
        stepsY: Double? = nil,
        guardWasOn: Bool = false,
        homingTimeout: TimeInterval = 240
    ) throws -> BedSizeResult {
        try conversation("saving the bed size") { () throws -> BedSizeResult in
            let status = try waitForClearSwitches()
            var before = try askSettings()
            // Measuring temporarily disabled the guard. A cancelled save must
            // restore the value from before the measurement began.
            if guardWasOn { before["$20"] = 1 }
            var changes: [(String, Double)] = [("$20", 0), ("$22", 1)]
            if let stepsX { changes.append(("$100", stepsX)) }
            if let stepsY { changes.append(("$101", stepsY)) }
            changes += [("$130", travelX), ("$131", travelY)]
            _ = try applySetupSettings(changes, from: before) {
                if status.activity != .alarm {
                    guard try raisePen(to: machine.penUpZ, feed: machine.penLiftFeed) else {
                        throw GRBLClientError.notReady("The pen could not be raised before saving the bed size.")
                    }
                }
                _ = try waitForClearSwitches()
            }
            // Once homing starts, positions may belong to the new travel. A
            // failed homing cycle must leave the guard off until home is found.
            appendConsole("--- Finding home again with the new bed size ($H) ---")
            do {
                try ask("$H", timeout: homingTimeout)
            } catch GRBLClientError.commandTimeout {
                throw GRBLClientError.commandTimeout(
                    "Finding home did not finish within \(Int(homingTimeout)) seconds. If the head is still moving, press Emergency Stop."
                )
            }
            try ask("G10 L20 P1 X0 Y0", timeout: 3.0)
            try requestStatus()
            _ = try nextStatus(within: 0.5)
            let homed = lastStatus

            try write(setting: "$20", value: 1)
            var settings = try askSettings()
            try verify(settings, "$20", equals: 1)
            if try raisePen(to: machine.penUpZ, feed: machine.penLiftFeed) {
                return BedSizeResult(settings: settings, guardOn: true, guardStopsPen: false, homed: homed)
            }
            appendConsole("--- The plotter's soft limits refuse the pen: switching them off again ---")
            try write(setting: "$20", value: 0)
            settings = try askSettings()
            try verify(settings, "$20", equals: 0)
            return BedSizeResult(settings: settings, guardOn: false, guardStopsPen: true, homed: homed)
        }
    }

    /// Moves the raised pen once around the edge of the saved bed size and returns when
    /// it is back at the home corner.
    ///
    /// The corners are sent as jogs in machine positions, so a corner the plotter does
    /// not allow is refused without an alarm, and a work offset left somewhere else does
    /// not move the rectangle. Needs a homed plotter whose machine zero is known.
    public func traceBedEdge(machine: MachineProfile, inset: Double = 1, timeout: TimeInterval = 300) throws {
        try conversation("tracing the edge of the bed") {
            if try waitUntilStill(timeout: standstillTimeout) == .alarm {
                throw GRBLClientError.notReady(
                    "The plotter is locked (Alarm). Find home, then try again."
                )
            }
            guard let envelope = machine.travelEnvelope,
                  envelope.maxX - envelope.minX > 2 * inset,
                  envelope.maxY - envelope.minY > 2 * inset
            else {
                throw GRBLClientError.notReady(
                    "The plotter has not shown where its home corner is. Find home, then try again."
                )
            }
            guard try raisePen(to: machine.penUpZ, feed: machine.penLiftFeed) else {
                throw GRBLClientError.penLiftRefused(height: machine.penUpZ)
            }
            for corner in Self.edgeCorners(of: envelope, machine: machine, inset: inset) {
                try ask(
                    String(format: "$J=G53 G90 G21 X%.3f Y%.3f F%.3f", corner.x, corner.y, machine.jogFeed),
                    timeout: 5
                )
            }
            if try waitUntilStill(timeout: timeout) == nil {
                Thread.sleep(forTimeInterval: 1.0)
            }
        }
    }

    /// The corners of the bed in machine positions, starting and ending at the home
    /// corner. An axis that homes to its low end has home at the low edge of its range.
    static func edgeCorners(of envelope: PlotBounds, machine: MachineProfile, inset: Double) -> [PlotPoint] {
        let low = (x: envelope.minX + inset, y: envelope.minY + inset)
        let high = (x: envelope.maxX - inset, y: envelope.maxY - inset)
        let homeX = machine.homingDirInvertX ? low.x : high.x
        let farX = machine.homingDirInvertX ? high.x : low.x
        let homeY = machine.homingDirInvertY ? low.y : high.y
        let farY = machine.homingDirInvertY ? high.y : low.y
        return [
            PlotPoint(x: homeX, y: homeY),
            PlotPoint(x: farX, y: homeY),
            PlotPoint(x: farX, y: farY),
            PlotPoint(x: homeX, y: farY),
            PlotPoint(x: homeX, y: homeY),
        ]
    }

    /// Draws two lines of a known length from near the home corner, one along each
    /// axis, for measuring with a ruler. Returns when the pen is up again.
    ///
    /// Every move is a jog: jogs queue behind one another, and one the plotter does not
    /// allow is refused without an alarm. If a line is refused after the pen went down,
    /// the pen is raised before the reason is passed on.
    public func drawRulerLines(
        machine: MachineProfile,
        length: Double,
        start: Double = 10,
        timeout: TimeInterval = 180
    ) throws {
        try conversation("drawing the test lines") {
            if try waitUntilStill(timeout: standstillTimeout) == .alarm {
                throw GRBLClientError.notReady(
                    "The plotter is locked (Alarm). Find home, then try again."
                )
            }
            guard try raisePen(to: machine.penUpZ, feed: machine.penLiftFeed) else {
                throw GRBLClientError.penLiftRefused(height: machine.penUpZ)
            }
            try ask(String(format: "$J=G90 G21 X%.3f Y%.3f F%.3f", start, start, machine.jogFeed), timeout: 5)
            for jog in Self.penLandingJogs(to: machine.z(forPressure: 0.5), machine: machine) {
                try ask(jog, timeout: 5)
            }
            do {
                try ask(String(format: "$J=G91 G21 X%.3f F%.3f", length, machine.drawFeed), timeout: 5)
                try ask(String(format: "$J=G91 G21 Y%.3f F%.3f", length, machine.drawFeed), timeout: 5)
            } catch {
                _ = try? ask(Self.penJog(to: machine.penUpZ, feed: machine.penLiftFeed), timeout: 5)
                throw error
            }
            try ask(Self.penJog(to: machine.penUpZ, feed: machine.penLiftFeed), timeout: 5)
            if try waitUntilStill(timeout: timeout) == nil {
                Thread.sleep(forTimeInterval: 1.0)
            }
        }
    }

    /// A jog of the pen to a work height.
    static func penJog(to z: Double, feed: Double) -> String {
        String(format: "$J=G90 G21 Z%.3f F%.3f", z, feed)
    }

    /// The jogs that put the pen down at `z`: fast to a millimetre above, then slowly, so
    /// the tip is set on the paper instead of driven into it.
    static func penLandingJogs(to z: Double, machine: MachineProfile) -> [String] {
        let slow = penJog(to: z, feed: min(MachineProfile.landingFeed, max(machine.drawFeed, 1)))
        let approach = z + MachineProfile.landingMm
        guard approach < machine.penUpZ - 0.001 else { return [slow] }
        return [penJog(to: approach, feed: machine.penLiftFeed), slow]
    }

    /// Takes the raised pen to a place on the sheet, lowers the lift slowly to `z` and
    /// leaves it there, so a pen can be seated with its tip resting on the paper.
    /// Returns when the lift is still.
    public func holdPenForSeating(
        machine: MachineProfile,
        x: Double,
        y: Double,
        z: Double,
        timeout: TimeInterval = 120
    ) throws {
        try conversation("lowering the pen lift") {
            if try waitUntilStill(timeout: standstillTimeout) == .alarm {
                throw GRBLClientError.notReady(
                    "The plotter is locked (Alarm). Find home, then try again."
                )
            }
            guard try raisePen(to: machine.penUpZ, feed: machine.penLiftFeed) else {
                throw GRBLClientError.penLiftRefused(height: machine.penUpZ)
            }
            try ask(String(format: "$J=G90 G21 X%.3f Y%.3f F%.3f", x, y, machine.jogFeed), timeout: 5)
            for jog in Self.penLandingJogs(to: z, machine: machine) {
                try ask(jog, timeout: 5)
            }
            if try waitUntilStill(timeout: timeout) == nil {
                Thread.sleep(forTimeInterval: 1.0)
            }
        }
    }

    /// Draws one short line at the height `z` and raises the pen: the test mark that
    /// shows whether a seated pen draws. If the line is refused after the pen went down,
    /// the pen is raised before the reason is passed on.
    public func drawSeatMark(
        machine: MachineProfile,
        from: SIMD2<Double>,
        to: SIMD2<Double>,
        z: Double,
        timeout: TimeInterval = 120
    ) throws {
        try conversation("drawing the test mark") {
            if try waitUntilStill(timeout: standstillTimeout) == .alarm {
                throw GRBLClientError.notReady(
                    "The plotter is locked (Alarm). Find home, then try again."
                )
            }
            guard try raisePen(to: machine.penUpZ, feed: machine.penLiftFeed) else {
                throw GRBLClientError.penLiftRefused(height: machine.penUpZ)
            }
            try ask(String(format: "$J=G90 G21 X%.3f Y%.3f F%.3f", from.x, from.y, machine.jogFeed), timeout: 5)
            do {
                for jog in Self.penLandingJogs(to: z, machine: machine) {
                    try ask(jog, timeout: 5)
                }
                try ask(String(format: "$J=G90 G21 X%.3f Y%.3f F%.3f", to.x, to.y, machine.drawFeed), timeout: 5)
            } catch {
                _ = try? ask(Self.penJog(to: machine.penUpZ, feed: machine.penLiftFeed), timeout: 5)
                throw error
            }
            try ask(Self.penJog(to: machine.penUpZ, feed: machine.penLiftFeed), timeout: 5)
            if try waitUntilStill(timeout: timeout) == nil {
                Thread.sleep(forTimeInterval: 1.0)
            }
        }
    }

    /// The height a refused pen jog asked for, when `sent` is one and `reply` is GRBL's
    /// "beyond travel" answer (`error:15`). Nil for anything else.
    public static func refusedPenHeight(sent: String?, reply: String) -> Double? {
        guard let sent, GRBLCodes.number(in: reply) == 15, reply.hasPrefix("error") else { return nil }
        let upper = sent.uppercased()
        guard upper.hasPrefix("$J="), let words = GCodeParser.words(in: String(upper.dropFirst(3))) else {
            return nil
        }
        guard !words.contains(where: { $0.letter == "X" || $0.letter == "Y" }) else { return nil }
        return words.first { $0.letter == "Z" }?.value
    }

    /// Raises the pen inside a conversation and waits for the lift to end. Returns false,
    /// with nothing moved and the plotter still unlocked, when its soft limits do not
    /// allow that height.
    private func raisePen(to z: Double, feed: Double) throws -> Bool {
        try settlePenOffset()
        do {
            try ask(Self.penJog(to: z, feed: feed), timeout: 5)
        } catch GRBLClientError.rejected(_, let reply) where GRBLCodes.number(in: reply) == 15 {
            return false
        }
        if try waitUntilStill(timeout: max(standstillTimeout, 20)) == nil {
            // No status reports to go by: give the lift time to finish.
            Thread.sleep(forTimeInterval: 1.0)
        }
        return true
    }

    /// The modal state every job is checked against, which is also GRBL's own after a
    /// reset: rapid motion, the first work coordinate system, the XY plane, millimetres,
    /// absolute distances and feed per minute.
    public static let jobModalState = "G0 G54 G17 G21 G90 G94"

    /// Lets go of a plotter that was left paused when its link dropped, so that it runs
    /// what it had already been sent and comes to rest. A plotter that is not paused is
    /// left alone.
    public func releaseHold(timeout: TimeInterval = 5) throws {
        try conversation("resuming the plot") {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                try requestStatus()
                guard let status = try nextStatus(within: 0.4) else { return }
                guard status.activity == .held else { return }
                try sendRealtime(GRBLRealtime.cycleStart)
                // A pause in the program answers its `ok` now, long after the stream
                // that sent it ended. Read it here so it is not taken for another's.
                _ = try drain(timeout: 0.2)
            }
            throw GRBLClientError.notReady("The plotter stayed paused. Stop it, then start the plot again.")
        }
    }

    /// Gets the plotter ready for a job and returns once it is.
    ///
    /// The plotter must be at rest: a job line sent during a jog is refused (`error:9`).
    /// Its modal state is then set to the one the job was checked against, so a job that
    /// does not say `G90` or `G21` itself cannot inherit `G91` or inches from an earlier
    /// command. Last, the pen is moved to the highest point the job reaches, as a jog:
    /// soft limits that do not allow that height answer `error:15` here, before the job,
    /// where the same move inside the job would raise `ALARM:2` and lock the plotter.
    ///
    /// `penHeights` are the heights the job names, lowest to highest. A job that names a
    /// single height never lifts the pen, and that height may be the one it draws at:
    /// the pen is then not lowered to it from above, or the job's first travel would
    /// draw a line.
    ///
    /// Throws, with nothing of the job sent, when the plotter is moving, held or locked,
    /// or when the pen lift is refused (`penLiftRefused`).
    public func prepareForJob(
        penHeights: ClosedRange<Double>?,
        liftFeed: Double,
        timeout: TimeInterval = 3,
        expectedStatus: GRBLStatus? = nil,
        checkStart: () throws -> Void = {}
    ) throws {
        try conversation("starting the job") {
            try checkStart()
            switch try waitUntilStill(timeout: timeout) {
            case .alarm?:
                throw GRBLClientError.notReady(
                    "The plotter is locked (Alarm). Home X/Y or unlock it, then start again."
                )
            default:
                break
            }
            try checkStart()
            try ask(Self.jobModalState, timeout: 3)
            // G54 or an earlier queued jog may have changed the coordinates used
            // during preflight. Verify before lifting the pen and again after it.
            if let expectedStatus { try confirmJobPosition(expectedStatus, timeout: timeout) }
            guard let penHeights else { return }
            let top = penHeights.upperBound
            if penHeights.lowerBound == top {
                let status = lastStatus
                if status.hasReliableWorkOffset, status.wpos.z > top + 0.001 { return }
            }
            // From a pen already at that height the jog goes nowhere, and GRBL still
            // checks its target against the soft limits.
            try checkStart()
            if try !raisePen(to: top, feed: liftFeed) {
                throw GRBLClientError.penLiftRefused(height: top)
            }
            if let expectedStatus { try confirmJobPosition(expectedStatus, timeout: timeout) }
        }
    }

    private func confirmJobPosition(_ expected: GRBLStatus, timeout: TimeInterval) throws {
        guard try waitUntilStill(timeout: timeout) == .idle else {
            throw GRBLClientError.notReady("The plotter did not confirm it was idle. Check the connection and position.")
        }
        let live = lastStatus
        guard live.hasReliableWorkOffset, expected.hasReliableWorkOffset,
              abs(live.wpos.x - expected.wpos.x) <= 0.001,
              abs(live.wpos.y - expected.wpos.y) <= 0.001,
              (0..<3).allSatisfy({ abs(live.wco[$0] - expected.wco[$0]) <= 0.001 }) else {
            throw GRBLClientError.notReady("The plotter position or work offset changed. Check the preview and frame again.")
        }
    }

    /// Set current XY as work coordinate zero (G54 via G10 L20).
    /// Waits for `ok` and refreshes status so WPos/WCO are visible to the host.
    /// Fire-and-forget G10 left the UI on stale MPos and looked like “home never set”.
    public func setWorkZero() throws {
        try conversation("setting work zero") {
            _ = try waitUntilStill(timeout: standstillTimeout)
            try ask("G10 L20 P1 X0 Y0", timeout: 3.0)
            try requestStatus()
            _ = try nextStatus(within: 0.35)
        }
    }

    /// Pen up, then to the work origin. Both are jogs, so the second queues behind the
    /// first and a target beyond the soft limits is refused rather than raising an alarm.
    public func goToOrigin(machine: MachineProfile) throws {
        try penUp(machine)
        try sendManualLine("$J=G90 G21 X0 Y0 F\(fmt(machine.jogFeed))")
    }

    /// Write a GRBL `$` setting (e.g. `$100=80`) and wait for `ok`.
    ///
    /// GRBL refuses settings while it is moving, so this first waits for it to stand still.
    public func setSetting(_ key: String, value: Double) throws {
        try conversation("saving a setting") {
            _ = try waitUntilStill(timeout: standstillTimeout)
            try write(setting: key, value: value)
        }
    }

    /// Soft max travel in mm (`$130` / `$131`).
    public func applyTravelLimits(x: Double, y: Double) throws {
        try conversation("saving travel limits") {
            _ = try waitUntilStill(timeout: standstillTimeout)
            try write(setting: "$130", value: x)
            try write(setting: "$131", value: y)
        }
    }

    /// Steps per mm (`$100` / `$101`).
    public func applyStepsPerMm(x: Double?, y: Double?) throws {
        try conversation("saving steps per mm") {
            _ = try waitUntilStill(timeout: standstillTimeout)
            if let x { try write(setting: "$100", value: x) }
            if let y { try write(setting: "$101", value: y) }
        }
    }

    /// Write steps/mm, then read `$$` back and return the confirmed values.
    public func applyStepsPerMmWithReadback(x: Double?, y: Double?) throws -> (x: Double?, y: Double?) {
        try conversation("saving steps per mm") { () throws -> (x: Double?, y: Double?) in
            _ = try waitUntilStill(timeout: standstillTimeout)
            if let x { try write(setting: "$100", value: x) }
            if let y { try write(setting: "$101", value: y) }
            let settings = try askSettings()
            return (settings["$100"], settings["$101"])
        }
    }

    /// Writes settings, reads `$$` back and checks that each one took.
    ///
    /// Returns the settings as the plotter now reports them. Throws `notApplied` when a
    /// value reads back different from what was written.
    public func writeSettings(_ changes: [(key: String, value: Double)]) throws -> [String: Double] {
        try conversation("saving settings") { () throws -> [String: Double] in
            _ = try waitUntilStill(timeout: standstillTimeout)
            for change in changes {
                try write(setting: change.key, value: change.value)
            }
            let settings = try askSettings()
            for change in changes {
                let name = Self.settingName(change.key)
                try verify(settings, name, equals: change.value)
            }
            return settings
        }
    }

    /// Reverses, or sets, the direction of one axis (`$3`), working from the plotter's own
    /// value rather than a remembered one, so the other axes are never touched.
    ///
    /// - Parameters:
    ///   - axisBit: 0 for X, 1 for Y, 2 for Z.
    ///   - inverted: the wanted state of the bit, or nil to reverse whatever it is now.
    ///   - keepHomeEnd: also flip the axis's homing direction bit (`$23`). The motor's
    ///     real direction is the commanded one combined with `$3`, so reversing `$3` alone
    ///     would send Home to the opposite end, away from the switch.
    ///
    /// Both values are read back afterwards. If either write fails, the direction is put
    /// back, so the two settings never end up half changed.
    public func setDirectionInverted(
        axisBit: Int,
        inverted: Bool? = nil,
        keepHomeEnd: Bool = true
    ) throws -> GRBLDirectionChange {
        try conversation("reversing an axis") { () throws -> GRBLDirectionChange in
            _ = try waitUntilStill(timeout: standstillTimeout)
            let before = try askSettings()
            guard let oldDirection = before["$3"].map({ Int($0) }) else {
                throw GRBLClientError.notApplied(
                    "The plotter did not report its direction setting ($3), so nothing was changed."
                )
            }
            let bit = 1 << axisBit
            let isInverted = oldDirection & bit != 0
            if let inverted, inverted == isInverted {
                return GRBLDirectionChange(settings: before, changed: false, homingDirectionFollowed: false)
            }
            let newDirection = oldDirection ^ bit
            let oldHoming = before["$23"].map { Int($0) }
            let newHoming: Int?
            if keepHomeEnd, let oldHoming {
                newHoming = oldHoming ^ bit
            } else {
                newHoming = nil
            }

            try write(setting: "$3", value: Double(newDirection))
            do {
                if let newHoming { try write(setting: "$23", value: Double(newHoming)) }
                let after = try askSettings()
                try verify(after, "$3", equals: Double(newDirection))
                if let newHoming { try verify(after, "$23", equals: Double(newHoming)) }
                return GRBLDirectionChange(
                    settings: after,
                    changed: true,
                    homingDirectionFollowed: newHoming != nil
                )
            } catch {
                appendConsole("--- Putting direction ($3) back to \(oldDirection) ---")
                try? write(setting: "$3", value: Double(oldDirection))
                if let oldHoming, newHoming != nil {
                    try? write(setting: "$23", value: Double(oldHoming))
                }
                throw error
            }
        }
    }

    /// Reverses which end Home seeks on one axis (`$23`), from the plotter's own value,
    /// and reads it back. Returns the settings as the plotter now reports them.
    public func flipHomingDirection(axisBit: Int) throws -> [String: Double] {
        try conversation("changing the home direction") { () throws -> [String: Double] in
            _ = try waitUntilStill(timeout: standstillTimeout)
            let before = try askSettings()
            guard let old = before["$23"].map({ Int($0) }) else {
                throw GRBLClientError.notApplied(
                    "The plotter did not report its homing direction ($23), so nothing was changed."
                )
            }
            let wanted = old ^ (1 << axisBit)
            try write(setting: "$23", value: Double(wanted))
            let after = try askSettings()
            try verify(after, "$23", equals: Double(wanted))
            return after
        }
    }

    /// Brief pen-down mark on paper, then lift (for calibration dots).
    public func markPoint(machine: MachineProfile, dwellSeconds: Double = 0.15) throws {
        try penDown(machine)
        Thread.sleep(forTimeInterval: dwellSeconds)
        try penUp(machine)
    }

    public func probe() throws -> GRBLProbeResult {
        try conversation("reading the firmware", wait: 4.0) { () throws -> GRBLProbeResult in
            // A reset while the head moves raises ALARM:3 and loses the position.
            _ = try waitUntilStill(timeout: standstillTimeout)
            try softReset()
            Thread.sleep(forTimeInterval: 0.5)
            let banner = try drain(timeout: 0.8)
            continueAfterOwnReset()

            let build = try ask("$I", timeout: 2.0).joined(separator: "\n")
            let settingsText = try ask("$$", timeout: 3.0).joined(separator: "\n")

            return GRBLProbeResult(
                buildInfo: build,
                settingsText: settingsText,
                settings: GRBLProbeResult.parseSettings(settingsText),
                banner: banner
            )
        }
    }

    /// Read `$$` only — no soft-reset. Safe during an open calibration wizard.
    /// Waits for the plotter to stand still first: it refuses `$$` while moving.
    public func readSettings() throws -> [String: Double] {
        try conversation("reading settings") { () throws -> [String: Double] in
            _ = try waitUntilStill(timeout: standstillTimeout)
            return try askSettings()
        }
    }

    /// Read the firmware's build info (`$I`) — no soft-reset. Its `[OPT:…]` line lists
    /// the options the firmware was built with.
    public func readBuildInfo() throws -> String {
        try conversation("reading the firmware") { () throws -> String in
            _ = try waitUntilStill(timeout: standstillTimeout)
            return try ask("$I", timeout: 2.0).joined(separator: "\n")
        }
    }

    // MARK: - Conversations

    private static func busyMessage(_ label: String) -> String {
        "The plotter is busy (\(label)). Try again when it has finished."
    }

    /// Runs `body` as the only reader of the link. Lines from `sendLine` are refused
    /// meanwhile, and the replies still owed to earlier lines are collected first.
    private func conversation<T>(
        _ label: String,
        wait: TimeInterval = 1.5,
        sendingWaitingLines: Bool = true,
        _ body: () throws -> T
    ) throws -> T {
        guard transport.isOpen else { throw SerialPortError.notOpen }
        guard readLock.lock(before: Date().addingTimeInterval(wait)) else {
            writeLock.lock()
            let running = conversationLabel
            writeLock.unlock()
            throw GRBLClientError.busy(Self.busyMessage(running ?? "another command"))
        }
        defer { readLock.unlock() }
        writeLock.lock()
        conversationLabel = label
        writeLock.unlock()
        defer {
            writeLock.lock()
            conversationLabel = nil
            writeLock.unlock()
        }
        // A restart that arrived since the last conversation, as after a home that found
        // no switch, belongs to that one and must not end this one.
        try Task.checkCancellation()
        try absorbArrivedLines()
        conversationResetCount = currentResetCount
        try settle()
        if sendingWaitingLines {
            try sendWaitingLinesFirst()
        } else {
            stateLock.lock()
            waitingLines.removeAll()
            stateLock.unlock()
        }
        return try body()
    }

    /// Manual moves still waiting their turn were asked for before this conversation, so
    /// they go first, each once the plotter has come to rest.
    private func sendWaitingLinesFirst() throws {
        while true {
            stateLock.lock()
            guard !waitingLines.isEmpty else {
                stateLock.unlock()
                return
            }
            let item = waitingLines.removeFirst()
            stateLock.unlock()
            if try waitUntilStill(timeout: standstillTimeout) == .alarm {
                stateLock.lock()
                waitingLines.removeAll()
                stateLock.unlock()
                return
            }
            do {
                try ask(item.line, timeout: 5)
            } catch GRBLClientError.rejected(let command, let reply) {
                onCommandRejected?(command, reply)
            }
        }
    }

    /// Sends the manual lines that were held back, as far as the plotter can now take
    /// them. Called from the poll timer, which holds `readLock`, so no conversation runs.
    private func serveWaitingLines() {
        var dropped: [(line: String, reason: String)] = []
        writeLock.lock()
        while conversationLabel == nil {
            let now = Date()
            stateLock.lock()
            guard let first = waitingLines.first else {
                stateLock.unlock()
                break
            }
            let activity = _lastStatus.activity
            if activity == .alarm || activity == .held {
                let reason = activity == .alarm
                    ? "The plotter is locked (Alarm), so the move was not sent."
                    : "The plotter is paused, so the move was not sent."
                dropped += waitingLines.map { ($0.line, reason) }
                waitingLines.removeAll()
                stateLock.unlock()
                break
            }
            if first.expires <= now {
                waitingLines.removeFirst()
                stateLock.unlock()
                dropped.append((first.line, "The plotter was still moving, so the move was not sent."))
                continue
            }
            // A plotter that does not answer status requests cannot be waited for: the
            // reply to the line itself then decides.
            if mustWaitUnlocked(first.kind), unansweredWaitingRequests < 5 {
                let ask = now.timeIntervalSince(lastWaitingStatusRequest) >= 0.1
                if ask {
                    lastWaitingStatusRequest = now
                    unansweredWaitingRequests += 1
                }
                stateLock.unlock()
                if ask { try? requestStatus() }
                break
            }
            waitingLines.removeFirst()
            stateLock.unlock()
            do {
                try writeLine(first.line, awaitReply: true)
            } catch {
                dropped.append((first.line, error.localizedDescription))
            }
        }
        writeLock.unlock()
        for item in dropped {
            appendConsole("--- Not sent: \(item.line). \(item.reason) ---")
            onManualLineDropped?(item.line, item.reason)
        }
    }

    var currentResetCount: Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return resetCount
    }

    /// A reset, from Emergency Stop or the plotter itself, ends the conversation: what it
    /// was about to send must not start new motion after a stop.
    private func ensureNotReset() throws {
        try Task.checkCancellation()
        guard currentResetCount == conversationResetCount else {
            throw GRBLClientError.interrupted("The plotter was reset, so the command was abandoned.")
        }
    }

    /// For a conversation that resets the plotter itself, once the restart has been read.
    private func continueAfterOwnReset() {
        conversationResetCount = currentResetCount
    }

    /// Handles the lines that have already arrived, without waiting for more.
    private func absorbArrivedLines() throws {
        let chunk = try transport.read(maxLength: 4096, timeout: 0.0)
        if !chunk.isEmpty { readBuffer.append(chunk) }
        while let line = popLine() {
            handleIncoming(line, mine: false)
        }
    }

    /// GRBL restarts itself after a home that failed, and says so just after the `ok`.
    /// Reading that here keeps it out of the next command's answer.
    private func absorbRestartAfterAlarm() {
        let deadline = Date().addingTimeInterval(0.25)
        while let line = try? nextLine(until: deadline, mine: false) {
            if line.hasPrefix("Grbl ") { return }
        }
    }

    /// Collects the replies owed to lines sent before the conversation began.
    private func settle(timeout: TimeInterval = 1.0) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while pendingReplies > 0 {
            guard try nextLine(until: deadline, mine: false) != nil else { break }
        }
        // Whatever is still unanswered is given up on, so it cannot be confused with the
        // reply to the conversation's own command.
        stateLock.lock()
        awaitingReply.removeAll()
        stateLock.unlock()
    }

    private var pendingReplies: Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return awaitingReply.count
    }

    /// Sends a line and waits for its `ok`. Returns the lines that came before it.
    @discardableResult
    private func ask(_ line: String, timeout: TimeInterval) throws -> [String] {
        try ensureNotReset()
        try writeLine(line, awaitReply: false)
        var deadline = Date().addingTimeInterval(timeout)
        var lines: [String] = []
        var alarm: String?
        while let reply = try nextLine(until: deadline, mine: true) {
            if reply == "ok" {
                if let alarm {
                    absorbRestartAfterAlarm()
                    throw GRBLClientError.alarm(command: line, reply: alarm)
                }
                return lines
            }
            if reply.hasPrefix("error:") {
                throw GRBLClientError.rejected(command: line, reply: reply)
            }
            if reply.hasPrefix("ALARM:") {
                // GRBL usually follows a failed cycle with `ok`; don't wait long for it.
                alarm = reply
                deadline = min(deadline, Date().addingTimeInterval(0.5))
                continue
            }
            if reply.hasPrefix("Grbl ") {
                if let alarm { throw GRBLClientError.alarm(command: line, reply: alarm) }
                throw GRBLClientError.interrupted("The plotter restarted before it answered “\(line)”.")
            }
            if GRBLStatus.parse(reply) == nil {
                lines.append(reply)
            }
        }
        if let alarm { throw GRBLClientError.alarm(command: line, reply: alarm) }
        throw GRBLClientError.commandTimeout(
            "The plotter did not answer “\(line)” within \(Self.seconds(timeout)) seconds."
        )
    }

    private func askSettings() throws -> [String: Double] {
        let text = try ask("$$", timeout: 3.0).joined(separator: "\n")
        return GRBLProbeResult.parseSettings(text)
    }

    private static func settingName(_ key: String) -> String {
        key.hasPrefix("$") ? key : "$\(key)"
    }

    private func write(setting key: String, value: Double) throws {
        // Some controllers require integer literals for flags and direction masks.
        let settingValue = Int(exactly: value).map(String.init) ?? fmt(value)
        try ask("\(Self.settingName(key))=\(settingValue)", timeout: 3.0)
    }

    private func verify(_ settings: [String: Double], _ name: String, equals wanted: Double) throws {
        guard let got = settings[name] else {
            throw GRBLClientError.notApplied(
                "The plotter did not report \(name) after it was changed, so the change is not confirmed."
            )
        }
        // GRBL stores single-precision values and prints three decimals.
        let tolerance = max(0.002, abs(wanted) * 0.000_01)
        guard abs(got - wanted) <= tolerance else {
            throw GRBLClientError.notApplied(
                "The plotter kept \(name)=\(fmt(got)) instead of \(fmt(wanted))."
            )
        }
    }

    /// Waits until the plotter reports that it is standing still.
    ///
    /// Idle has to be reported twice in a row, so a move that is queued but has not started
    /// is not mistaken for rest. Returns `.idle` or `.alarm`, or nil when the plotter does
    /// not answer status requests at all, in which case the command's own reply decides.
    @discardableResult
    private func waitUntilStill(timeout: TimeInterval) throws -> GRBLActivity? {
        let deadline = Date().addingTimeInterval(timeout)
        var idleReports = 0
        var unanswered = 0
        while Date() < deadline {
            try ensureNotReset()
            try requestStatus()
            guard let status = try nextStatus(within: 0.4) else {
                unanswered += 1
                if unanswered >= 3 { return nil }
                continue
            }
            unanswered = 0
            switch status.activity {
            case .idle:
                idleReports += 1
                if idleReports >= 2 { return .idle }
            case .alarm:
                return .alarm
            case .moving:
                idleReports = 0
            case .held:
                throw GRBLClientError.notReady(
                    "The plotter is paused part-way through a move. Resume or stop it, then try again."
                )
            case .other:
                throw GRBLClientError.notReady(
                    "The plotter reports “\(status.state)” and cannot take this command now."
                )
            }
            // GRBL's own guidance is to ask for status no more than about ten times a second.
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw GRBLClientError.notReady(
            "The plotter is still moving. Wait for it to stop, then try again."
        )
    }

    private func nextStatus(within timeout: TimeInterval) throws -> GRBLStatus? {
        let deadline = Date().addingTimeInterval(timeout)
        while let line = try nextLine(until: deadline, mine: false) {
            if let status = GRBLStatus.parse(line) { return status }
        }
        return nil
    }

    private func drain(timeout: TimeInterval) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var lines: [String] = []
        while let line = try nextLine(until: deadline, mine: false) {
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// The next line from the plotter, waiting until `deadline` for one. Only for the
    /// holder of `readLock`. `mine` marks a reply to the conversation's own command.
    private func nextLine(until deadline: Date, mine: Bool) throws -> String? {
        while true {
            while let line = popLine() {
                guard !line.isEmpty else { continue }
                handleIncoming(line, mine: mine)
                return line
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return nil }
            let data = try transport.read(maxLength: 4096, timeout: min(0.05, remaining))
            if data.isEmpty {
                // A transport that returns at once with nothing must not spin the CPU.
                Thread.sleep(forTimeInterval: 0.002)
            } else {
                readBuffer.append(data)
            }
        }
    }

    // MARK: - Internals

    private func writeLine(_ line: String, awaitReply: Bool) throws {
        guard transport.isOpen else { throw SerialPortError.notOpen }
        let wire = axisSwap ? AxisSwap.exchange(line) : line
        let payload = wire.hasSuffix("\n") ? wire : wire + "\n"
        guard let data = payload.data(using: .utf8) else { throw SerialPortError.writeFailed }
        appendConsole("> \(line)")
        if awaitReply {
            stateLock.lock()
            awaitingReply.append(line)
            // A plotter that has stopped answering must not grow this without end.
            if awaitingReply.count > 256 {
                awaitingReply.removeFirst(awaitingReply.count - 256)
            }
            stateLock.unlock()
        }
        try transport.write(data)
        if let kind = Self.motionKind(of: line) {
            stateLock.lock()
            motionInFlight = kind
            lastMotionSentAt = Date()
            restReportsSinceMotion = 0
            stateLock.unlock()
        }
    }

    private func startPolling() {
        stopPolling()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler { [weak self] in
            self?.poll()
        }
        timer.resume()
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    private func poll() {
        // A conversation is reading: it handles everything that arrives.
        guard readLock.try() else { return }
        defer { readLock.unlock() }
        do {
            let chunk = try transport.read(maxLength: 4096, timeout: 0.0)
            if !chunk.isEmpty { readBuffer.append(chunk) }
            while let line = popLine() {
                handleIncoming(line, mine: false)
            }
            serveWaitingLines()
        } catch {
            stateLock.lock()
            let wasClosing = closing
            stateLock.unlock()
            if !wasClosing {
                setConnection(.fault(error.localizedDescription))
            }
        }
    }

    private func popLine() -> String? {
        guard let idx = readBuffer.firstIndex(of: 0x0A) else { return nil }
        let slice = readBuffer.subdata(in: readBuffer.startIndex..<idx)
        let next = readBuffer.index(after: idx)
        readBuffer.removeSubrange(readBuffer.startIndex..<next)
        var line = String(data: slice, encoding: .utf8) ?? ""
        if line.hasSuffix("\r") { line.removeLast() }
        return axisSwap ? AxisSwap.exchange(line) : line
    }

    private func handleIncoming(_ line: String, mine: Bool) {
        guard !line.isEmpty else { return }
        appendConsole(line)

        var refused: (sent: String?, reply: String)?
        if line.hasPrefix("Grbl ") {
            // The plotter restarted: nothing sent before this will be answered. Its first
            // report after a restart carries the work offset again.
            stateLock.lock()
            awaitingReply.removeAll()
            forgetMotionUnlocked()
            resetCount += 1
            lastWorkOffset = nil
            stateLock.unlock()
        } else if line.hasPrefix("ALARM:") {
            // An alarm ends every move, and nothing may follow it by itself.
            stateLock.lock()
            forgetMotionUnlocked()
            stateLock.unlock()
        } else if !mine, line == "ok" || line.hasPrefix("error:") {
            stateLock.lock()
            let sent = awaitingReply.isEmpty ? nil : awaitingReply.removeFirst()
            stateLock.unlock()
            if line != "ok" { refused = (sent, line) }
        }

        onLine?(line)
        if let refused {
            onCommandRejected?(refused.sent, refused.reply)
        }
        if let parsed = GRBLStatus.parse(line) {
            stateLock.lock()
            if parsed.sawWCO { lastWorkOffset = parsed.wco }
            let status = parsed.filling(workOffset: lastWorkOffset)
            _lastStatus = status
            unansweredWaitingRequests = 0
            switch status.activity {
            case .idle:
                // A report can cross the line it follows, and GRBL reports Idle until a
                // queued move has started: only two reports at rest, both made after the
                // line had time to arrive, show that its move is over.
                if Date().timeIntervalSince(lastMotionSentAt) >= 0.08 {
                    restReportsSinceMotion += 1
                    if restReportsSinceMotion >= 2 { motionInFlight = nil }
                }
            case .alarm:
                motionInFlight = nil
            default:
                restReportsSinceMotion = 0
            }
            stateLock.unlock()
            onStatus?(status)
        }
    }

    private func setConnection(_ state: GRBLConnectionState) {
        stateLock.lock()
        let changed = _connectionState != state
        _connectionState = state
        stateLock.unlock()
        if changed { onConnectionChange?(state) }
    }

    private func appendConsole(_ line: String) {
        guard !line.isEmpty else { return }
        stateLock.lock()
        _consoleLines.append(line)
        if _consoleLines.count > 500 {
            _consoleLines.removeFirst(_consoleLines.count - 500)
        }
        stateLock.unlock()
        onConsole?(line)
    }

    private func fmt(_ v: Double) -> String {
        String(format: "%.3f", v)
    }

    private static func seconds(_ interval: TimeInterval) -> String {
        interval == interval.rounded() ? String(Int(interval)) : String(format: "%.1f", interval)
    }
}
