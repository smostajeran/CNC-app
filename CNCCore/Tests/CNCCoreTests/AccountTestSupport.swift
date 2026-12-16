import Foundation
import XCTest
@testable import CNCCore

/// One copy of the app, on one device, talking to a reference server.
struct AccountTestApp {
    let service: AccountService
    let store: MemoryCredentialStore
    let installation: MemoryInstallationIdentity
    let platform: DevicePlatform

    var descriptor: DeviceDescriptor {
        DeviceDescriptor(
            name: "\(platform.title) of the test", platform: platform, model: "Model1,1",
            osVersion: "27.2", appVersion: "1.3 (13)"
        )
    }
}

enum AccountTests {
    static let baseURL = URL(string: "https://accounts.example.test")!

    static func client(_ transport: AccountHTTPTransport) -> AccountAPIClient {
        AccountAPIClient(baseURL: baseURL, transport: transport, clientName: "PenliftTests/1.3")!
    }

    /// A fresh install on a device of this kind. Pass a store and an installation to
    /// stand for the same install launched again.
    static func app(
        on server: ReferenceAccountServer,
        platform: DevicePlatform = .mac,
        store: MemoryCredentialStore = MemoryCredentialStore(),
        installation: MemoryInstallationIdentity = MemoryInstallationIdentity(),
        transport: AccountHTTPTransport? = nil
    ) -> AccountTestApp {
        let service = AccountService(
            api: client(transport ?? server), store: store, installation: installation,
            appVersion: "1.3 (13)", platform: platform, locale: "en",
            now: { server.now }
        )
        return AccountTestApp(service: service, store: store, installation: installation, platform: platform)
    }

    /// Signs in with the code the server "sent", making the account if there is none.
    @discardableResult
    static func signIn(_ app: AccountTestApp, as email: String, on server: ReferenceAccountServer) async throws -> SignInResult {
        let challenge = try await app.service.startEmailSignIn(email)
        let code = try XCTUnwrap(server.latestCode(for: email))
        return try await app.service.verifyEmail(challenge, code: code)
    }
}

/// Runs an async call that must throw, and hands back what it threw.
func thrownError<Answer>(
    _ work: @autoclosure () async throws -> Answer, file: StaticString = #filePath, line: UInt = #line
) async -> AccountError? {
    do {
        _ = try await work()
        XCTFail("Expected an error", file: file, line: line)
        return nil
    } catch let error as AccountError {
        return error
    } catch {
        XCTFail("Unexpected error \(error)", file: file, line: line)
        return nil
    }
}

/// Passes requests on and keeps a copy, or fails them all as an unreachable network does.
final class RecordingTransport: AccountHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let next: AccountHTTPTransport
    private var sent: [AccountHTTPRequest] = []
    private var down = false

    init(_ next: AccountHTTPTransport) {
        self.next = next
    }

    var requests: [AccountHTTPRequest] { lock.withLock { sent } }

    var isDown: Bool {
        get { lock.withLock { down } }
        set { lock.withLock { down = newValue } }
    }

    func send(_ request: AccountHTTPRequest) async throws -> AccountHTTPResponse {
        let failing = lock.withLock { () -> Bool in
            sent.append(request)
            return down
        }
        if failing { throw AccountError.offline }
        return try await next.send(request)
    }
}
