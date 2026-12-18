import Foundation

/// A stand-in for a GRBL 1.1 controller, for tests and rehearsals without a plotter.
///
/// Its rules are taken from the GRBL 1.1h source (`protocol.c`, `system.c`, `limits.c`,
/// `motion_control.c`, `report.c`, `gcode.c`), not from how this app expects a plotter
/// to behave:
///
/// - A line is answered with exactly one `ok` or `error:N`, in the order received.
/// - `$n=v`, `$H`, `$I` and `$RST` need Idle or Alarm (`error:8`). `$$` is refused only
///   while a job runs or is held. `$J=` needs Idle or Jog (`error:8`), so it is refused
///   in Alarm and while a G-code move runs.
/// - G-code is refused in Alarm and while jogging (`error:9`).
/// - `$H` with homing off is `error:5`. It answers `ok` only when the cycle ends, sends
///   no status reports meanwhile, and a failed cycle is `ALARM:N`, `ok`, then a restart.
/// - A motor turns in the commanded direction combined with the `$3` bit of its axis.
///   Home seeks the end chosen by `$23`, and leaves the machine position negative
///   unless the firmware was built to make home the origin (`homingForcesOrigin`).
/// - Feed hold pauses a job (`Hold:1`, then `Hold:0`), cancels a jog, and holds an idle
///   plotter. While held, lines wait unread until cycle start.
/// - `M0` finishes the queued moves, holds, and answers `ok` only after cycle start.
///   `G4`, `M2` and `G10` also answer only once the queued moves have finished.
/// - A reset during motion is `ALARM:3`, during homing `ALARM:6`; at rest or in
///   `Hold:0` it raises none. A hard or soft limit alarm ignores everything but a reset.
/// - Status reports carry `WCO` on the first report after a reset or an offset change
///   and then only on every 10th (30th while moving).
///
/// Moves take real time (`moveSeconds`), and replies can be delayed (`replyDelay`).
public final class SimulatedPlotter: GRBLTransport, @unchecked Sendable {
    public enum HomingOutcome: Sendable { case succeeds, findsNoSwitch, switchDoesNotRelease }

    private enum State { case idle, run, jog, hold, homing, alarm }

    /// A line that answers only once the queued moves have finished.
    private enum Sync {
        case pause
        case dwell(Double)
        case programEnd
        case workOffset(x: Double?, y: Double?, z: Double?)
        /// `G10 L2 P1`: the offset itself, not the position it makes.
        case setWorkOffset(x: Double?, y: Double?, z: Double?)
    }

    private let lock = NSLock()
    private var outbox: [(due: Date, data: Data)] = []
    private var rx: [String] = []
    private var state: State = .idle
    private var motionEnds = Date.distantPast
    private var heldRemaining: TimeInterval = 0
    private var holdSettles = Date.distantPast
    private var sync: Sync?
    private var syncReadyAt: Date?
    private var pausedByProgram = false
    private var critical = false
    private var owedReplies = 0
    private var absolute = true
    private var feedSet = false
    /// The modal motion: true while it is `G1`, false for `G0`.
    private var drawing = false
    private var position = SIMD3<Double>(0, 0, 0)
    private var offset = SIMD3<Double>(0, 0, 0)
    private var wcoCounter = 0
    private var _lines: [String] = []
    private var _settings: [String: Double] = SimulatedPlotter.defaultSettings
    private var _physicalX = 0.0
    private var _homeSoughtPositiveX: Bool?
    private var _homingBeganDuringMove = false
    private var _lineSentBeforeEarlierReply = false
    private var _homingCycles = 0
    private var _alarmCount = 0
    private var _realtime: [UInt8] = []
    private var _moveSeconds = 0.25
    private var _homingSeconds = 0.3
    private var _holdSeconds = 0.05
    private var _replyDelay = 0.0
    private var _homingOutcome = HomingOutcome.succeeds
    private var _homingForcesOrigin = false
    private var _forgets: Set<String> = []
    private var _refuses: Set<String> = []
    private var _limitPins = ""
    public var isOpen = false
    private var linkDown = false
    private var _plannerBlocks: Int?

    /// How the plotter's moves take their time.
    public enum Timing: Sendable {
        /// Every move takes `moveSeconds` and the head is at its end at once. For tests
        /// and rehearsals, which want a plotter that is quick and the same every run.
        case fixed
        /// A move takes its distance over its speed, the head travels along it, and the
        /// sheet records the ink. For using Penlift without a plotter.
        case realistic
    }

