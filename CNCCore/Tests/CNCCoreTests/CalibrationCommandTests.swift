import XCTest
@testable import CNCCore

final class CalibrationCommandTests: XCTestCase {
    private func connect(_ grbl: SimulatedPlotter) throws -> GRBLClient {
        let client = GRBLClient(transport: grbl)
        // A bridge-style address skips the two-second wait for a USB bootloader.
        try client.connect(path: PlotterEndpoint.scheme + "fake:23", baudRate: 115_200)
        return client
    }

    private func settingWrites(_ grbl: SimulatedPlotter, _ name: String) -> [String] {
        grbl.lines.filter { $0.hasPrefix("\(name)=") }
    }

    // MARK: Reversing an axis

    /// The reported fault: "X reversed — flip" tapped while the test jog is still moving.
    /// A controller refuses the setting then; the flip has to wait and then take.
    func testReversingAnAxisRightAfterAJogWaitsForTheHeadToStop() throws {
        let grbl = SimulatedPlotter()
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

    func testReadingSettingsRightAfterAJogWaitsForTheHeadToStop() throws {
        let grbl = SimulatedPlotter()
        grbl.set("$3", 2)
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.jog(dx: 5, dy: 0, feed: 2_000, machine: .ta4)
        let settings = try client.readSettings()

        XCTAssertEqual(settings["$3"], 2)
        XCTAssertFalse(client.consoleLines.contains("error:8"), "settings must not be asked for while moving")
    }

    func testAJogAfterTheFlipMovesTheOtherWay() throws {
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
        // Y and the pen lift are reversed on the plotter; the app's memory plays no part.
        grbl.set("$3", 6)
        grbl.set("$23", 3)
        let client = try connect(grbl)
        defer { client.disconnect() }

        let change = try client.setDirectionInverted(axisBit: 0)
        // The simulator accepts decimals that the affected TA-4 firmware refuses.
        XCTAssertEqual(settingWrites(grbl, "$3"), ["$3=7"])
        XCTAssertEqual(settingWrites(grbl, "$23"), ["$23=2"])
        XCTAssertEqual(grbl.setting("$3"), 7)
        XCTAssertEqual(grbl.setting("$23"), 2)
        XCTAssertTrue(change.homingDirectionFollowed)

        _ = try client.setDirectionInverted(axisBit: 1)
        XCTAssertEqual(grbl.setting("$3"), 5)
        XCTAssertEqual(grbl.setting("$23"), 0)
    }

    func testHomeStillSeeksTheSameEndAfterAnAxisIsReversed() throws {
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
        grbl.set("$23", 2)
        let client = try connect(grbl)
        defer { client.disconnect() }

        let settings = try client.flipHomingDirection(axisBit: 0)
        XCTAssertEqual(settings["$23"], 3)
        XCTAssertEqual(grbl.setting("$3"), 0, "the drawing direction is not touched")
    }

    // MARK: Replies

    func testASettingDoesNotTakeAnEarlierCommandsOkAsItsOwn() throws {
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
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
        // GRBL takes a jog only while idle or jogging; in Alarm that is error:8, not 9.
        XCTAssertEqual(refusal?.reply, "error:8")
        XCTAssertEqual(refusal?.sent?.hasPrefix("$J="), true)
    }

    func testWriteSettingsReturnsWhatThePlotterReadsBack() throws {
        let grbl = SimulatedPlotter()
        let client = try connect(grbl)
        defer { client.disconnect() }

        let settings = try client.writeSettings([(key: "$130", value: 195.375), (key: "$131", value: 285), (key: "$20", value: 1)])
        XCTAssertEqual(settingWrites(grbl, "$130"), ["$130=195.375"])
        XCTAssertEqual(settings["$130"], 195.375)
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
        let grbl = SimulatedPlotter()
        let client = try connect(grbl)
        defer { client.disconnect() }
        grbl.putInAlarm()

        _ = try client.setDirectionInverted(axisBit: 0)
        XCTAssertEqual(grbl.setting("$3"), 1)
    }

    func testOtherLinesAreRefusedWhileACommandAwaitsItsReply() throws {
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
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
        let lift = try XCTUnwrap(grbl.lines.firstIndex { $0.hasPrefix("$J=G90 G21 Z") })
        let home = try XCTUnwrap(grbl.lines.firstIndex(of: "$H"))
        XCTAssertLessThan(lift, home)
    }

    func testHomingAfterAJogWaitsForTheJogToEnd() throws {
        let grbl = SimulatedPlotter()
        grbl.homingSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }

        try client.jog(dx: 20, dy: 0, feed: 2_000, machine: .ta4)
        try client.homeXY(machine: .ta4)
        XCTAssertFalse(grbl.homingBeganDuringMove)
        XCTAssertEqual(grbl.homingCycles, 1)
    }

    func testHomingSwitchedOffIsReportedAsSuch() throws {
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
        grbl.homingSeconds = 0.05
        let client = try connect(grbl)
        defer { client.disconnect() }
        grbl.putInAlarm()

        try client.homeXY(machine: .ta4)
        XCTAssertEqual(grbl.lines, ["$H"])
    }

    func testEmergencyStopDuringHomingEndsItAndSendsNothingMore() throws {
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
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
        let grbl = SimulatedPlotter()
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
        XCTAssertTrue(GRBLCodes.describe("error:8").contains("moving, paused, or locked"))
        XCTAssertTrue(GRBLCodes.describe("error:8").hasSuffix("(error:8)"))
        XCTAssertTrue(GRBLCodes.describe("ALARM:9").contains("end switch"))
        XCTAssertEqual(GRBLCodes.describe("ok"), "ok")
    }

    func testARefusalReadsAsASentence() {
        let error = GRBLClientError.rejected(command: "$3=1.000", reply: "error:8")
        XCTAssertEqual(
            error.localizedDescription,
            "The plotter refused “$3=1.000”. The plotter is not ready for this: it is moving, paused, or locked (Alarm). (error:8)"
        )
        XCTAssertEqual(error.code, 8)
    }
}
