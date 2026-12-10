import XCTest
@testable import CNCCore

/// A stand-in for a GRBL 1.1 controller that keeps the rules a real one keeps:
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
final class FakeGRBL: GRBLTransport {
    enum Motion { case none, jog, run, homing }
    enum HomingOutcome { case succeeds, findsNoSwitch }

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
    var isOpen = false

    var moveSeconds = 0.25
    var homingSeconds = 0.3
    var replyDelay = 0.0
    var homingOutcome = HomingOutcome.succeeds
    /// Settings the controller answers `ok` to but does not store.
    var forgets: Set<String> = []
    /// Settings the controller refuses with `error:3`.
    var refuses: Set<String> = []

    var lines: [String] { lock.lock(); defer { lock.unlock() }; return _lines }
    var physicalX: Double { lock.lock(); defer { lock.unlock() }; return _physicalX }
    var homeSoughtPositiveX: Bool? { lock.lock(); defer { lock.unlock() }; return _homeSoughtPositiveX }
    var homingBeganDuringMove: Bool { lock.lock(); defer { lock.unlock() }; return _homingBeganDuringMove }
    var lineSentBeforeEarlierReply: Bool { lock.lock(); defer { lock.unlock() }; return _lineSentBeforeEarlierReply }
    var homingCycles: Int { lock.lock(); defer { lock.unlock() }; return _homingCycles }

    func setting(_ name: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return _settings[name]
    }

    func set(_ name: String, _ value: Double) {
        lock.lock(); _settings[name] = value; lock.unlock()
    }

    func putInAlarm() {
        lock.lock(); alarm = true; lock.unlock()
    }

    func hold() {
        lock.lock(); held = true; lock.unlock()
    }

    func open(path: String, baudRate: Int) throws { isOpen = true }
    func close() { isOpen = false }

    func write(_ data: Data) throws {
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

    func read(maxLength: Int, timeout: TimeInterval) throws -> Data {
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
        outbox.append((Date().addingTimeInterval(replyDelay + delay), Data((text + "\n").utf8)))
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
            motionEnds = Date().addingTimeInterval(moveSeconds)
            say("ok")
        } else if line.hasPrefix("$"), let eq = line.firstIndex(of: "=") {
            guard !moving, !held else { say("error:8"); return }
            let name = String(line[..<eq])
            guard !refuses.contains(name), let value = Double(line[line.index(after: eq)...]) else {
                say("error:3")
                return
            }
            if !forgets.contains(name) { _settings[name] = value }
            say("ok")
        } else if line.hasPrefix("G10") {
            guard !alarm else { say("error:9"); return }
            say("ok")
        } else {
            guard !alarm else { say("error:9"); return }
            motion = .run
            motionEnds = Date().addingTimeInterval(moveSeconds)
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
        motionEnds = Date().addingTimeInterval(homingSeconds)
        switch homingOutcome {
        case .succeeds:
            alarm = false
            say("ok", after: homingSeconds)
        case .findsNoSwitch:
            alarm = true
            say("ALARM:9", after: homingSeconds)
            say("ok", after: homingSeconds)
            say("Grbl 1.1h ['$' for help]", after: homingSeconds)
            say("[MSG:'$H'|'$X' to unlock]", after: homingSeconds)
        }
    }

    private func word(_ letter: Character, in line: String) -> Double? {
        for token in line.split(separator: " ") where token.first == letter {
            return Double(token.dropFirst())
        }
        return nil
    }
}

final class CalibrationCommandTests: XCTestCase {
    private func connect(_ grbl: FakeGRBL) throws -> GRBLClient {
        let client = GRBLClient(transport: grbl)
        // A bridge-style address skips the two-second wait for a USB bootloader.
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        return client
    }

    private func settingWrites(_ grbl: FakeGRBL, _ name: String) -> [String] {
        grbl.lines.filter { $0.hasPrefix("\(name)=") }
    }

    // MARK: Reversing an axis