    /// One planned move, in machine millimetres and the plotter's own clock.
    private struct Segment {
        var from: SIMD3<Double>
        var to: SIMD3<Double>
        var start: Date
        var end: Date
    }

    private var _timing = Timing.fixed
    /// Planned moves not yet finished, oldest first. Empty in fixed timing.
    private var segments: [Segment] = []
    /// When each unread line arrived, beside `rx`.
    private var rxArrival: [Date] = []
    private var lastReadAt = Date.distantPast
    /// Nothing is read as if it had been read before this: a hold, a pause, a homing
    /// cycle or a reset ended then.
    private var notBefore = Date.distantPast
    /// When the line now being executed was read.
    private var execTime = Date.distantPast
    /// When a feed hold stopped the head, until the cycle start.
    private var heldAt: Date?
    private var feed = 0.0
    // The plotter's own clock: it runs `_speed` times as fast as the wall clock.
    private var clockBase = Date()
    private var clockAnchor = Date()
    private var _speed = 1.0
    /// The machine height at which the pen's tip meets the paper. Nil with no pen fitted.
    private var _paperZ: Double?
    /// Finished ink, in work millimetres on the plotter's own axes.
    private var sheet: [[SIMD2<Double>]] = []
    /// The last stroke on the sheet can still be added to: the pen has not lifted.
    private var strokeOpen = false
    private var _inkRevision = 0

