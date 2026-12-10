import XCTest
@testable import CNCCore

final class MockTransport: GRBLTransport {
    private let lock = NSLock()
    private var _written: [Data] = []
    private var _readQueue: [Data] = []
    var isOpen = false

    var written: [Data] {
        get { lock.lock(); defer { lock.unlock() }; return _written }
        set { lock.lock(); _written = newValue; lock.unlock() }
    }

    var readQueue: [Data] {
        get { lock.lock(); defer { lock.unlock() }; return _readQueue }
        set { lock.lock(); _readQueue = newValue; lock.unlock() }
    }

    func open(path: String, baudRate: Int) throws {
        isOpen = true
    }

    func close() {
        isOpen = false
    }

    func write(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        _written.append(data)
        let text = String(data: data, encoding: .utf8) ?? ""
        if text.contains("$I") {
            _readQueue.append(Data("[VER:1.1f.20190825:].\nok\n".utf8))
        } else if text.contains("$$") {
            _readQueue.append(Data("$100=80.000\n$130=390.000\n$131=200.000\nok\n".utf8))
        } else if data == Data([GRBLRealtime.softReset]) {
            _readQueue.append(Data("Grbl 1.1f ['$' for help]\n".utf8))
        } else if data == Data([GRBLRealtime.status]) {
            _readQueue.append(Data("<Idle|MPos:0.000,0.000,0.000|WCO:0.000,0.000,0.000|FS:0,0>\n".utf8))
        } else if text.hasSuffix("\n") {
            _readQueue.append(Data("ok\n".utf8))
        }
    }

    func read(maxLength: Int, timeout: TimeInterval) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        if _readQueue.isEmpty { return Data() }
        return _readQueue.removeFirst()
    }
}

final class GRBLClientProbeTests: XCTestCase {
    func testProbeParsesMockBoard() throws {
        let transport = MockTransport()
        let client = GRBLClient(transport: transport)
        try client.connect(path: "/dev/mock", baudRate: 115_200)
        let result = try client.probe()
        XCTAssertTrue(result.buildInfo.contains("VER:1.1f") || result.settings["$130"] == 390)
        XCTAssertEqual(result.settings["$130"], 390)
        XCTAssertEqual(result.settings["$131"], 200)
        client.disconnect()
    }

    func testHomeXYLiftsPenThenSendsDollarH() throws {
        let transport = MockTransport()
        let client = GRBLClient(transport: transport)
        try client.connect(path: "/dev/mock", baudRate: 115_200)
        transport.written.removeAll()
        try client.homeXY(machine: .ta4)
        let lines = transport.written.compactMap { String(data: $0, encoding: .utf8) }
        XCTAssertTrue(lines.contains { $0.hasPrefix("$J=G90 G21 Z") }, "pen should lift before seeking switches")
        XCTAssertTrue(lines.contains { $0 == "$H\n" || $0.hasPrefix("$H") }, "GRBL homing cycle")
        client.disconnect()
    }

    func testJogDoesNotHostNegateWhenInvertFlagsSet() throws {
        let transport = MockTransport()
        let client = GRBLClient(transport: transport)
        try client.connect(path: "/dev/mock", baudRate: 115_200)
        var inverted = MachineProfile.ta4
        inverted.invertX = true
        inverted.invertY = true
        transport.written.removeAll()
        try client.jog(dx: 10, dy: 5, feed: 1000, machine: inverted)
        let lines = transport.written.compactMap { String(data: $0, encoding: .utf8) }
        let jog = lines.first { $0.contains("$J=") }
        XCTAssertEqual(jog, "$J=G91 G21 X10.000 Y5.000 F1000.000\n")
        XCTAssertFalse(jog?.contains("X-") == true, "host must not double-apply $3 invert")
        client.disconnect()
    }

    func testCoordinatorHomeXYBlockedWhenStreaming() throws {
        let transport = MockTransport()
        let client = GRBLClient(transport: transport)
        try client.connect(path: "/dev/mock", baudRate: 115_200)
        let coord = CommandCoordinator(client: client)
        try coord.beginStreaming()
        XCTAssertThrowsError(try coord.homeXY(machine: .ta4)) { err in
            XCTAssertEqual(err as? CommandCoordinatorError, .busy(.streaming))
        }
        coord.endStreaming()
        XCTAssertNoThrow(try coord.homeXY(machine: .ta4))
        client.disconnect()
    }

