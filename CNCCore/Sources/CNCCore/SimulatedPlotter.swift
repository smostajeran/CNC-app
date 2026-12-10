import Foundation

/// A stand-in for a GRBL 1.1 controller, for tests and rehearsals without a plotter.
/// It keeps the rules a real one keeps:
///
/// - `$` settings, `$$` and `$H` are refused with `error:8` unless it is Idle or in Alarm.
/// - Moves are refused with `error:9` in Alarm.
/// - `$H` is refused with `error:5` while homing is switched off, answers `ok` only when
///   the cycle ends, sends no status reports meanwhile, and clears queued motion.
/// - A motor turns in the commanded direction combined with the `$3` bit of its axis,
///   and Home seeks the end chosen by `$23`.
/// - A reset during motion ends in Alarm; every reset is followed by the banner.
///
/// Moves take real time (`moveSeconds`), and replies can be delayed (`replyDelay`).
public final class SimulatedPlotter: GRBLTransport, @unchecked Sendable {
    private enum Motion { case none, jog, run, homing }
    public enum HomingOutcome: Sendable { case succeeds, findsNoSwitch }

    private let lock = NSLock()
    private var outbox: [(due: Date, data: Data)] = []
    private var motion: Motion = .none
    private var motionEnds = Date.distantPast
    private var alarm = false
    private var held = false
    private var owedReplies = 0
    private var _lines: [String] = []
    private var _settings: [String: Double] = [
        "$3": 0, "$20": 0, "$21": 0, "$22": 1, "$23": 0, "$27": 1,
        "$100": 80, "$101": 80, "$130": 390, "$131": 200,
    ]
    private var _physicalX = 0.0
    private var _homeSoughtPositiveX: Bool?
    private var _homingBeganDuringMove = false
    private var _lineSentBeforeEarlierReply = false
    private var _homingCycles = 0
    private var _moveSeconds = 0.25
    private var _homingSeconds = 0.3
    private var _replyDelay = 0.0
    private var _homingOutcome = HomingOutcome.succeeds
    private var _forgets: Set<String> = []
    private var _refuses: Set<String> = []
    public var isOpen = false

    public init() {}

    // These can be changed while a client is talking to the plotter.
    public var moveSeconds: Double {
        get { locked { _moveSeconds } }
        set { locked { _moveSeconds = newValue } }
    }
    public var homingSeconds: Double {
        get { locked { _homingSeconds } }
        set { locked { _homingSeconds = newValue } }
    }
    public var replyDelay: Double {
        get { locked { _replyDelay } }
        set { locked { _replyDelay = newValue } }
    }
    public var homingOutcome: HomingOutcome {
        get { locked { _homingOutcome } }
        set { locked { _homingOutcome = newValue } }
    }
    /// Settings the controller answers `ok` to but does not store.
    public var forgets: Set<String> {
        get { locked { _forgets } }
        set { locked { _forgets = newValue } }
    }
    /// Settings the controller refuses with `error:3`.
    public var refuses: Set<String> {
        get { locked { _refuses } }
        set { locked { _refuses = newValue } }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    public var lines: [String] { lock.lock(); defer { lock.unlock() }; return _lines }
    public var physicalX: Double { lock.lock(); defer { lock.unlock() }; return _physicalX }
    public var homeSoughtPositiveX: Bool? { lock.lock(); defer { lock.unlock() }; return _homeSoughtPositiveX }
    public var homingBeganDuringMove: Bool { lock.lock(); defer { lock.unlock() }; return _homingBeganDuringMove }
    public var lineSentBeforeEarlierReply: Bool { lock.lock(); defer { lock.unlock() }; return _lineSentBeforeEarlierReply }
    public var homingCycles: Int { lock.lock(); defer { lock.unlock() }; return _homingCycles }

    public func setting(_ name: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return _settings[name]
    }

    public func set(_ name: String, _ value: Double) {
        lock.lock(); _settings[name] = value; lock.unlock()
    }

    public func putInAlarm() {
        lock.lock(); alarm = true; lock.unlock()
    }

    public func hold() {
        lock.lock(); held = true; lock.unlock()
    }

    public func open(path: String, baudRate: Int) throws { isOpen = true }
    public func close() { isOpen = false }

    public func write(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        advance()
        if data == Data([GRBLRealtime.softReset]) { reset(); return }
        if data == Data([GRBLRealtime.status]) { reportStatus(); return }
        if data == Data([GRBLRealtime.feedHold]) || data == Data([GRBLRealtime.cycleStart]) { return }
        guard let text = String(data: data, encoding: .utf8), text.hasSuffix("\n") else { return }
        let line = String(text.dropLast())
        _lines.append(line)
        if owedReplies > 0 { _lineSentBeforeEarlierReply = true }
        owedReplies += 1
        execute(line)
    }

    public func read(maxLength: Int, timeout: TimeInterval) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        advance()
        let now = Date()
        guard let index = outbox.firstIndex(where: { $0.due <= now }) else { return Data() }
        // Replies leave in the order they were queued.
        guard index == 0 else { return Data() }
        let item = outbox.removeFirst()
        if item.data == Data("ok\n".utf8) || item.data.starts(with: Data("error:".utf8)) {
            owedReplies = max(0, owedReplies - 1)
        }
        return item.data
    }