    private static let defaultSettings: [String: Double] = [
        "$3": 0, "$10": 1, "$20": 0, "$21": 0, "$22": 1, "$23": 0, "$27": 1,
        "$100": 80, "$101": 80, "$130": 390, "$131": 200, "$132": 50,
    ]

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
    /// How long a feed hold takes to bring a running move to rest (`Hold:1`).
    public var holdSeconds: Double {
        get { locked { _holdSeconds } }
        set { locked { _holdSeconds = newValue } }
    }
    public var replyDelay: Double {
        get { locked { _replyDelay } }
        set { locked { _replyDelay = newValue } }
    }
    public var homingOutcome: HomingOutcome {
        get { locked { _homingOutcome } }
        set { locked { _homingOutcome = newValue } }
    }
    /// The firmware was built with `HOMING_FORCE_SET_ORIGIN`: home is machine zero and
    /// `$I` lists option `Z`. Off, as in a stock build, home leaves a negative position.
    public var homingForcesOrigin: Bool {
        get { locked { _homingForcesOrigin } }
        set { locked { _homingForcesOrigin = newValue } }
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
    /// The letters of the `Pn:` field, for example "XY" while both end switches are pressed.
    public var limitPins: String {
        get { locked { _limitPins } }
        set { locked { _limitPins = newValue } }
    }

    public var lines: [String] { locked { _lines } }
    public var physicalX: Double { locked { _physicalX } }
    public var homeSoughtPositiveX: Bool? { locked { _homeSoughtPositiveX } }
    public var homingBeganDuringMove: Bool { locked { _homingBeganDuringMove } }
    public var lineSentBeforeEarlierReply: Bool { locked { _lineSentBeforeEarlierReply } }
    public var homingCycles: Int { locked { _homingCycles } }
    /// All alarms raised during the simulation, including those rotated out of the console.
    public var alarmCount: Int { locked { _alarmCount } }
    /// The realtime commands received, in order, without the status requests.
    public var realtimeCommands: [UInt8] { locked { _realtime } }
    /// Where the plotter holds the head, in its own machine coordinates.
    public var machinePosition: SIMD3<Double> { locked { position } }
    /// The work offset: machine position minus work position.
    public var workOffset: SIMD3<Double> { locked { offset } }
    /// Lines received but not yet read by the plotter, as while it is held.
    public var unreadLines: [String] { locked { rx } }

    public func setting(_ name: String) -> Double? { locked { _settings[name] } }
    public func set(_ name: String, _ value: Double) { locked { _settings[name] = value } }
    /// Sets the stored work offset (G54), as other software may have left it.
    public func setWorkOffset(_ value: SIMD3<Double>) { locked { offset = value; wcoCounter = 0 } }
    public func putInAlarm() {
        locked {
            // A head that was travelling stops where it is.
            settle(at: motionClock())
            heldAt = nil
            state = .alarm
        }
    }

    /// Holds the plotter as a feed hold would.
    public func hold() { locked { feedHold() } }

    /// An end switch was hit with hard limits on: `ALARM:1`, then silence until a reset.
    public func tripHardLimit() {
        locked {
            advance()
            say("ALARM:1")
            say("[MSG:Reset to continue]")
            enterCriticalAlarm()
        }
    }

    public func open(path: String, baudRate: Int) throws {
        locked {
            linkDown = false
            // Whatever the plotter said while nobody was listening is gone.
            outbox.removeAll()
            owedReplies = 0
        }
        isOpen = true
    }

    public func close() { isOpen = false }

    /// How many moves the plotter plans ahead. With that many waiting it reads no more
    /// lines, so their `ok` waits too, as GRBL's does with its planner full. Nil plans
    /// without limit, which answers a whole short job at once.
    public var plannerBlocks: Int? {
        get { locked { _plannerBlocks } }
        set { locked { _plannerBlocks = newValue } }
    }

    public var timing: Timing {
        get { locked { _timing } }
        set { locked { _timing = newValue } }
    }

    /// How many times faster than real time the plotter runs. Changing it mid-move leaves
    /// the head where it is.
    public var speed: Double {
        get { locked { _speed } }
        set {
            locked {
                clockBase = clock()
                clockAnchor = Date()
                _speed = min(max(newValue, 0.1), 64)
            }
        }
    }

    /// Lets that much of the plotter's own time pass at once.
    public func skip(_ seconds: TimeInterval) {
        locked {
            var left = seconds
            while left > 0 {
                let step = min(left, 0.02)
                clockBase = clockBase.addingTimeInterval(step)
                left -= step
                advance()
            }
        }
    }

    /// Where the head is now, in machine millimetres: part-way along a move while one runs.
    public var headPosition: SIMD3<Double> {
        locked {
            advance()
            return _timing == .realistic ? head(at: motionClock()) : position
        }
    }

    /// The machine height at which the pen's tip meets the paper. Nil with no pen fitted.
    public var paperZ: Double? {
        get { locked { _paperZ } }
        set { locked { _paperZ = newValue } }
    }

    /// The pen is fitted with its tip resting on the paper at the lift's present height.
    public func seatPen() {
        locked {
            advance()
            _paperZ = head(at: motionClock()).z
        }
    }

    /// The pen is taken out of the clamp.
    public func removePen() { locked { _paperZ = nil; strokeOpen = false } }

    /// What the pen has drawn, in work millimetres on the plotter's own axes, the stroke
    /// now being drawn included as far as it has got. Realistic timing only.
    public var ink: [[SIMD2<Double>]] {
        locked {
            advance()
            var result = sheet
            let now = motionClock()
            if let active = segments.first, now > active.start {
                let here = head(at: now)
                if touches(active.from, here), active.from.x != here.x || active.from.y != here.y {
                    let a = onSheet(active.from)
                    let b = onSheet(here)
                    if strokeOpen, result.last?.last == a {
                        result[result.count - 1].append(b)
                    } else {
                        result.append([a, b])
                    }
                }
            }
            return result
        }
    }

    /// Changes whenever finished ink is added or the sheet is changed.
    public var inkRevision: Int { locked { _inkRevision } }

    /// A blank sheet is put on the bed.
    public func loadFreshSheet() {
        locked {
            sheet.removeAll()
            strokeOpen = false
            _inkRevision += 1
        }
    }

    /// The link goes away. The plotter keeps what it has and goes on running it.
    public func dropLink() { locked { linkDown = true } }

    /// Switched off and on again: the position is gone, and with homing on it wakes locked.
    public func powerCycle() {
        locked {
            reset()
            outbox.removeAll()
            position = SIMD3(0, 0, 0)
            strokeOpen = false
            motionEnds = .distantPast
            state = (_settings["$22"] ?? 0) >= 1 ? .alarm : .idle
        }
    }

    /// Brings the plotter up to the present without talking to it.
    public func catchUp() { locked { advance() } }

    /// Standing still with nothing left to run.
    public var isAtRest: Bool { locked { state == .idle && rx.isEmpty && sync == nil } }

    public func write(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        advance()
        if linkDown { throw NetworkLinkError.closedByPeer }
        if data.count == 1, let byte = data.first {
            if byte != GRBLRealtime.status, byte < 0x20 || byte == GRBLRealtime.feedHold || byte == GRBLRealtime.cycleStart {
                _realtime.append(byte)
            }
            switch byte {
            case GRBLRealtime.softReset: reset(); return
            case GRBLRealtime.status: reportStatus(); return
            case GRBLRealtime.feedHold: feedHold(); return
            case GRBLRealtime.cycleStart: cycleStart(); advance(); return
            default: break
            }
        }
        guard let text = String(data: data, encoding: .utf8), text.hasSuffix("\n") else { return }
        let line = String(text.dropLast())
        _lines.append(line)
        if owedReplies > 0 { _lineSentBeforeEarlierReply = true }
        owedReplies += 1
        // A plotter in a limit alarm reads nothing until it is reset.
        guard !critical else { return }
        rx.append(line)
        rxArrival.append(clock())
        advance()
    }

    public func read(maxLength: Int, timeout: TimeInterval) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        advance()
        if linkDown { throw NetworkLinkError.closedByPeer }
        // Replies leave in the order they were queued, as many as are due.
        var data = Data()
        let now = Date()
        while let first = outbox.first, first.due <= now, data.count + first.data.count <= max(maxLength, first.data.count) {
            outbox.removeFirst()
            if first.data == Data("ok\n".utf8) || first.data.starts(with: Data("error:".utf8)) {
                owedReplies = max(0, owedReplies - 1)
            }
            data.append(first.data)
            if data.count >= maxLength { break }
        }
        return data
    }

