import XCTest
@testable import CNCCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class PlotterEndpointTests: XCTestCase {
    func testParsesTheFormsAPersonWouldType() {
        XCTAssertEqual(PlotterEndpoint("192.168.4.1"), PlotterEndpoint(host: "192.168.4.1", port: 23))
        XCTAssertEqual(PlotterEndpoint("192.168.4.1:8080"), PlotterEndpoint(host: "192.168.4.1", port: 8080))
        XCTAssertEqual(PlotterEndpoint("  plotter.local:2000 "), PlotterEndpoint(host: "plotter.local", port: 2000))
        XCTAssertEqual(PlotterEndpoint("tcp://plotter.local:23/"), PlotterEndpoint(host: "plotter.local", port: 23))
        XCTAssertEqual(PlotterEndpoint("TCP://10.0.0.7"), PlotterEndpoint(host: "10.0.0.7", port: 23))
    }

    func testParsesIPv6() {
        XCTAssertEqual(PlotterEndpoint("[fe80::1]:2000"), PlotterEndpoint(host: "fe80::1", port: 2000))
        XCTAssertEqual(PlotterEndpoint("fe80::1"), PlotterEndpoint(host: "fe80::1", port: 23))
        XCTAssertEqual(PlotterEndpoint(host: "fe80::1", port: 2000).path, "tcp://[fe80::1]:2000")
    }

    func testRejectsWhatCannotBeAnAddress() {
        XCTAssertNil(PlotterEndpoint(""))
        XCTAssertNil(PlotterEndpoint("   "))
        XCTAssertNil(PlotterEndpoint("tcp://"))
        XCTAssertNil(PlotterEndpoint("plotter.local:port"))
        XCTAssertNil(PlotterEndpoint("plotter.local:0"))
        XCTAssertNil(PlotterEndpoint("plotter.local:70000"))
        XCTAssertNil(PlotterEndpoint("my plotter"))
        XCTAssertNil(PlotterEndpoint("[fe80::1"))
        XCTAssertNil(PlotterEndpoint("/dev/cu.usbserial-1420"))
    }

    func testPathRoundTripsAndIsRecognised() {
        let endpoint = PlotterEndpoint(host: "192.168.4.1", port: 23)
        XCTAssertEqual(endpoint.path, "tcp://192.168.4.1:23")
        XCTAssertEqual(endpoint.label, "192.168.4.1:23")
        XCTAssertEqual(PlotterEndpoint(endpoint.path), endpoint)
        XCTAssertTrue(PlotterEndpoint.isEndpoint(endpoint.path))
        XCTAssertFalse(PlotterEndpoint.isEndpoint("/dev/cu.usbserial-1420"))
    }
}

final class TCPTransportTests: XCTestCase {
    func testCarriesBytesBothWays() throws {
        let bridge = try LoopbackBridge()
        defer { bridge.stop() }
        let transport = TCPTransport()
        try transport.open(path: bridge.path)
        defer { transport.close() }
        XCTAssertTrue(transport.isOpen)

        try transport.write(Data("G0 X10\n".utf8))
        XCTAssertEqual(try readText(from: transport, until: "ok\r\n"), "ok\r\n")
        XCTAssertEqual(bridge.received(), "G0 X10\n")

        try transport.write(Data([GRBLRealtime.status]))
        XCTAssertTrue(try readText(from: transport, until: ">\r\n").hasPrefix("<Idle|MPos:"))
    }

    func testReadWithNothingWaitingReturnsEmptyRatherThanFailing() throws {
        let bridge = try LoopbackBridge()
        defer { bridge.stop() }
        let transport = TCPTransport()
        try transport.open(path: bridge.path)
        defer { transport.close() }

        XCTAssertEqual(try transport.read(maxLength: 64, timeout: 0.05), Data())
        XCTAssertTrue(transport.isOpen)
    }

    func testBridgeClosingTheLinkIsAnErrorNotSilence() throws {
        let bridge = try LoopbackBridge()
        let transport = TCPTransport()
        try transport.open(path: bridge.path)
        try transport.write(Data("G0 X1\n".utf8))
        _ = try readText(from: transport, until: "ok\r\n")

        bridge.stop()

        var failure: Error?
        let deadline = Date().addingTimeInterval(3)
        while failure == nil && Date() < deadline {
            do { _ = try transport.read(maxLength: 64, timeout: 0.05) } catch { failure = error }
        }
        XCTAssertEqual(failure as? NetworkLinkError, .closedByPeer)
        XCTAssertFalse(transport.isOpen)
    }

    func testNothingListeningFailsToOpen() throws {
        let bridge = try LoopbackBridge()
        let path = bridge.path
        bridge.stop()

        let transport = TCPTransport(connectTimeout: 2)
        XCTAssertThrowsError(try transport.open(path: path)) { error in
            guard case NetworkLinkError.connectFailed = error else {
                return XCTFail("expected a refused connection, got \(error)")
            }
        }
        XCTAssertFalse(transport.isOpen)
    }

    func testRejectsAnAddressThatIsNotOne() {
        let transport = TCPTransport()
        XCTAssertThrowsError(try transport.open(path: "tcp://")) { error in
            XCTAssertEqual(error as? NetworkLinkError, .invalidAddress("tcp://"))
        }
    }

    func testWritingAfterCloseReportsNotOpen() throws {
        let transport = TCPTransport()
        XCTAssertThrowsError(try transport.write(Data([0x18]))) { error in
            XCTAssertEqual(error as? SerialPortError, .notOpen)
        }
    }