    // MARK: - Controller behaviour (lock held)

    private func say(_ text: String, after delay: TimeInterval = 0) {
        outbox.append((Date().addingTimeInterval(_replyDelay + delay), Data((text + "\n").utf8)))
    }

    private var moving: Bool { motion != .none }

    private func advance() {
        guard moving, Date() >= motionEnds else { return }
        motion = .none
    }

    private func reportStatus() {
        // A real controller sends no reports while it homes.
        guard motion != .homing else { return }
        let state: String
        if alarm { state = "Alarm" }
        else if held { state = "Hold:0" }
        else {
            switch motion {
            case .none: state = "Idle"
            case .jog: state = "Jog"
            case .run: state = "Run"
            case .homing: state = "Home"
            }
        }
        say("<\(state)|MPos:0.000,0.000,0.000|FS:0,0|WCO:0.000,0.000,0.000>")
    }

    private func reset() {
        let wasHoming = motion == .homing
        let wasMoving = moving
        // Whatever was queued, including a pending homing result, is gone.
        outbox.removeAll()
        owedReplies = 0
        motion = .none
        held = false
        if wasHoming {
            say("ALARM:6")
            say("ok")
            alarm = true
        } else if wasMoving {
            say("ALARM:3")
            alarm = true
        }
        say("Grbl 1.1h ['$' for help]")
        if alarm { say("[MSG:'$H'|'$X' to unlock]") }
    }

    private func execute(_ line: String) {
        if line == "$$" {
            guard !moving, !held else { say("error:8"); return }
            for key in _settings.keys.sorted(by: { Int($0.dropFirst())! < Int($1.dropFirst())! }) {
                say("\(key)=" + String(format: "%.3f", _settings[key]!))
            }
            say("ok")
        } else if line == "$X" {
            alarm = false
            say("[MSG:Caution: Unlocked]")
            say("ok")
        } else if line == "$H" {
            home()
        } else if line.hasPrefix("$J=") {
            guard !alarm else { say("error:9"); return }
            let dx = word("X", in: line) ?? 0
            let inverted = Int(_settings["$3"] ?? 0) & 1 != 0
            _physicalX += inverted ? -dx : dx
            motion = .jog
            motionEnds = Date().addingTimeInterval(_moveSeconds)
            say("ok")
        } else if line.hasPrefix("$"), let eq = line.firstIndex(of: "=") {
            guard !moving, !held else { say("error:8"); return }
            let name = String(line[..<eq])
            guard !_refuses.contains(name), let value = Double(line[line.index(after: eq)...]) else {
                say("error:3")
                return
            }
            if !_forgets.contains(name) { _settings[name] = value }
            say("ok")
        } else if line.hasPrefix("G10") {
            guard !alarm else { say("error:9"); return }
            say("ok")
        } else {
            guard !alarm else { say("error:9"); return }
            motion = .run
            motionEnds = Date().addingTimeInterval(_moveSeconds)
            say("ok")
        }
    }

    private func home() {
        guard (_settings["$22"] ?? 0) >= 1 else { say("error:5"); return }
        if moving { _homingBeganDuringMove = true }
        guard !moving, !held else { say("error:8"); return }
        _homingCycles += 1
        // `$23` bit set: seek the negative end. `$3` bit set: the motor turns the other way.
        let seeksNegative = Int(_settings["$23"] ?? 0) & 1 != 0
        let inverted = Int(_settings["$3"] ?? 0) & 1 != 0
        _homeSoughtPositiveX = seeksNegative == inverted
        motion = .homing
        motionEnds = Date().addingTimeInterval(_homingSeconds)
        switch _homingOutcome {
        case .succeeds:
            alarm = false
            say("ok", after: _homingSeconds)
        case .findsNoSwitch:
            alarm = true
            say("ALARM:9", after: _homingSeconds)
            say("ok", after: _homingSeconds)
            say("Grbl 1.1h ['$' for help]", after: _homingSeconds)
            say("[MSG:'$H'|'$X' to unlock]", after: _homingSeconds)
        }
    }

    private func word(_ letter: Character, in line: String) -> Double? {
        for token in line.split(separator: " ") where token.first == letter {
            return Double(token.dropFirst())
        }
        return nil
    }
}