    // MARK: - Controller behaviour (lock held)

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    private func say(_ text: String, after delay: TimeInterval = 0) {
        if text.hasPrefix("ALARM:") { _alarmCount += 1 }
        outbox.append((Date().addingTimeInterval(_replyDelay + delay), Data((text + "\n").utf8)))
    }

    private var moving: Bool { state == .run || state == .jog || state == .homing }

    /// The plotter's own time.
    private func clock() -> Date {
        clockBase.addingTimeInterval(Date().timeIntervalSince(clockAnchor) * _speed)
    }

    /// The time the head's travel is measured at: it stands still while a hold lasts.
    private func motionClock() -> Date { heldAt ?? clock() }

    /// Where the head is at a moment of the plotter's time.
    private func head(at time: Date) -> SIMD3<Double> {
        for segment in segments {
            if time < segment.start { return segment.from }
            if time < segment.end {
                let span = segment.end.timeIntervalSince(segment.start)
                let part = span > 0 ? time.timeIntervalSince(segment.start) / span : 1
                return segment.from + (segment.to - segment.from) * part
            }
        }
        return position
    }

    private func touches(_ from: SIMD3<Double>, _ to: SIMD3<Double>) -> Bool {
        guard let paper = _paperZ else { return false }
        return from.z <= paper + 1e-6 && to.z <= paper + 1e-6
    }

    private func onSheet(_ machine: SIMD3<Double>) -> SIMD2<Double> {
        SIMD2(machine.x - offset.x, machine.y - offset.y)
    }

    /// Puts the ink of one finished piece of travel on the sheet.
    private func lay(_ from: SIMD3<Double>, _ to: SIMD3<Double>) {
        guard touches(from, to) else {
            strokeOpen = false
            return
        }
        // The pen pressing harder or easing off without moving: the stroke goes on.
        guard from.x != to.x || from.y != to.y else { return }
        let a = onSheet(from)
        let b = onSheet(to)
        if strokeOpen, sheet.last?.last == a {
            sheet[sheet.count - 1].append(b)
        } else {
            sheet.append([a, b])
        }
        strokeOpen = true
        _inkRevision += 1
    }

    /// Takes the moves that have finished off the plan and inks them.
    private func harvest(upTo time: Date) {
        while let first = segments.first, first.end <= time {
            lay(first.from, first.to)
            segments.removeFirst()
        }
    }

    /// The head stops where it is: the rest of the plan is dropped.
    private func settle(at time: Date) {
        guard _timing == .realistic else { return }
        harvest(upTo: time)
        if let active = segments.first {
            let here = head(at: time)
            lay(active.from, here)
            position = here
        }
        segments.removeAll()
    }