    /// The reported fault: "X reversed — flip" tapped while the test jog is still moving.
    /// A controller refuses the setting then; the flip has to wait and then take.
    func testReversingAnAxisRightAfterAJogWaitsForTheHeadToStop() throws {
        let grbl = FakeGRBL()
        let client = try connect(grbl)
        defer { client.disconnect() }
        var refused: [String] = []
        client.onCommandRejected = { _, reply in refused.append(reply) }

        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        let change = try client.setDirectionInverted(axisBit: 0)

        XCTAssertTrue(change.changed)
        XCTAssertEqual(grbl.setting("$3"), 1, "the plotter itself must hold the new direction")
        XCTAssertEqual(change.settings["$3"], 1)
        XCTAssertFalse(client.consoleLines.contains("error:8"), "the setting must not be sent while moving")
        XCTAssertTrue(refused.isEmpty)
    }

    func testAJogAfterTheFlipMovesTheOtherWay() throws {
        let grbl = FakeGRBL()
        grbl.moveSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        XCTAssertEqual(grbl.physicalX, 5)
        _ = try client.setDirectionInverted(axisBit: 0)
        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        XCTAssertEqual(grbl.physicalX, 0, "the same jog now moves the head the other way")
    }

    func testReversingOneAxisLeavesTheOthersAsThePlotterHasThem() throws {
        let grbl = FakeGRBL()
        // Y and the pen lift are reversed on the plotter; the app's memory plays no part.
        grbl.set("$3", 6)
        grbl.set("$23", 3)
        let client = try connect(grbl)
        defer { client.disconnect() }

        let change = try client.setDirectionInverted(axisBit: 0)
        XCTAssertEqual(grbl.setting("$3"), 7)
        XCTAssertEqual(grbl.setting("$23"), 2)
        XCTAssertTrue(change.homingDirectionFollowed)

        _ = try client.setDirectionInverted(axisBit: 1)
        XCTAssertEqual(grbl.setting("$3"), 5)
        XCTAssertEqual(grbl.setting("$23"), 0)
    }

    func testHomeStillSeeksTheSameEndAfterAnAxisIsReversed() throws {
        let grbl = FakeGRBL()
        grbl.moveSeconds = 0.05
        grbl.homingSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.homeXY(machine: .ta4)
        let before = try XCTUnwrap(grbl.homeSoughtPositiveX)
        _ = try client.setDirectionInverted(axisBit: 0)
        try client.homeXY(machine: .ta4)
        XCTAssertEqual(grbl.homeSoughtPositiveX, before, "the end switch has not moved, so Home must not change ends")
    }

    func testSettingADirectionThePlotterAlreadyHasWritesNothing() throws {
        let grbl = FakeGRBL()
        grbl.set("$3", 1)
        let client = try connect(grbl)
        defer { client.disconnect() }

        let change = try client.setDirectionInverted(axisBit: 0, inverted: true)
        XCTAssertFalse(change.changed)
        XCTAssertTrue(settingWrites(grbl, "$3").isEmpty)
        XCTAssertEqual(grbl.setting("$3"), 1)

        let back = try client.setDirectionInverted(axisBit: 0, inverted: false)
        XCTAssertTrue(back.changed)
        XCTAssertEqual(grbl.setting("$3"), 0)
    }

    func testADirectionThePlotterDoesNotKeepIsReportedAndPutBack() throws {
        let grbl = FakeGRBL()
        grbl.forgets = ["$23"]
        let client = try connect(grbl)
        defer { client.disconnect() }

        XCTAssertThrowsError(try client.setDirectionInverted(axisBit: 0)) { error in
            guard case GRBLClientError.notApplied = error else {
                return XCTFail("expected notApplied, got \(error)")
            }
        }
        XCTAssertEqual(grbl.setting("$3"), 0, "a half-made change must be undone")
        XCTAssertEqual(settingWrites(grbl, "$3").count, 2)
    }

