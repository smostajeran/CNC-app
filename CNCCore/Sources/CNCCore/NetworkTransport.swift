import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Where a plotter can be reached over the network: a serial bridge that passes the
/// controller's bytes through a TCP port unchanged.
public struct PlotterEndpoint: Equatable, Sendable {
    public static let scheme = "tcp://"
    /// Most serial bridges listen on the telnet port.
    public static let defaultPort = 23

    public var host: String
    public var port: Int

    public init(host: String, port: Int = PlotterEndpoint.defaultPort) {
        self.host = host
        self.port = port
    }

    /// Accepts `tcp://host:port`, `host:port`, `host`, and bracketed IPv6 such as `[fe80::1]:23`.
    public init?(_ text: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.lowercased().hasPrefix(Self.scheme) {
            rest = String(rest.dropFirst(Self.scheme.count))
        }
        while rest.hasSuffix("/") { rest.removeLast() }
        guard !rest.isEmpty else { return nil }

        var host = rest
        var port = Self.defaultPort
        if rest.hasPrefix("[") {
            guard let close = rest.firstIndex(of: "]") else { return nil }
            host = String(rest[rest.index(after: rest.startIndex)..<close])
            let tail = rest[rest.index(after: close)...]
            if !tail.isEmpty {
                guard tail.hasPrefix(":"), let parsed = Int(tail.dropFirst()) else { return nil }
                port = parsed
            }
        } else if rest.filter({ $0 == ":" }).count == 1, let colon = rest.firstIndex(of: ":") {
            host = String(rest[..<colon])
            guard let parsed = Int(rest[rest.index(after: colon)...]) else { return nil }
            port = parsed
        }

        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:%"))
        guard !host.isEmpty,
              host.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              (1...65_535).contains(port) else { return nil }
        self.host = host
        self.port = port
    }

    /// The address in the form the transport opens.
    public var path: String {
        host.contains(":") ? "\(Self.scheme)[\(host)]:\(port)" : "\(Self.scheme)\(host):\(port)"
    }

    /// The address as a person would type it.
    public var label: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    public static func isEndpoint(_ path: String) -> Bool {
        path.lowercased().hasPrefix(scheme)
    }
}

public enum NetworkLinkError: Error, LocalizedError, Equatable {
    case invalidAddress(String)
    case hostNotFound(String)
    case connectFailed(String, String)
    case timedOut(String)
    case closedByPeer
    case writeFailed(String)
    case readFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress(let text):
            return "“\(text)” is not a network address. Use a host name or IP address, with an optional port."
        case .hostNotFound(let host):
            return "Could not find \(host) on the network."
        case .connectFailed(let endpoint, let reason):
            return "Could not connect to \(endpoint): \(reason)."
        case .timedOut(let endpoint):
            return "\(endpoint) did not answer. Check that this device is on the same network as the plotter's bridge."
        case .closedByPeer:
            return "The network link to the plotter closed."
        case .writeFailed(let reason):
            return "Could not send to the plotter: \(reason)."
        case .readFailed(let reason):
            return "Could not read from the plotter: \(reason)."
        }
    }
}

/// A raw TCP link to a serial bridge. It carries the same bytes a USB serial port would;
/// like USB, an open link says nothing about whether the motors have power.
public final class TCPTransport: @unchecked Sendable {
    private var fd: Int32 = -1
    public private(set) var endpoint: PlotterEndpoint?
    public var connectTimeout: TimeInterval
    public var writeTimeout: TimeInterval = 3

    public var isOpen: Bool { fd >= 0 }

    public init(connectTimeout: TimeInterval = 5) {
        self.connectTimeout = connectTimeout
    }

    deinit {
        close()
    }