    /// Brings the plotter up to the present: ends finished moves, then reads lines for
    /// as long as nothing makes it wait.
    private func advance() {
        while true {
            let now = clock()
            if moving, now >= motionEnds {
                if state == .homing {
                    finishHoming()
                    notBefore = now
                } else {
                    state = .idle
                }
                continue
            }
            if let waiting = sync, state == .idle {
                if case .dwell(let seconds) = waiting, syncReadyAt == nil {
                    syncReadyAt = now.addingTimeInterval(seconds)
                }
                if let ready = syncReadyAt, now < ready { break }
                sync = nil
                syncReadyAt = nil
                finish(waiting)
                notBefore = now
                continue
            }
            guard sync == nil, !critical, state != .hold, state != .homing, !rx.isEmpty else { break }
            if _timing == .realistic {
                // A line is read when it arrived or when the planner had room for it,
                // whichever came later, even if nobody was talking to the plotter then:
                // how often a client polls must not change how fast the plotter runs.
                var readAt = max(rxArrival.first ?? now, lastReadAt, notBefore)
                if let blocks = _plannerBlocks, segments.count >= blocks {
                    let roomAt = segments[segments.count - blocks].end
                    if roomAt > now { break }
                    readAt = max(readAt, roomAt)
                }
                execTime = min(readAt, now)
                lastReadAt = execTime
            } else if let blocks = _plannerBlocks, state == .run,
                      motionEnds.timeIntervalSince(now) > (Double(blocks) - 0.5) * _moveSeconds {
                break
            }
            if !rxArrival.isEmpty { rxArrival.removeFirst() }
            execute(rx.removeFirst())
        }
        harvest(upTo: motionClock())
    }

    private func finish(_ waiting: Sync) {
        switch waiting {
        case .pause:
            // The program pause is a feed hold; its `ok` follows the cycle start.
            state = .hold
            holdSettles = clock()
            heldRemaining = 0
            pausedByProgram = true
        case .dwell:
            say("ok")
        case .programEnd:
            absolute = true
            drawing = true
            say("[MSG:Pgm End]")
            say("ok")
        case .workOffset(let x, let y, let z):
            if let x { offset.x = position.x - x }
            if let y { offset.y = position.y - y }
            if let z { offset.z = position.z - z }
            wcoCounter = 0
            say("ok")
        case .setWorkOffset(let x, let y, let z):
            if let x { offset.x = x }
            if let y { offset.y = y }
            if let z { offset.z = z }
            wcoCounter = 0
            say("ok")
        }
    }

    private func reportStatus() {
        // A real controller sends no reports while it homes, or in a limit alarm.
        guard state != .homing, !critical else { return }
        let word: String
        switch state {
        case .idle: word = "Idle"
        case .run: word = "Run"
        case .jog: word = "Jog"
        case .hold: word = clock() >= holdSettles ? "Hold:0" : "Hold:1"
        case .alarm: word = "Alarm"
        case .homing: word = "Home"
        }
        let reported = _timing == .realistic ? head(at: motionClock()) : position
        var report = "<\(word)|MPos:\(triple(reported))|FS:0,0"
        if !_limitPins.isEmpty { report += "|Pn:\(_limitPins)" }
        if wcoCounter > 0 {
            wcoCounter -= 1
        } else {
            wcoCounter = (state == .idle || state == .alarm) ? 9 : 29
            report += "|WCO:\(triple(offset))"
        }
        say(report + ">")
    }

    private func triple(_ v: SIMD3<Double>) -> String {
        String(format: "%.3f,%.3f,%.3f", v.x, v.y, v.z)
    }

    private func feedHold() {
        switch state {
        case .run:
            let now = clock()
            heldRemaining = max(0, motionEnds.timeIntervalSince(now))
            state = .hold
            holdSettles = now.addingTimeInterval(_holdSeconds)
            if _timing == .realistic { heldAt = now }
        case .jog:
            // A hold cancels a jog: the rest of it is dropped and the plotter goes idle.
            settle(at: clock())
            motionEnds = min(motionEnds, clock().addingTimeInterval(_holdSeconds))
        case .idle:
            heldRemaining = 0
            state = .hold
            holdSettles = clock()
        case .hold, .homing, .alarm:
            break
        }
    }

    private func cycleStart() {
        let now = clock()
        guard state == .hold, now >= holdSettles else { return }
        if pausedByProgram {
            pausedByProgram = false
            say("ok")
        }
        // The plan picks up where the hold stopped it.
        if let heldAt {
            let waited = now.timeIntervalSince(heldAt)
            for index in segments.indices {
                segments[index].start = segments[index].start.addingTimeInterval(waited)
                segments[index].end = segments[index].end.addingTimeInterval(waited)
            }
            self.heldAt = nil
        }
        notBefore = now
        if heldRemaining > 0 {
            state = .run
            motionEnds = now.addingTimeInterval(heldRemaining)
            heldRemaining = 0
        } else {
            state = .idle
        }
    }