    func testARefusedHomeDirectionPutsTheAxisDirectionBack() throws {
        let grbl = FakeGRBL()
        grbl.refuses = ["$23"]
        let client = try connect(grbl)
        defer { client.disconnect() }

        XCTAssertThrowsError(try client.setDirectionInverted(axisBit: 1)) { error in
            XCTAssertEqual((error as? GRBLClientError)?.code, 3)
        }
        XCTAssertEqual(grbl.setting("$3"), 0)
        XCTAssertEqual(grbl.setting("$23"), 0)
    }

    func testReversingAnAxisWhilePausedIsRefusedWithAReason() throws {
        let grbl = FakeGRBL()
        let client = try connect(grbl)
        defer { client.disconnect() }
        grbl.hold()

        XCTAssertThrowsError(try client.setDirectionInverted(axisBit: 0)) { error in
            guard case GRBLClientError.notReady = error else {
                return XCTFail("expected notReady, got \(error)")
            }
        }
        XCTAssertTrue(grbl.lines.isEmpty, "nothing is sent to a plotter that would refuse it")
    }

    func testAMoveThatOutlastsTheWaitIsReportedNotSentAnyway() throws {
        let grbl = FakeGRBL()
        grbl.moveSeconds = 3
        let client = try connect(grbl)
        defer { client.disconnect() }
        client.standstillTimeout = 0.4

        try client.jog(dx: 200, dy: 0, feed: 2_000, machine: .ta4)
        XCTAssertThrowsError(try client.setSetting("$22", value: 1)) { error in
            guard case GRBLClientError.notReady = error else {
                return XCTFail("expected notReady, got \(error)")
            }
        }
        XCTAssertTrue(settingWrites(grbl, "$22").isEmpty)
    }

    func testFlipHomingDirectionChangesOnlyThatAxis() throws {
        let grbl = FakeGRBL()
        grbl.set("$23", 2)
        let client = try connect(grbl)
        defer { client.disconnect() }

        let settings = try client.flipHomingDirection(axisBit: 0)
        XCTAssertEqual(settings["$23"], 3)
        XCTAssertEqual(grbl.setting("$3"), 0, "the drawing direction is not touched")
    }

    // MARK: Replies

    func testASettingDoesNotTakeAnEarlierCommandsOkAsItsOwn() throws {
        let grbl = FakeGRBL()
        grbl.replyDelay = 0.12
        grbl.moveSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.penUp(.ta4)
        try client.setSetting("$22", value: 1)
        XCTAssertFalse(
            grbl.lineSentBeforeEarlierReply,
            "the setting must wait for the reply still owed to the pen move"
        )
        XCTAssertEqual(grbl.setting("$22"), 1)
    }

    func testARefusedMoveIsReportedWithTheLineItAnswers() throws {
        let grbl = FakeGRBL()
        let client = try connect(grbl)
        defer { client.disconnect() }
        grbl.putInAlarm()

        let reported = expectation(description: "refusal reported")
        var refusal: (sent: String?, reply: String)?
        client.onCommandRejected = { sent, reply in
            refusal = (sent, reply)
            reported.fulfill()
        }
        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        wait(for: [reported], timeout: 2)
        XCTAssertEqual(refusal?.reply, "error:9")
        XCTAssertEqual(refusal?.sent?.hasPrefix("$J="), true)
    }

    func testWriteSettingsReturnsWhatThePlotterReadsBack() throws {
        let grbl = FakeGRBL()
        let client = try connect(grbl)
        defer { client.disconnect() }

        let settings = try client.writeSettings([(key: "$130", value: 195), (key: "$131", value: 285), (key: "$20", value: 1)])
        XCTAssertEqual(settings["$130"], 195)
        XCTAssertEqual(settings["$131"], 285)
        XCTAssertEqual(settings["$20"], 1)

        grbl.forgets = ["$20"]
        XCTAssertThrowsError(try client.writeSettings([(key: "$20", value: 0)])) { error in
            guard case GRBLClientError.notApplied = error else {
                return XCTFail("expected notApplied, got \(error)")
            }
        }
    }