    private func readText(from transport: TCPTransport, until suffix: String) throws -> String {
        var text = ""
        let deadline = Date().addingTimeInterval(3)
        while !text.hasSuffix(suffix) && Date() < deadline {
            text += String(decoding: try transport.read(maxLength: 256, timeout: 0.05), as: UTF8.self)
        }
        return text
    }
}

final class LinkTransportTests: XCTestCase {
    func testNetworkAddressesGoToTheNetworkAndDevicePathsToSerial() throws {
        let serial = MockTransport()
        let network = MockTransport()
        let link = LinkTransport(serial: serial, network: network)

        try link.open(path: "tcp://192.168.4.1:23", baudRate: 115_200)
        XCTAssertTrue(network.isOpen)
        XCTAssertFalse(serial.isOpen)
        try link.write(Data("?".utf8))
        XCTAssertEqual(network.written.count, 1)
        XCTAssertTrue(serial.written.isEmpty)

        try link.open(path: "/dev/cu.usbserial-1420", baudRate: 115_200)
        XCTAssertFalse(network.isOpen, "the previous link must be closed before another opens")
        XCTAssertTrue(serial.isOpen)

        link.close()
        XCTAssertFalse(link.isOpen)
        XCTAssertThrowsError(try link.write(Data("?".utf8)))
    }
}

final class NetworkGRBLSessionTests: XCTestCase {
    func testClientReportsStatusOverTheNetworkAndFaultsWhenTheBridgeGoesAway() throws {
        let bridge = try LoopbackBridge()
        let client = GRBLClient(transport: LinkTransport())
        let states = Recorder<GRBLConnectionState>()
        let heard = expectation(description: "status over the network")
        heard.assertForOverFulfill = false
        client.onStatus = { status in
            if status.state == "Idle" { heard.fulfill() }
        }
        client.onConnectionChange = { states.append($0) }

        try client.connect(path: bridge.path)
        XCTAssertEqual(client.connectionState, .connected)
        try client.requestStatus()
        wait(for: [heard], timeout: 5)
        XCTAssertTrue(bridge.received().contains("\u{18}"), "connecting must soft-reset the controller")

        bridge.stop()

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if case .fault = client.connectionState { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard case .fault = client.connectionState else {
            return XCTFail("a closed bridge must fault the session, got \(client.connectionState)")
        }
        client.disconnect()
    }
}

private final class Recorder<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []

    func append(_ value: Value) {
        lock.lock(); defer { lock.unlock() }
        values.append(value)
    }
}

/// A serial bridge on the loopback interface with a GRBL-like controller behind it:
/// `?` gets a status report, every line gets `ok`.
final class LoopbackBridge: @unchecked Sendable {
    private let listener: Int32
    private let lock = NSLock()
    private var client: Int32 = -1
    private var stopped = false
    private var log = Data()
    let port: Int

    var path: String { "tcp://127.0.0.1:\(port)" }

    init() throws {
        #if canImport(Darwin)
        let type = SOCK_STREAM
        #else
        let type = Int32(SOCK_STREAM.rawValue)
        #endif
        signal(SIGPIPE, SIG_IGN)
        let handle = socket(AF_INET, type, 0)
        listener = handle
        guard handle >= 0 else { throw NetworkLinkError.connectFailed("loopback", "socket") }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(handle, $0, size) }
        }
        guard bound == 0, listen(handle, 1) == 0 else {
            throw NetworkLinkError.connectFailed("loopback", "bind")
        }

        var actual = sockaddr_in()
        var length = size
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(handle, $0, &length) }
        }
        port = Int(UInt16(bigEndian: actual.sin_port))

        let thread = Thread { [self] in serve() }
        thread.start()
    }

    func received() -> String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: log, as: UTF8.self)
    }

    func stop() {
        lock.lock()
        let wasStopped = stopped
        stopped = true
        let fd = client
        client = -1
        lock.unlock()
        guard !wasStopped else { return }
        if fd >= 0 {
            _ = shutdown(fd, 2)
            _ = close(fd)
        }
        _ = shutdown(listener, 2)
        _ = close(listener)
    }

    private func serve() {
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else { return }
        lock.lock()
        if stopped {
            lock.unlock()
            _ = close(fd)
            return
        }
        client = fd
        lock.unlock()

        var buffer = [UInt8](repeating: 0, count: 512)
        while true {
            let n = recv(fd, &buffer, buffer.count, 0)
            guard n > 0 else { return }
            lock.lock()
            log.append(contentsOf: buffer[0..<n])
            lock.unlock()
            var reply = ""
            for byte in buffer[0..<n] {
                switch byte {
                case GRBLRealtime.status:
                    reply += "<Idle|MPos:0.000,0.000,0.000|FS:0,0|WCO:0.000,0.000,0.000>\r\n"
                case UInt8(ascii: "\n"):
                    reply += "ok\r\n"
                case GRBLRealtime.softReset:
                    reply += "\r\nGrbl 1.1h ['$' for help]\r\n"
                default:
                    break
                }
            }
            guard !reply.isEmpty else { continue }
            let bytes = Array(reply.utf8)
            #if canImport(Darwin)
            _ = send(fd, bytes, bytes.count, 0)
            #else
            _ = send(fd, bytes, bytes.count, Int32(MSG_NOSIGNAL))
            #endif
        }
    }
}