    private func enterCriticalAlarm() {
        settle(at: motionClock())
        heldAt = nil
        state = .alarm
        critical = true
        rx.removeAll(); rxArrival.removeAll()
        sync = nil
        syncReadyAt = nil
    }

    private func reset() {
        let wasHoming = state == .homing
        let inMotion = state == .run || state == .jog
            || (state == .hold && clock() < holdSettles)
        settle(at: motionClock())
        heldAt = nil
        notBefore = clock()
        // Whatever was queued or unread, including a pending homing result, is gone.
        outbox.removeAll()
        rx.removeAll(); rxArrival.removeAll()
        owedReplies = 0
        sync = nil
        syncReadyAt = nil
        pausedByProgram = false
        critical = false
        heldRemaining = 0
        absolute = true
        feedSet = false
        drawing = false
        wcoCounter = 0
        if wasHoming {
            say("ALARM:6")
            say("ok")
            state = .alarm
        } else if inMotion {
            say("ALARM:3")
            state = .alarm
        } else if state != .alarm {
            state = .idle
        }
        say("Grbl 1.1h ['$' for help]")
        if state == .alarm { say("[MSG:'$H'|'$X' to unlock]") }
    }

    private func execute(_ raw: String) {
        let line = raw.uppercased().filter { $0 > " " }
        if line.isEmpty {
            say("ok")
        } else if line.hasPrefix("$") {
            systemCommand(line)
        } else if state == .alarm || state == .jog {
            say("error:9")
        } else {
            gcode(line)
        }
    }

    private var idleOrAlarm: Bool { state == .idle || state == .alarm }

    private func systemCommand(_ line: String) {
        if line.hasPrefix("$J=") {
            guard state == .idle || state == .jog else { say("error:8"); return }
            jog(String(line.dropFirst(3)))
        } else if line == "$$" {
            guard state != .run, state != .hold else { say("error:8"); return }
            for key in _settings.keys.sorted(by: { Int($0.dropFirst())! < Int($1.dropFirst())! }) {
                say("\(key)=" + String(format: "%.3f", _settings[key]!))
            }
            say("ok")
        } else if line == "$X" {
            if state == .alarm {
                state = .idle
                say("[MSG:Caution: Unlocked]")
            }
            say("ok")
        } else if line == "$H" {
            // The state is checked before the setting, as in `system_execute_line`.
            if moving { _homingBeganDuringMove = true }
            guard idleOrAlarm else { say("error:8"); return }
            guard (_settings["$22"] ?? 0) >= 1 else { say("error:5"); return }
            home()
        } else if line == "$#" {
            guard idleOrAlarm else { say("error:8"); return }
            let g54 = String(format: "%.3f,%.3f,%.3f", offset.x, offset.y, offset.z)
            say("[G54:\(g54)]")
            for name in ["G55", "G56", "G57", "G58", "G59", "G28", "G30", "G92"] {
                say("[\(name):0.000,0.000,0.000]")
            }
            say("[TLO:0.000]")
            say("[PRB:0.000,0.000,0.000:0]")
            say("ok")
        } else if line == "$I" {
            guard idleOrAlarm else { say("error:8"); return }
            say("[VER:1.1h.20190825:]")
            say("[OPT:V\(_homingForcesOrigin ? "Z" : ""),15,128]")
            say("ok")
        } else if line == "$RST=*" || line == "$RST=$" {
            guard idleOrAlarm else { say("error:8"); return }
            _settings = Self.defaultSettings
            _settings["$22"] = 0
            say("[MSG:Restoring defaults]")
            say("ok")
            let held = outbox
            reset()
            outbox = held + outbox
        } else if let eq = line.firstIndex(of: "="), Int(line[line.index(after: line.startIndex)..<eq]) != nil {
            guard idleOrAlarm else { say("error:8"); return }
            let name = String(line[..<eq])
            guard !_refuses.contains(name), let value = Double(line[line.index(after: eq)...]) else {
                say("error:3")
                return
            }
            guard value >= 0 else { say("error:4"); return }
            if name == "$20", value >= 1, (_settings["$22"] ?? 0) < 1 { say("error:10"); return }
            if !_forgets.contains(name) {
                _settings[name] = value
                // Soft limits cannot stay on without homing.
                if name == "$22", value < 1 { _settings["$20"] = 0 }
            }
            say("ok")
        } else {
            say("error:3")
        }
    }