    func testSettingsCanBeChangedWhileLocked() throws {
        let grbl = FakeGRBL()
        let client = try connect(grbl)
        defer { client.disconnect() }
        grbl.putInAlarm()

        _ = try client.setDirectionInverted(axisBit: 0)
        XCTAssertEqual(grbl.setting("$3"), 1)
    }

    func testOtherLinesAreRefusedWhileACommandAwaitsItsReply() throws {
        let grbl = FakeGRBL()
        // Longer than a second command is prepared to wait for its turn.
        grbl.homingSeconds = 3
        grbl.moveSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }

        let homed = expectation(description: "homed")
        DispatchQueue.global().async {
            try? client.homeXY(machine: .ta4)
            homed.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertThrowsError(try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)) { error in
            guard case GRBLClientError.busy = error else {
                return XCTFail("expected busy, got \(error)")
            }
        }
        XCTAssertThrowsError(try client.setSetting("$22", value: 1)) { error in
            guard case GRBLClientError.busy = error else {
                return XCTFail("expected busy, got \(error)")
            }
        }
        wait(for: [homed], timeout: 8)
        XCTAssertNoThrow(try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4))
    }

    // MARK: Homing

    func testHomingReturnsOnlyWhenTheCycleEndsAndLiftsThePenFirst() throws {
        let grbl = FakeGRBL()
        grbl.homingSeconds = 0.4
        let client = try connect(grbl)
        defer { client.disconnect() }

        let started = Date()
        try client.homeXY(machine: .ta4)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.4)
        XCTAssertEqual(grbl.homingCycles, 1)
        XCTAssertFalse(
            grbl.homingBeganDuringMove,
            "the pen lift must finish before $H, which clears queued moves"
        )
        let lift = try XCTUnwrap(grbl.lines.firstIndex { $0.hasPrefix("G90 G0 Z") })
        let home = try XCTUnwrap(grbl.lines.firstIndex(of: "$H"))
        XCTAssertLessThan(lift, home)
    }

    func testHomingAfterAJogWaitsForTheJogToEnd() throws {
        let grbl = FakeGRBL()
        grbl.homingSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.jog(dx: 20, dy: 0, feed: 2_000, machine: .ta4)
        try client.homeXY(machine: .ta4)
        XCTAssertFalse(grbl.homingBeganDuringMove)
        XCTAssertEqual(grbl.homingCycles, 1)
    }

    func testHomingSwitchedOffIsReportedAsSuch() throws {
        let grbl = FakeGRBL()
        grbl.set("$22", 0)
        grbl.moveSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }

        XCTAssertThrowsError(try client.homeXY(machine: .ta4)) { error in
            XCTAssertEqual((error as? GRBLClientError)?.code, 5)
            XCTAssertTrue(error.localizedDescription.contains("$22"))
        }
    }

    func testHomingThatFindsNoSwitchFails() throws {
        let grbl = FakeGRBL()
        grbl.homingOutcome = .findsNoSwitch
        grbl.moveSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }

        XCTAssertThrowsError(try client.homeXY(machine: .ta4)) { error in
            guard case GRBLClientError.alarm = error else {
                return XCTFail("expected alarm, got \(error)")
            }
            XCTAssertEqual((error as? GRBLClientError)?.code, 9)
        }
    }

    func testHomingWhileLockedSkipsThePenLiftAThePlotterWouldRefuse() throws {
        let grbl = FakeGRBL()
        grbl.homingSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }
        grbl.putInAlarm()

        try client.homeXY(machine: .ta4)
        XCTAssertEqual(grbl.lines, ["$H"])
    }

    func testEmergencyStopDuringHomingEndsItAndSendsNothingMore() throws {
        let grbl = FakeGRBL()
        grbl.homingSeconds = 8
        grbl.moveSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }

        DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) {
            try? client.halt()
        }
        let started = Date()
        XCTAssertThrowsError(try client.homeXY(machine: .ta4)) { error in
            XCTAssertEqual((error as? GRBLClientError)?.code, 6, "got \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 4, "the stop must end the wait at once")
        let sent = grbl.lines.count
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(grbl.lines.count, sent)
        XCTAssertEqual(grbl.homingCycles, 1)
    }

    func testEmergencyStopBeforeHomingBeginsMeansHomeIsNeverSent() throws {
        let grbl = FakeGRBL()
        grbl.moveSeconds = 2
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.jog(dx: 100, dy: 0, feed: 2_000, machine: .ta4)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            try? client.halt()
        }
        XCTAssertThrowsError(try client.homeXY(machine: .ta4)) { error in
            guard case GRBLClientError.interrupted = error else {
                return XCTFail("expected interrupted, got \(error)")
            }
        }
        XCTAssertFalse(grbl.lines.contains("$H"), "a stop must not be followed by new motion")
        XCTAssertEqual(grbl.homingCycles, 0)
    }

    // MARK: Under load

    func testFlipsHoldUpWhileStatusIsRequestedFromAnotherThread() throws {
        let grbl = FakeGRBL()
        grbl.moveSeconds = 0.02
        let client = try connect(grbl)
        defer { client.disconnect() }

        let stop = NSLock()
        var running = true
        let poller = DispatchQueue(label: "status-poller")
        poller.async {
            while true {
                stop.lock(); let go = running; stop.unlock()
                guard go else { return }
                try? client.requestStatus()
                Thread.sleep(forTimeInterval: 0.003)
            }
        }
        defer {
            stop.lock(); running = false; stop.unlock()
            poller.sync {}
        }

        var expected = 0
        for round in 0..<10 {
            try client.jog(dx: 1, dy: 0, feed: 2_000, machine: .ta4)
            let bit = round % 2
            _ = try client.setDirectionInverted(axisBit: bit)
            expected ^= 1 << bit
            XCTAssertEqual(grbl.setting("$3"), Double(expected), "round \(round)")
        }
    }
}

