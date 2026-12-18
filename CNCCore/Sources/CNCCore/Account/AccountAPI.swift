import Foundation

/// A request to the account service, as plain values. The app sends it with `URLSession`;
/// the tests hand it to the reference server.
public struct AccountHTTPRequest: Equatable, Sendable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

public struct AccountHTTPResponse: Equatable, Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Carries a request to the account service and brings back the answer. Throw
/// `AccountError.offline` when the service cannot be reached at all.
public protocol AccountHTTPTransport: Sendable {
    func send(_ request: AccountHTTPRequest) async throws -> AccountHTTPResponse
}

/// What can go wrong between the app and the account service.
public enum AccountError: Error, Equatable, Sendable {
    /// No account service is set up for this copy of the app.
    case unavailable
    /// The service could not be reached. Nothing was changed.
    case offline
    /// Not signed in, or the sign-in no longer works here.
    case signedOut
    /// This session was ended, from another device or by the service.
    case sessionRevoked
    /// The code is wrong.
    case codeInvalid
    /// The code ran out, or was tried too often. Ask for a new one.
    case codeExpired
    /// The email address and password do not go together.
    case wrongPassword
    /// The address has not been confirmed with the link that was emailed.
    case emailNotConfirmed
    /// Asked too often. Wait before asking again.
    case rateLimited(retryAfter: Int?)
    /// The record does not exist, or is not this customer's.
    case notFound
    /// The service will not do this for this customer.
    case forbidden
    /// The sign-in is too old for this step. Sign in again first.
    case recentSignInRequired
    /// Something in the request was refused; the message says what.
    case invalid(String)
    /// The service failed, or answered in a way this app does not understand.
    case server(status: Int, code: String?)

    /// In words, for the person at the screen.
    public var message: String {
        switch self {
        case .unavailable:
            return "Accounts are not available in this copy of Penlift."
        case .offline:
            return "The account service cannot be reached. Check the internet connection and try again. Plotting is not affected."
        case .signedOut:
            return "You are signed out."
        case .sessionRevoked:
            return "This device was signed out of your account. Your projects and plotter settings on this device are unchanged."
        case .codeInvalid:
            return "That code is not right. Check the email and try again."
        case .wrongPassword:
            return "That email address and password do not match. Check both and try again."
        case .emailNotConfirmed:
            return "Confirm your email address first: open the link we emailed you, then sign in."
        case .codeExpired:
            return "That code can no longer be used. Ask for a new one."
        case .rateLimited(let seconds):
            if let seconds, seconds > 0 {
                return "Too many tries. Wait \(seconds) seconds and try again."
            }
            return "Too many tries. Wait a little and try again."
        case .notFound:
            return "That is no longer on your account."
        case .forbidden:
            return "The account service refused this request."
        case .recentSignInRequired:
            return "For your security, sign in again before doing this."
        case .invalid(let message):
            return message
        case .server(let status, _):
            return "The account service had a problem (\(status)). Try again in a moment."
        }
    }
}

/// The body of every answer that is not a success.
struct AccountErrorEnvelope: Codable {
    struct Detail: Codable {
        var code: String
        var message: String?
        var retryAfter: Int?
    }

    var error: Detail
}

/// One call of the contract: what to send and whether it needs a signed-in customer.
public struct AccountEndpoint: Sendable {
    public var method: String
    /// Below the version, starting with a slash: "/me/devices".
    public var path: String
    public var body: Data?
    public var contentType: String
    public var requiresAuth: Bool

    init(_ method: String, _ path: String, body: Data? = nil,
         contentType: String = "application/json", auth: Bool = true) {
        self.method = method
        self.path = path
        self.body = body
        self.contentType = contentType
        self.requiresAuth = auth
    }

    static func json<Body: Encodable>(_ method: String, _ path: String, _ body: Body, auth: Bool = true) -> AccountEndpoint {
        // These bodies are plain values; encoding them cannot fail.
        AccountEndpoint(method, path, body: try? AccountJSON.encoder().encode(body), auth: auth)
    }
}

/// The calls of version 1 of the contract. `docs/account/api-v1.md` is the same list in words.
public enum AccountAPI {
    public static let version = "v1"

    // MARK: Signing in

    struct EmailStart: Codable {
        var email: String
        var purpose: EmailChallengePurpose
        var client: ClientInfo
    }

    struct EmailVerify: Codable {
        var challengeId: String
        var code: String
        var client: ClientInfo
        var acceptedPolicies: AcceptedPolicies
        var revokeOtherSessions: Bool
    }

    struct AppleSignIn: Codable {
        var credential: AppleCredential
        var client: ClientInfo
        var acceptedPolicies: AcceptedPolicies
    }