    private func words(_ text: String) -> [(letter: Character, value: Double)]? {
        var result: [(Character, Double)] = []
        var index = text.startIndex
        while index < text.endIndex {
            let letter = text[index]
            guard letter.isLetter else { return nil }
            index = text.index(after: index)
            let start = index
            while index < text.endIndex, text[index].isNumber || "+-.".contains(text[index]) {
                index = text.index(after: index)
            }
            guard let value = Double(text[start..<index]) else { return nil }
            result.append((letter, value))
        }
        return result
    }

    private func jog(_ body: String) {
        guard let parsed = words(body) else { say("error:2"); return }
        var relative = false
        // `G53`: the axis words are machine positions, whatever the distance mode.
        var machineCoordinates = false
        var delta = SIMD3<Double>(0, 0, 0)
        var hasFeed = false
        var jogFeed = 0.0
        for word in parsed {
            switch word.letter {
            case "G":
                if word.value == 91 { relative = true }
                else if word.value == 90 { relative = false }
                else if word.value == 53 { machineCoordinates = true }
                else if word.value != 21, word.value != 20 { say("error:16"); return }
            case "X": delta.x = word.value
            case "Y": delta.y = word.value
            case "Z": delta.z = word.value
            case "F":
                hasFeed = true
                jogFeed = word.value
            default: say("error:16"); return
            }
        }
        guard hasFeed else { say("error:22"); return }
        var target = position + delta
        if !relative || machineCoordinates {
            let origin = machineCoordinates ? SIMD3<Double>(0, 0, 0) : offset
            target = position
            for word in parsed {
                switch word.letter {
                case "X": target.x = word.value + origin.x
                case "Y": target.y = word.value + origin.y
                case "Z": target.z = word.value + origin.z
                default: break
                }
            }
        }
        if (_settings["$20"] ?? 0) >= 1, outsideTravel(target) { say("error:15"); return }
        plan(to: target, as: .jog, feed: jogFeed)
        say("ok")
    }

    private func gcode(_ line: String) {
        guard let parsed = words(line) else { say("error:1"); return }
        var x: Double?
        var y: Double?
        var z: Double?
        var pending: Sync?
        var l: Double?
        var p: Double?
        var isOffset = false
        for word in parsed {
            switch word.letter {
            case "G":
                switch word.value {
                case 0: drawing = false
                case 1: drawing = true
                case 4: pending = .dwell(0)
                case 10: isOffset = true
                case 90: absolute = true
                case 91: absolute = false
                case 17, 20, 21, 54, 94: break
                default: say("error:20"); return
                }
            case "M":
                switch word.value {
                case 0: pending = .pause
                case 2, 30: pending = .programEnd
                case 3, 4, 5, 8, 9: break
                default: say("error:20"); return
                }
            case "X": x = word.value
            case "Y": y = word.value
            case "Z": z = word.value
            case "F":
                feedSet = true
                feed = word.value
            case "L": l = word.value
            case "P": p = word.value
            case "S", "N", "T": break
            default: say("error:20"); return
            }
        }
        if isOffset {
            guard l == 20 || l == 2, p == 1 else { say("error:20"); return }
            sync = l == 20 ? .workOffset(x: x, y: y, z: z) : .setWorkOffset(x: x, y: y, z: z)
            return
        }
        if case .dwell = pending {
            sync = .dwell(p ?? 0)
            return
        }
        // A motion word without an axis word only sets the mode: nothing moves, and the
        // travel is not checked (`gc_execute_line`, `axis_command`).
        if x != nil || y != nil || z != nil {
            if drawing, !feedSet {
                say("error:22")
                return
            }
            var machine = position
            if let x { machine.x = absolute ? x + offset.x : position.x + x }
            if let y { machine.y = absolute ? y + offset.y : position.y + y }
            if let z { machine.z = absolute ? z + offset.z : position.z + z }
            if (_settings["$20"] ?? 0) >= 1, outsideTravel(machine) {
                say("ALARM:2")
                say("[MSG:Reset to continue]")
                enterCriticalAlarm()
                return
            }
            plan(to: machine, as: .run)
        }
        if let pending {
            sync = pending
            return
        }
        say("ok")
    }

