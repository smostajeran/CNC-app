import Foundation

enum ClaudeAccountError: Error, Equatable {
    /// Anthropic's sign-in tool is not on this device.
    case noTool
    /// Nobody is signed in, or the sign-in has run out.
    case signedOut
    case cancelled
    /// The sign-in was started and did not finish.
    case failed
}

/// A Claude Console sign-in on this device, as a second way to pay for drawings
/// besides an API key. The sign-in itself is kept by Anthropic's own tool; the app
/// asks it for a short-lived token each time it sends a request, and stores nothing.
protocol ClaudeAccount {
    /// Whether the sign-in tool is installed.
    func hasTool() async -> Bool
    /// A token for one request. It is held in memory only while the request is sent.
    func token() async throws -> String
    /// Opens the browser to sign in, and returns once the person has approved it.
    func signIn() async throws
    /// Stops a sign-in that is waiting for the browser.
    func cancelSignIn()
}

enum ClaudeAccounts {
    /// The sign-in this device offers, if it offers one.
    static var device: ClaudeAccount? {
        #if os(macOS)
        return AntAccount()
        #else
        return nil
        #endif
    }

    /// How to get Anthropic's sign-in tool, for the person to run in Terminal.
    static let installCommand = "brew install anthropics/tap/ant"
}

#if os(macOS)
/// The sign-in kept by `ant`, Anthropic's command-line tool. `ant auth login` signs in
/// through the browser, and `ant auth print-credentials --access-token` hands back a
/// token, renewing it when it has run out. The app never reads the tool's own files.
final class AntAccount: ClaudeAccount, @unchecked Sendable {
    private struct Output {
        var status: Int32
        var text: String
        var errors: String
    }

    private let lock = NSLock()
    private var login: Process?
    private var cancelled = false

    /// Where the tool is installed by Homebrew, by Go, or by hand. An app does not
    /// inherit the shell's search path, so these are looked at directly.
    private static var places: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/ant", "/usr/local/bin/ant", "\(home)/go/bin/ant", "\(home)/.local/bin/ant"]
    }

    func hasTool() async -> Bool {
        await tool() != nil
    }

    func token() async throws -> String {
        guard let path = await tool() else { throw ClaudeAccountError.noTool }
        guard let output = await run(path, ["auth", "print-credentials", "--access-token"], limit: 60),
              output.status == 0 else { throw ClaudeAccountError.signedOut }
        let token = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A token is one unbroken word. Anything else is a message, not a credential.
        guard token.count >= 16, !token.hasPrefix("{"),
              token.unicodeScalars.allSatisfy({ $0.isASCII && !CharacterSet.whitespacesAndNewlines.contains($0) })
        else { throw ClaudeAccountError.signedOut }
        return token
    }

    func signIn() async throws {
        guard let path = await tool() else { throw ClaudeAccountError.noTool }
        lock.withLock { cancelled = false }
        // The tool gives up by itself after five minutes without an approval.
        let output = await run(path, ["auth", "login"], limit: 360, isLogin: true)
        if lock.withLock({ cancelled }) { throw ClaudeAccountError.cancelled }
        guard output?.status == 0 else { throw ClaudeAccountError.failed }
    }

    func cancelSignIn() {
        lock.withLock {
            cancelled = true
            if let login, login.isRunning { login.terminate() }
        }
    }

    /// The first `ant` that is Anthropic's. Apache Ant, a Java build tool, has the same
    /// name: asked for its sign-in status it complains about a missing build file.
    private func tool() async -> String? {
        for path in Self.places where FileManager.default.isExecutableFile(atPath: path) {
            guard let output = await run(path, ["auth", "status"], limit: 20) else { continue }
            let said = output.text + output.errors
            if output.status == 0, !said.contains("Buildfile"), !said.contains("build.xml") {
                return path
            }
        }
        return nil
    }

    private func run(_ path: String, _ arguments: [String], limit: TimeInterval, isLogin: Bool = false) async -> Output? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                // A key or token left in the environment would be used in place of the sign-in.
                var environment = ProcessInfo.processInfo.environment
                for name in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL"] {
                    environment[name] = nil
                }
                process.environment = environment
                let output = Pipe()
                let errors = Pipe()
                // Held open and never written to, so a login waits for the browser
                // instead of reading the end of its input as an empty answer.
                let input = Pipe()
                process.standardOutput = output
                process.standardError = errors
                process.standardInput = isLogin ? input : FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                if isLogin { self.lock.withLock { self.login = process } }
                let deadline = DispatchWorkItem {
                    if process.isRunning { process.terminate() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: deadline)
                var complaints = Data()
                let reading = DispatchGroup()
                reading.enter()
                DispatchQueue.global().async {
                    complaints = errors.fileHandleForReading.readDataToEndOfFile()
                    reading.leave()
                }
                let said = output.fileHandleForReading.readDataToEndOfFile()
                reading.wait()
                process.waitUntilExit()
                deadline.cancel()
                if isLogin { self.lock.withLock { self.login = nil } }
                withExtendedLifetime(input) {}
                continuation.resume(returning: Output(
                    status: process.terminationStatus,
                    text: String(decoding: said.prefix(16_000), as: UTF8.self),
                    errors: String(decoding: complaints.prefix(16_000), as: UTF8.self)
                ))
            }
        }
    }
}
#endif
