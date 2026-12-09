import Foundation

public enum GRBLClientError: Error, LocalizedError, Equatable {
    case unlockFailed(String)
    case commandTimeout(String)
    case settingRejected(String)

    public var errorDescription: String? {
        switch self {
        case .unlockFailed(let detail): return detail
        case .commandTimeout(let detail): return detail
        case .settingRejected(let detail): return detail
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

/// High-level GRBL session over a serial transport.
public final class GRBLClient: @unchecked Sendable {
    private let transport: GRBLTransport
    private let queue = DispatchQueue(label: "cnc.grbl.client")
    private var readBuffer = Data()
    private var pollTimer: DispatchSourceTimer?
    private var lineWaiters: [CheckedContinuation<String, Never>] = []

    public private(set) var connectionState: GRBLConnectionState = .disconnected
    public private(set) var lastStatus = GRBLStatus()
    public private(set) var consoleLines: [String] = []
    public var onConsole: ((String) -> Void)?
    public var onStatus: ((GRBLStatus) -> Void)?
    public var onConnectionChange: ((GRBLConnectionState) -> Void)?
    public var onLine: ((String) -> Void)?

    public init(transport: GRBLTransport = SerialPort()) {
        self.transport = transport
    }

    public func connect(path: String, baudRate: Int = 115_200) throws {
        setConnection(.connecting)
        do {
            try transport.open(path: path, baudRate: baudRate)
        } catch {
            setConnection(.fault(error.localizedDescription))
            throw error
        }

        // Opening a USB serial port resets the Nano; wait out its bootloader. A network
        // bridge keeps its own serial port open, so nothing resets.
        Thread.sleep(forTimeInterval: PlotterEndpoint.isEndpoint(path) ? 0.3 : 2.0)
        try softReset()
        Thread.sleep(forTimeInterval: 0.4)
        _ = try drain(timeout: 0.5)
        setConnection(.connected)
        startPolling()
    }

    public func disconnect() {
        stopPolling()
        transport.close()
        setConnection(.disconnected)
    }

    public func sendLine(_ line: String) throws {
        guard transport.isOpen else { throw SerialPortError.notOpen }
        let payload = line.hasSuffix("\n") ? line : line + "\n"
        appendConsole("> \(line)")
        guard let data = payload.data(using: .utf8) else { throw SerialPortError.writeFailed }
        try transport.write(data)
    }

    public func sendRealtime(_ byte: UInt8) throws {
        guard transport.isOpen else { throw SerialPortError.notOpen }
        try transport.write(Data([byte]))
    }

    public func softReset() throws {
        try sendRealtime(GRBLRealtime.softReset)
        appendConsole("> <soft-reset>")
    }

    public func feedHold() throws {
        try sendRealtime(GRBLRealtime.feedHold)
        appendConsole("> !")
    }

    public func cycleStart() throws {
        try sendRealtime(GRBLRealtime.cycleStart)
        appendConsole("> ~")
    }

    public func requestStatus() throws {
        try sendRealtime(GRBLRealtime.status)
    }

    /// Clear Alarm (`$X`).
    ///
    /// If the controller is already in Alarm (typical after E-Stop → ALARM:3), send `$X`
    /// first — another soft-reset only re-locks the machine. Soft-reset then `$X` is used
    /// when the buffer may be stuck and Alarm is not already reported.
    /// Polling is paused so drain/`ok` collection cannot race the status timer.
    public func unlock() throws {
        stopPolling()
        defer { startPolling() }

        let alreadyAlarm = lastStatus.state.localizedCaseInsensitiveContains("alarm")
        if alreadyAlarm {
            if try sendUnlockAndConfirm() { return }
        }

        try softReset()
        Thread.sleep(forTimeInterval: 0.4)
        _ = try drain(timeout: 0.35)
        guard try sendUnlockAndConfirm() else {
            throw GRBLClientError.unlockFailed(
                "Controller did not leave Alarm after $X. Check the connection and power, then try Unlock again."
            )
        }
    }

    /// Returns true when `$X` is accepted and a fresh status (if any) is not Alarm.
    private func sendUnlockAndConfirm() throws -> Bool {
        try sendLine("$X")
        let response = try collectUntilOk(timeout: 2.5, requireOk: true)
        let lower = response.lowercased()
        if lower.contains("error:") {
            throw GRBLClientError.unlockFailed("Unlock rejected: \(response)")
        }
        try requestStatus()
        Thread.sleep(forTimeInterval: 0.1)
        let drained = try drain(timeout: 0.25)
        if drained.contains("<") {
            return !lastStatus.state.localizedCaseInsensitiveContains("alarm")
        }
        // `$X` ok with no status report yet — treat as unlocked (E-Stop ALARM:3 case).
        if lastStatus.state.localizedCaseInsensitiveContains("alarm") {
            lastStatus = GRBLStatus(
                state: "Idle",
                mpos: lastStatus.mpos,
                wpos: lastStatus.wpos,
                wco: lastStatus.wco,
                sawMPos: lastStatus.sawMPos,
                sawWPos: lastStatus.sawWPos,
                sawWCO: lastStatus.sawWCO,
                pins: lastStatus.pins,
                raw: lastStatus.raw
            )
            onStatus?(lastStatus)
        }
        return true
    }

    /// Home X and Y against the machine end switches (GRBL `$H`).
    /// Lifts the pen first so the tip clears the bed while the gantry seeks the limits.
    public func homeXY(machine: MachineProfile) throws {
        try penUp(machine)
        try sendLine("$H")
        appendConsole("--- Homing X/Y ($H) — seeking end switches ---")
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
        var parts = ["$J=G91 G21"]
        if dx != 0 { parts.append("X\(fmt(dx))") }
        if dy != 0 { parts.append("Y\(fmt(dy))") }
        if dz != 0 { parts.append("Z\(fmt(dz))") }
        parts.append("F\(fmt(feed))")
        try sendLine(parts.joined(separator: " "))
        _ = machine
    }

    public func penUp(_ machine: MachineProfile) throws {
        try sendLine("G90 G0 Z\(fmt(machine.penUpZ))")
    }

    public func penDown(_ machine: MachineProfile) throws {
        try sendLine("G90 G1 Z\(fmt(machine.penDownZ)) F\(fmt(machine.drawFeed))")
    }

    /// Set current XY as work coordinate zero (G54 via G10 L20).
    /// Waits for `ok` and refreshes status so WPos/WCO are visible to the host.
    /// Fire-and-forget G10 left the UI on stale MPos and looked like “home never set”.
    public func setWorkZero() throws {
        stopPolling()
        defer { startPolling() }
        try sendLine("G10 L20 P1 X0 Y0")
        let response = try collectUntilOk(timeout: 2.0, requireOk: true)
        let lower = response.lowercased()
        if lower.contains("error:") {
            throw GRBLClientError.settingRejected("G10 L20 work zero rejected: \(response)")
        }
        try requestStatus()
        Thread.sleep(forTimeInterval: 0.1)
        _ = try drain(timeout: 0.25)
    }

    /// Pen up, then rapid to work origin.
    public func goToOrigin(machine: MachineProfile) throws {
        try penUp(machine)
        try sendLine("G90 G0 X0 Y0")
    }

    /// Write a GRBL `$` setting (e.g. `$100=80`) and wait for `ok`.
    /// Waiting is required so a lagged `ok` cannot be consumed as acknowledgement of a later job line.
    public func setSetting(_ key: String, value: Double) throws {
        stopPolling()
        defer { startPolling() }
        let name = key.hasPrefix("$") ? key : "$\(key)"
        try sendLine("\(name)=\(fmt(value))")
        let response = try collectUntilOk(timeout: 2.0, requireOk: true)
        let lower = response.lowercased()
        if lower.contains("error:") {
            throw GRBLClientError.settingRejected("\(name)=\(fmt(value)) rejected: \(response)")
        }
    }

    /// Soft max travel in mm (`$130` / `$131`).
    public func applyTravelLimits(x: Double, y: Double) throws {
        try setSetting("$130", value: x)
        try setSetting("$131", value: y)
    }

    /// Steps per mm (`$100` / `$101`).
    public func applyStepsPerMm(x: Double?, y: Double?) throws {
        if let x { try setSetting("$100", value: x) }
        if let y { try setSetting("$101", value: y) }
    }

    /// Write steps/mm, then read `$$` back and return the confirmed values.
    public func applyStepsPerMmWithReadback(x: Double?, y: Double?) throws -> (x: Double?, y: Double?) {
        stopPolling()
        defer { startPolling() }
        try applyStepsPerMm(x: x, y: y)
        Thread.sleep(forTimeInterval: 0.15)
        _ = try drain(timeout: 0.2)
        try sendLine("$$")
        let text = try collectUntilOk(timeout: 3.0)
        let settings = GRBLProbeResult.parseSettings(text)
        return (settings["$100"], settings["$101"])
    }

    /// Brief pen-down mark on paper, then lift (for calibration dots).
    public func markPoint(machine: MachineProfile, dwellSeconds: Double = 0.15) throws {
        try penDown(machine)
        Thread.sleep(forTimeInterval: dwellSeconds)
        try penUp(machine)
    }

    public func probe() throws -> GRBLProbeResult {
        stopPolling()
        defer { startPolling() }

        try softReset()
        Thread.sleep(forTimeInterval: 0.5)
        let banner = try drain(timeout: 0.8)

        try sendLine("$I")
        let build = try collectUntilOk(timeout: 2.0)

        try sendLine("$$")
        let settingsText = try collectUntilOk(timeout: 3.0)

        let result = GRBLProbeResult(
            buildInfo: build,
            settingsText: settingsText,
            settings: GRBLProbeResult.parseSettings(settingsText),
            banner: banner
        )
        appendConsole(result.buildInfo)
        appendConsole(result.settingsText)
        return result
    }

    /// Read `$$` only — no soft-reset. Safe during an open calibration wizard.
    public func readSettings() throws -> [String: Double] {
        stopPolling()
        defer { startPolling() }
        _ = try drain(timeout: 0.15)
        try sendLine("$$")
        let text = try collectUntilOk(timeout: 3.0)
        appendConsole(text)
        return GRBLProbeResult.parseSettings(text)
    }

    // MARK: - Internals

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
        do {
            let chunk = try transport.read(maxLength: 4096, timeout: 0.0)
            guard !chunk.isEmpty else { return }
            readBuffer.append(chunk)
            while let line = popLine() {
                handleIncoming(line)
            }
        } catch {
            setConnection(.fault(error.localizedDescription))
        }
    }

    private func popLine() -> String? {
        guard let idx = readBuffer.firstIndex(of: 0x0A) else { return nil }
        let slice = readBuffer.subdata(in: readBuffer.startIndex..<idx)
        let next = readBuffer.index(after: idx)
        readBuffer.removeSubrange(readBuffer.startIndex..<next)
        var line = String(data: slice, encoding: .utf8) ?? ""
        if line.hasSuffix("\r") { line.removeLast() }
        return line
    }

    private func handleIncoming(_ line: String) {
        appendConsole(line)
        onLine?(line)
        if let status = GRBLStatus.parse(line) {
            lastStatus = status
            onStatus?(status)
        }
    }

    private func drain(timeout: TimeInterval) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var chunks: [String] = []
        while Date() < deadline {
            let data = try transport.read(maxLength: 4096, timeout: 0.05)
            if !data.isEmpty {
                readBuffer.append(data)
                while let line = popLine() {
                    handleIncoming(line)
                    chunks.append(line)
                }
            }
        }
        return chunks.joined(separator: "\n")
    }

    private func collectUntilOk(timeout: TimeInterval, requireOk: Bool = false) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var lines: [String] = []
        while Date() < deadline {
            let data = try transport.read(maxLength: 4096, timeout: 0.05)
            if !data.isEmpty {
                readBuffer.append(data)
            }
            while let line = popLine() {
                handleIncoming(line)
                if line == "ok" {
                    return lines.joined(separator: "\n")
                }
                if line.hasPrefix("error:") || line.hasPrefix("ALARM") {
                    lines.append(line)
                    if requireOk {
                        return lines.joined(separator: "\n")
                    }
                } else {
                    lines.append(line)
                }
            }
        }
        if requireOk {
            throw GRBLClientError.commandTimeout("Timed out waiting for ok from controller.")
        }
        return lines.joined(separator: "\n")
    }

    private func setConnection(_ state: GRBLConnectionState) {
        connectionState = state
        onConnectionChange?(state)
    }

    private func appendConsole(_ line: String) {
        guard !line.isEmpty else { return }
        consoleLines.append(line)
        if consoleLines.count > 500 {
            consoleLines.removeFirst(consoleLines.count - 500)
        }
        onConsole?(line)
    }

    private func fmt(_ v: Double) -> String {
        String(format: "%.3f", v)
    }
}