    /// GRBL's own soft-limit rule (`system_check_travel_limits`).
    private func outsideTravel(_ target: SIMD3<Double>) -> Bool {
        let homing = Int(_settings["$23"] ?? 0)
        let travel: [Double] = [_settings["$130"] ?? 0, _settings["$131"] ?? 0, _settings["$132"] ?? 0]
        for axis in 0..<3 {
            let value = target[axis]
            if _homingForcesOrigin, homing & (1 << axis) != 0 {
                if value < 0 || value > travel[axis] { return true }
            } else if value > 0 || value < -travel[axis] {
                return true
            }
        }
        return false
    }

    private func plan(to target: SIMD3<Double>, as kind: State, feed jogFeed: Double? = nil) {
        // A move that goes nowhere is dropped, as the planner drops it.
        guard target != position else { return }
        let inverted = Int(_settings["$3"] ?? 0) & 1 != 0
        let dx = target.x - position.x
        _physicalX += inverted ? -dx : dx
        if _timing == .realistic {
            // The move takes its length over its speed: the feed it was given, or for a
            // travel move the fastest its axes allow (`$110`–`$112`), which caps a feed too.
            let delta = target - position
            let distance = (delta * delta).sum().squareRoot()
            var limit = Double.infinity
            for axis in 0..<3 where delta[axis] != 0 {
                limit = min(limit, (_settings["$11\(axis)"] ?? 5000) * distance / abs(delta[axis]))
            }
            let wanted = jogFeed ?? (drawing ? feed : .infinity)
            let rate = max(1, min(wanted, limit))
            let start = max(execTime, motionEnds)
            let end = start.addingTimeInterval(distance / rate * 60)
            segments.append(Segment(from: position, to: target, start: start, end: end))
            position = target
            motionEnds = end
            state = kind
            return
        }
        position = target
        let start = moving ? max(clock(), motionEnds) : clock()
        motionEnds = start.addingTimeInterval(_moveSeconds)
        state = kind
    }

    /// Where a finished homing cycle leaves an axis.
    private func homeCoordinate(_ axis: Int) -> Double {
        if _homingForcesOrigin { return 0 }
        let pulloff = _settings["$27"] ?? 0
        let travel: [Double] = [_settings["$130"] ?? 0, _settings["$131"] ?? 0]
        return Int(_settings["$23"] ?? 0) & (1 << axis) != 0 ? -travel[axis] + pulloff : -pulloff
    }

    private func home() {
        _homingCycles += 1
        // `$23` bit set: seek the negative end. `$3` bit set: the motor turns the other way.
        let seeksNegative = Int(_settings["$23"] ?? 0) & 1 != 0
        let inverted = Int(_settings["$3"] ?? 0) & 1 != 0
        _homeSoughtPositiveX = seeksNegative == inverted
        state = .homing
        var seconds = _homingSeconds
        if _timing == .realistic {
            // The seek to the switches at `$25`, then a second for backing off and
            // finding them again slowly.
            let furthest = max(abs(position.x - homeCoordinate(0)), abs(position.y - homeCoordinate(1)))
            seconds = furthest / max(1, _settings["$25"] ?? 2000) * 60 + 1
        }
        motionEnds = clock().addingTimeInterval(seconds)
    }

    private func finishHoming() {
        switch _homingOutcome {
        case .succeeds:
            let homing = Int(_settings["$23"] ?? 0)
            let pulloff = _settings["$27"] ?? 0
            let travel: [Double] = [_settings["$130"] ?? 0, _settings["$131"] ?? 0]
            // X and Y only: this plotter has no Z switch.
            for axis in 0..<2 {
                if _homingForcesOrigin {
                    position[axis] = 0
                } else if homing & (1 << axis) != 0 {
                    position[axis] = -travel[axis] + pulloff
                } else {
                    position[axis] = -pulloff
                }
            }
            state = .idle
            say("ok")
        case .findsNoSwitch, .switchDoesNotRelease:
            state = .alarm
            if case .switchDoesNotRelease = _homingOutcome {
                if _limitPins.isEmpty { _limitPins = "X" }
                say("ALARM:8")
            } else {
                say("ALARM:9")
            }
            say("ok")
            say("Grbl 1.1h ['$' for help]")
            say("[MSG:'$H'|'$X' to unlock]")
            rx.removeAll(); rxArrival.removeAll()
        }
    }
}