final class GRBLCodesTests: XCTestCase {
    func testActivityIsReadFromTheStateWord() {
        XCTAssertEqual(GRBLStatus(state: "Idle").activity, .idle)
        XCTAssertEqual(GRBLStatus(state: "Jog").activity, .moving)
        XCTAssertEqual(GRBLStatus(state: "Run").activity, .moving)
        XCTAssertEqual(GRBLStatus(state: "Home").activity, .moving)
        XCTAssertEqual(GRBLStatus(state: "Hold:0").activity, .held)
        XCTAssertEqual(GRBLStatus(state: "Alarm").activity, .alarm)
        XCTAssertEqual(GRBLStatus(state: "Door:1").activity, .other)
        XCTAssertEqual(GRBLStatus().activity, .other)
    }

    func testRepliesAreExplained() {
        XCTAssertEqual(GRBLCodes.number(in: "error:8"), 8)
        XCTAssertEqual(GRBLCodes.number(in: "ALARM:9"), 9)
        XCTAssertNil(GRBLCodes.number(in: "ok"))
        XCTAssertTrue(GRBLCodes.describe("error:8").contains("standing still"))
        XCTAssertTrue(GRBLCodes.describe("error:8").hasSuffix("(error:8)"))
        XCTAssertTrue(GRBLCodes.describe("ALARM:9").contains("end switch"))
        XCTAssertEqual(GRBLCodes.describe("ok"), "ok")
    }

    func testARefusalReadsAsASentence() {
        let error = GRBLClientError.rejected(command: "$3=1.000", reply: "error:8")
        XCTAssertEqual(
            error.localizedDescription,
            "The plotter refused “$3=1.000”. The plotter only accepts this while it is standing still. (error:8)"
        )
        XCTAssertEqual(error.code, 8)
    }
}