    struct Refresh: Codable {
        var refreshToken: String
    }

    public static func startEmail(_ email: String, purpose: EmailChallengePurpose, client: ClientInfo) -> AccountEndpoint {
        .json("POST", "/auth/email/start", EmailStart(email: email, purpose: purpose, client: client), auth: false)
    }

    public static func verifyEmail(
        challengeId: String, code: String, client: ClientInfo,
        policies: AcceptedPolicies, revokeOtherSessions: Bool
    ) -> AccountEndpoint {
        .json("POST", "/auth/email/verify", EmailVerify(
            challengeId: challengeId, code: code, client: client,
            acceptedPolicies: policies, revokeOtherSessions: revokeOtherSessions
        ), auth: false)
    }

    public static func signInWithApple(_ credential: AppleCredential, client: ClientInfo, policies: AcceptedPolicies) -> AccountEndpoint {
        .json("POST", "/auth/apple", AppleSignIn(credential: credential, client: client, acceptedPolicies: policies), auth: false)
    }

    public static func refresh(_ refreshToken: String) -> AccountEndpoint {
        .json("POST", "/auth/token/refresh", Refresh(refreshToken: refreshToken), auth: false)
    }

    public static var signOut: AccountEndpoint { AccountEndpoint("POST", "/auth/sign-out") }

    /// Whether this account can ask Penlift's AI now, and what it has used.
    public static var aiAllowance: AccountEndpoint { AccountEndpoint("GET", "/me/ai") }

    /// Asks Penlift's AI. The answer is an event stream, so the app opens this call itself.
    public static func aiMessages(_ request: AIMessagesRequest) -> AccountEndpoint {
        .json("POST", "/me/ai/messages", request)
    }

    // MARK: The customer

    public static var me: AccountEndpoint { AccountEndpoint("GET", "/me") }

    public static func updateProfile(_ patch: ProfilePatch) -> AccountEndpoint {
        .json("PATCH", "/me/profile", patch)
    }

    public static var profileImage: AccountEndpoint { AccountEndpoint("GET", "/me/profile/image") }

    /// A JPEG or PNG of at most `maxProfileImageBytes`.
    public static func setProfileImage(_ image: Data, contentType: String) -> AccountEndpoint {
        AccountEndpoint("PUT", "/me/profile/image", body: image, contentType: contentType)
    }

    public static var removeProfileImage: AccountEndpoint { AccountEndpoint("DELETE", "/me/profile/image") }

    public static let maxProfileImageBytes = 1_000_000

    public static var exportData: AccountEndpoint { AccountEndpoint("POST", "/me/export") }

    struct Deletion: Codable {
        var confirmation: String
    }

    /// What the customer must have agreed to on screen for the account to be deleted.
    public static let deletionConfirmation = "delete my account"

    public static var deleteAccount: AccountEndpoint {
        .json("DELETE", "/me", Deletion(confirmation: deletionConfirmation))
    }

    // MARK: Devices and sessions

    struct Rename: Codable {
        var name: String
    }

    public static var devices: AccountEndpoint { AccountEndpoint("GET", "/me/devices") }

    /// Registers the copy of the app with this installation ID, or updates its record.
    /// Sending it twice leaves one record.
    public static func registerDevice(installationId: String, _ descriptor: DeviceDescriptor) -> AccountEndpoint {
        .json("PUT", "/me/devices/by-installation/\(installationId)", descriptor)
    }

    public static func renameDevice(_ id: String, name: String) -> AccountEndpoint {
        .json("PATCH", "/me/devices/\(id)", Rename(name: name))
    }

    public static func removeDevice(_ id: String) -> AccountEndpoint {
        AccountEndpoint("DELETE", "/me/devices/\(id)")
    }

    public static func revokeDeviceSessions(_ id: String) -> AccountEndpoint {
        AccountEndpoint("POST", "/me/devices/\(id)/revoke-sessions")
    }

    public static var sessions: AccountEndpoint { AccountEndpoint("GET", "/me/sessions") }

    public static func revokeSession(_ id: String) -> AccountEndpoint {
        AccountEndpoint("DELETE", "/me/sessions/\(id)")
    }

    public static var revokeOtherSessions: AccountEndpoint {
        AccountEndpoint("POST", "/me/sessions/revoke-others")
    }

    // MARK: Plotters

    public static var plotters: AccountEndpoint { AccountEndpoint("GET", "/me/plotters") }

    public static func addPlotter(_ draft: PlotterDraft) -> AccountEndpoint {
        .json("POST", "/me/plotters", draft)
    }