    /// `baudRate` is the bridge's business; it is accepted so this matches a serial port.
    public func open(path: String, baudRate: Int = 115_200) throws {
        if isOpen { close() }
        guard let endpoint = PlotterEndpoint(path) else {
            throw NetworkLinkError.invalidAddress(path)
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = Sys.streamSocket
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(endpoint.host, String(endpoint.port), &hints, &results) == 0, results != nil else {
            throw NetworkLinkError.hostNotFound(endpoint.host)
        }
        defer { freeaddrinfo(results) }

        var failure = NetworkLinkError.connectFailed(endpoint.label, "no usable address")
        var cursor = results
        while let info = cursor {
            cursor = info.pointee.ai_next
            let handle = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard handle >= 0 else { continue }
            do {
                try Self.connect(handle, to: info, timeout: connectTimeout, label: endpoint.label)
                Self.configure(handle)
                self.fd = handle
                self.endpoint = endpoint
                return
            } catch let error as NetworkLinkError {
                failure = error
                _ = Sys.close(handle)
            }
        }
        throw failure
    }

    public func close() {
        guard fd >= 0 else { return }
        _ = Sys.close(fd)
        fd = -1
    }

    public func write(_ data: Data) throws {
        guard fd >= 0 else { throw SerialPortError.notOpen }
        let deadline = Date().addingTimeInterval(writeTimeout)
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = send(fd, base.advanced(by: sent), data.count - sent, Sys.sendFlags)
                if n >= 0 {
                    sent += n
                    continue
                }
                let code = errno
                if code == EINTR { continue }
                if code == EAGAIN || code == EWOULDBLOCK {
                    guard Date() < deadline else {
                        throw NetworkLinkError.writeFailed("the bridge stopped accepting data")
                    }
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&pfd, 1, 50)
                    continue
                }
                close()
                if code == EPIPE || code == ECONNRESET {
                    throw NetworkLinkError.closedByPeer
                }
                throw NetworkLinkError.writeFailed(Sys.describe(code))
            }
        }
    }

    /// Read available bytes. If none, wait up to `timeout` seconds.
    public func read(maxLength: Int = 4096, timeout: TimeInterval = 0.05) throws -> Data {
        guard fd >= 0 else { throw SerialPortError.notOpen }

        if timeout > 0 {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, Int32(timeout * 1000))
            if ready < 0 {
                if errno == EINTR { return Data() }
                throw NetworkLinkError.readFailed(Sys.describe(errno))
            }
            if ready == 0 { return Data() }
        }

        var buffer = [UInt8](repeating: 0, count: maxLength)
        let n = recv(fd, &buffer, maxLength, 0)
        if n > 0 { return Data(buffer.prefix(n)) }
        if n == 0 {
            // An orderly close from the bridge. A serial port has no equivalent.
            close()
            throw NetworkLinkError.closedByPeer
        }
        let code = errno
        if code == EINTR || code == EAGAIN || code == EWOULDBLOCK { return Data() }
        close()
        if code == ECONNRESET || code == EPIPE || code == ETIMEDOUT {
            throw NetworkLinkError.closedByPeer
        }
        throw NetworkLinkError.readFailed(Sys.describe(code))
    }

    private static func connect(
        _ handle: Int32,
        to info: UnsafeMutablePointer<addrinfo>,
        timeout: TimeInterval,
        label: String
    ) throws {
        let flags = fcntl(handle, F_GETFL)
        _ = fcntl(handle, F_SETFL, flags | O_NONBLOCK)

        if Sys.connect(handle, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 { return }
        guard errno == EINPROGRESS else {
            throw NetworkLinkError.connectFailed(label, Sys.describe(errno))
        }

        var pfd = pollfd(fd: handle, events: Int16(POLLOUT), revents: 0)
        var ready: Int32
        repeat {
            ready = poll(&pfd, 1, Int32(timeout * 1000))
        } while ready < 0 && errno == EINTR
        if ready == 0 { throw NetworkLinkError.timedOut(label) }
        if ready < 0 { throw NetworkLinkError.connectFailed(label, Sys.describe(errno)) }

        var code: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(handle, SOL_SOCKET, SO_ERROR, &code, &length) == 0 else {
            throw NetworkLinkError.connectFailed(label, Sys.describe(errno))
        }
        if code == ETIMEDOUT { throw NetworkLinkError.timedOut(label) }
        if code != 0 { throw NetworkLinkError.connectFailed(label, Sys.describe(code)) }
    }

    private static func configure(_ handle: Int32) {
        var on: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        // Hold, resume and reset are single bytes; they must not wait behind buffered G-code.
        _ = setsockopt(handle, Int32(IPPROTO_TCP), Sys.tcpNoDelay, &on, size)
        _ = setsockopt(handle, SOL_SOCKET, SO_KEEPALIVE, &on, size)
        #if canImport(Darwin)
        // Writing to a link the bridge has closed must fail, not kill the app.
        _ = setsockopt(handle, SOL_SOCKET, SO_NOSIGPIPE, &on, size)
        #endif
    }
}

extension TCPTransport: GRBLTransport {}

/// Opens a serial device or a network bridge, depending on the address it is given.
public final class LinkTransport: GRBLTransport, @unchecked Sendable {
    private let serial: GRBLTransport
    private let network: GRBLTransport
    /// The plotter that is no plotter, for using Penlift without one. Nil where none is offered.
    private let simulated: GRBLTransport?
    private var active: GRBLTransport?

    public init(
        serial: GRBLTransport = SerialPort(),
        network: GRBLTransport = TCPTransport(),
        simulated: GRBLTransport? = nil
    ) {
        self.serial = serial
        self.network = network
        self.simulated = simulated
    }

    public var isOpen: Bool { active?.isOpen ?? false }

    public func open(path: String, baudRate: Int) throws {
        close()
        let transport: GRBLTransport
        if SimulatedLink.isSimulated(path) {
            guard let simulated else { throw SerialPortError.notOpen }
            transport = simulated
        } else {
            transport = PlotterEndpoint.isEndpoint(path) ? network : serial
        }
        try transport.open(path: path, baudRate: baudRate)
        active = transport
    }

    public func close() {
        active?.close()
        active = nil
    }

    public func write(_ data: Data) throws {
        guard let active else { throw SerialPortError.notOpen }
        try active.write(data)
    }

    public func read(maxLength: Int, timeout: TimeInterval) throws -> Data {
        guard let active else { throw SerialPortError.notOpen }
        return try active.read(maxLength: maxLength, timeout: timeout)
    }
}

/// POSIX calls whose names or constants differ between Darwin and Glibc, or that the
/// transport's own method names would otherwise shadow.
private enum Sys {
    /// `TCP_NODELAY` is 1 on both platforms; Glibc does not always export the name.
    static let tcpNoDelay: Int32 = 1

    static var streamSocket: Int32 {
        #if canImport(Darwin)
        return SOCK_STREAM
        #else
        return Int32(SOCK_STREAM.rawValue)
        #endif
    }

    static var sendFlags: Int32 {
        #if canImport(Darwin)
        return 0
        #else
        return Int32(MSG_NOSIGNAL)
        #endif
    }

    static func close(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        return Darwin.close(fd)
        #else
        return Glibc.close(fd)
        #endif
    }

    static func connect(_ fd: Int32, _ address: UnsafePointer<sockaddr>!, _ length: socklen_t) -> Int32 {
        #if canImport(Darwin)
        return Darwin.connect(fd, address, length)
        #else
        return Glibc.connect(fd, address, length)
        #endif
    }

    static func describe(_ code: Int32) -> String {
        String(cString: strerror(code))
    }
}