    func testUnlockSoftResetsThenSendsDollarX() throws {
        let transport = MockTransport()
        let client = GRBLClient(transport: transport)
        try client.connect(path: "/dev/mock", baudRate: 115_200)
        transport.written.removeAll()
        try client.unlock()
        XCTAssertTrue(transport.written.contains(Data([GRBLRealtime.softReset])), "unlock should soft-reset when not already Alarm")
        let lines = transport.written.compactMap { String(data: $0, encoding: .utf8) }
        XCTAssertTrue(lines.contains { $0 == "$X\n" || $0.hasPrefix("$X") }, "unlock should send $X")
        XCTAssertTrue(transport.written.contains(Data([GRBLRealtime.status])), "unlock should request status")
        client.disconnect()
    }

    func testUnlockWhenAlreadyAlarmSendsDollarXWithoutSoftReset() throws {
        let transport = MockTransport()
        let client = GRBLClient(transport: transport)
        try client.connect(path: "/dev/mock", baudRate: 115_200)
        // Simulate post E-Stop ALARM:3 status.
        transport.readQueue.append(Data("<Alarm|MPos:0.000,0.000,0.000|FS:0,0>\n".utf8))
        Thread.sleep(forTimeInterval: 0.15)
        transport.written.removeAll()
        try client.unlock()
        XCTAssertFalse(
            transport.written.contains(Data([GRBLRealtime.softReset])),
            "already-Alarm unlock must not soft-reset (that re-triggers ALARM:3)"
        )
        let lines = transport.written.compactMap { String(data: $0, encoding: .utf8) }
        XCTAssertTrue(lines.contains { $0 == "$X\n" || $0.hasPrefix("$X") })
        client.disconnect()
    }

    func testCoordinatorUnlockAllowedWhileStreamingAndClearsBusy() throws {
        let transport = MockTransport()
        let client = GRBLClient(transport: transport)
        try client.connect(path: "/dev/mock", baudRate: 115_200)
        let coord = CommandCoordinator(client: client)
        try coord.beginStreaming()
        XCTAssertEqual(coord.busyReason, .streaming)
        XCTAssertNoThrow(try coord.unlock())
        XCTAssertNil(coord.busyReason, "unlock must clear job ownership after controller reset")
        client.disconnect()
    }

    func testCoordinatorUnlockAllowedWhileProbing() throws {
        let transport = MockTransport()
        let client = GRBLClient(transport: transport)
        try client.connect(path: "/dev/mock", baudRate: 115_200)
        let coord = CommandCoordinator(client: client)
        try coord.beginProbing()
        XCTAssertNoThrow(try coord.unlock())
        XCTAssertNil(coord.busyReason)
        client.disconnect()
    }

    func testSetWorkZeroWaitsForOkAndRefreshesStatus() throws {
        let transport = MockTransport()
        let client = GRBLClient(transport: transport)
        try client.connect(path: "/dev/mock", baudRate: 115_200)
        // Stale offset so a successful G10 + status must clear WPos via WCO:0.
        transport.readQueue.append(Data("<Idle|MPos:40.000,10.000,0.000|WCO:40.000,10.000,0.000|FS:0,0>\n".utf8))
        Thread.sleep(forTimeInterval: 0.15)
        transport.written.removeAll()
        let status = try CommandCoordinator(client: client).setWorkZero()
        let lines = transport.written.compactMap { String(data: $0, encoding: .utf8) }
        XCTAssertTrue(lines.contains { $0.hasPrefix("G10 L20 P1 X0 Y0") })
        XCTAssertTrue(transport.written.contains(Data([GRBLRealtime.status])))
        XCTAssertTrue(status.hasReliableWorkOffset)
        // Mock status reply uses WCO:0 — work position should match machine.
        XCTAssertEqual(status.wpos.x, status.mpos.x, accuracy: 0.001)
        XCTAssertEqual(status.wpos.y, status.mpos.y, accuracy: 0.001)
        client.disconnect()
    }
}