    public static func renamePlotter(_ id: String, nickname: String) -> AccountEndpoint {
        .json("PATCH", "/me/plotters/\(id)", ["nickname": nickname])
    }

    public static func removePlotter(_ id: String) -> AccountEndpoint {
        AccountEndpoint("DELETE", "/me/plotters/\(id)")
    }

    // MARK: Purchases, consents, security

    struct AppStoreTransaction: Codable {
        var productId: String
        /// Apple's signed record of the purchase, exactly as StoreKit gave it.
        var signedAppTransaction: String
    }

    public static var entitlements: AccountEndpoint { AccountEndpoint("GET", "/me/entitlements") }

    public static func verifyAppStorePurchase(productId: String, signedAppTransaction: String) -> AccountEndpoint {
        .json("POST", "/me/entitlements/app-store",
              AppStoreTransaction(productId: productId, signedAppTransaction: signedAppTransaction))
    }

    public static var consents: AccountEndpoint { AccountEndpoint("GET", "/me/consents") }

    public static var securityEvents: AccountEndpoint { AccountEndpoint("GET", "/me/security-events") }
}

/// Sends the contract's calls over a transport and reads the answers.
public struct AccountAPIClient: Sendable {
    public let baseURL: URL
    public let transport: AccountHTTPTransport
    /// Named in every request, for example "Penlift/1.3 (mac)".
    public let clientName: String

    /// Nil unless the address is HTTPS: account data never travels unencrypted.
    public init?(baseURL: URL, transport: AccountHTTPTransport, clientName: String) {
        guard baseURL.scheme?.lowercased() == "https", let host = baseURL.host, !host.isEmpty else { return nil }
        self.baseURL = baseURL
        self.transport = transport
        self.clientName = clientName
    }

    public func request(_ endpoint: AccountEndpoint, token: String?) throws -> AccountHTTPRequest {
        if endpoint.requiresAuth, token == nil { throw AccountError.signedOut }
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/" + AccountAPI.version + endpoint.path) else {
            throw AccountError.invalid("The account service address is not valid.")
        }
        var headers = [
            "Accept": "application/json",
            "User-Agent": clientName,
        ]
        if endpoint.body != nil { headers["Content-Type"] = endpoint.contentType }
        // The token goes only with the calls that need it, and only ever to this address.
        if endpoint.requiresAuth, let token { headers["Authorization"] = "Bearer \(token)" }
        return AccountHTTPRequest(method: endpoint.method, url: url, headers: headers, body: endpoint.body)
    }

    /// The answer's body, once the status says the call worked.
    public func data(_ endpoint: AccountEndpoint, token: String? = nil) async throws -> Data {
        let request = try request(endpoint, token: token)
        let response: AccountHTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as AccountError {
            throw error
        } catch {
            throw AccountError.offline
        }
        guard (200..<300).contains(response.status) else {
            throw Self.failure(status: response.status, body: response.body)
        }
        return response.body
    }

    public func call<Answer: Decodable>(_ endpoint: AccountEndpoint, token: String? = nil, as type: Answer.Type = Answer.self) async throws -> Answer {
        let body = try await data(endpoint, token: token)
        do {
            return try AccountJSON.decoder().decode(Answer.self, from: body)
        } catch {
            throw AccountError.server(status: 200, code: "unreadable_answer")
        }
    }

    /// For calls whose answer carries nothing.
    /// The answer whatever its status, for a service whose errors are read another way.
    public func answer(_ endpoint: AccountEndpoint, token: String? = nil) async throws -> AccountHTTPResponse {
        let request = try request(endpoint, token: token)
        do {
            return try await transport.send(request)
        } catch let error as AccountError {
            throw error
        } catch {
            throw AccountError.offline
        }
    }

    public func perform(_ endpoint: AccountEndpoint, token: String? = nil) async throws {
        _ = try await data(endpoint, token: token)
    }

    static func failure(status: Int, body: Data) -> AccountError {
        let detail = (try? AccountJSON.decoder().decode(AccountErrorEnvelope.self, from: body))?.error
        switch (status, detail?.code) {
        case (_, "session_revoked"): return .sessionRevoked
        case (_, "code_invalid"): return .codeInvalid
        case (_, "code_expired"), (_, "too_many_attempts"): return .codeExpired
        case (_, "recent_sign_in_required"): return .recentSignInRequired
        case (401, _): return .signedOut
        case (403, _): return .forbidden
        case (404, _): return .notFound
        case (429, _): return .rateLimited(retryAfter: detail?.retryAfter)
        case (400, _), (409, _), (413, _), (422, _):
            return .invalid(detail?.message ?? "The account service refused that.")
        default: return .server(status: status, code: detail?.code)
        }
    }
}
