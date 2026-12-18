import Foundation

/// A stand-in for the Sasan Platform's customer API and for Penlift's AI service, held in
/// memory. It is written from the platform's published contract (`openapi.json`, the
/// `/v1/customer` calls) and its README, to test the app against. It is not the platform:
/// it keeps passwords as typed, sends no email, and nothing in it is safe to run for real.
///
/// The platform's own calls answer errors as `{"error": {"code", "message"}}`. Its sign-in
/// library answers them as `{"code", "message"}`. Both are reproduced here.
public final class ReferencePlatformServer: AccountHTTPTransport, @unchecked Sendable {
    public struct Settings: Sendable {
        /// Off, every customer call answers `not_configured`, as the platform does today.
        public var signInEnabled = true
        /// Sign-up, confirmation and password recovery: they need the platform's email sender.
        public var signUpEnabled = true
        public var products: Set<String> = ["penlift"]
        /// A ceiling on simultaneous sign-ins of one product, not a seat count.
        public var maxDevices = 20
        public var sessionLifetime: TimeInterval = 30 * 24 * 60 * 60
        public var ai = AISettings()

        public init() {}
    }

    /// An email the platform would have sent.
    public struct Mail: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case confirmation, reset }
        public var to: String
        public var kind: Kind
        /// The link that confirms the address.
        public var link: URL?
        /// The one-time code that resets the password.
        public var code: String?
    }

    private struct User {
        var id: String
        var email: String
        var name: String
        var password: String
        var verified: Bool
        var createdAt: Date
    }

    private struct Session {
        var id: String
        var userId: String
        var expiresAt: Date
    }

    private struct Device {
        var id: String
        var userId: String
        var product: String
        var sessionId: String?
        var installation: String
        var name: String
        var platform: String
        var appVersion: String?
        var createdAt: Date
        var lastSeenAt: Date
        var revoked = false
    }

    private struct Refusal: Error {
        var status: Int
        var body: [String: Any]
        var headers: [String: String] = [:]
    }

    private let lock = NSLock()
    private var clock: Date
    private var _settings = Settings()
    private var _reachable = true
    private var users: [String: User] = [:]
    /// By token.
    private var sessions: [String: Session] = [:]
    private var devices: [Device] = []
    private var confirmations: [String: String] = [:]
    private var resets: [String: String] = [:]
    private var ledger = AILedger()
    private var outbox: [Mail] = []
    private var received: [AccountHTTPRequest] = []
    private var counter = 0
    /// Tries at deleting, per customer, in the five-minute window they fell in.
    private var deleteTries: [String: (window: Int, count: Int)] = [:]
    private var _aiUpstream: (@Sendable (Data) -> AIUpstreamReply)?

    public init(startingAt date: Date = Date(timeIntervalSince1970: 1_797_595_200)) {
        clock = date
    }

    // MARK: Controls for tests and fixtures

    public var settings: Settings {
        get { lock.withLock { _settings } }
        set { lock.withLock { _settings = newValue } }
    }

    public var now: Date { lock.withLock { clock } }

    public func advance(by seconds: TimeInterval) {
        lock.withLock { clock = clock.addingTimeInterval(seconds) }
    }

    /// False makes every call fail as it does with no connection.
    public var reachable: Bool {
        get { lock.withLock { _reachable } }
        set { lock.withLock { _reachable = newValue } }
    }

    /// Stands in for Claude. While it is nil, Penlift's AI answers `ai_not_configured`.
    public var aiUpstream: (@Sendable (Data) -> AIUpstreamReply)? {
        get { lock.withLock { _aiUpstream } }
        set { lock.withLock { _aiUpstream = newValue } }
    }

    public var mail: [Mail] { lock.withLock { outbox } }

    public func latestMail(to email: String) -> Mail? {
        lock.withLock { outbox.last { $0.to == email.lowercased() } }
    }

    public var requests: [AccountHTTPRequest] { lock.withLock { received } }

    /// The body of the newest request that sent one to that path, as an object.
    public func lastBody(to path: String) -> [String: Any]? {
        lock.withLock {
            received.last { $0.url.path == path && $0.body != nil }?.body.flatMap { PlatformJSON.object($0) }
        }
    }

    /// Does what opening the link in the confirmation email does.
    public func openConfirmationLink(for email: String) throws {
        try lock.withLock {
            let address = email.lowercased()
            guard let link = outbox.last(where: { $0.to == address && $0.kind == .confirmation })?.link,
                  let token = URLComponents(url: link, resolvingAgainstBaseURL: false)?
                      .queryItems?.first(where: { $0.name == "token" })?.value,
                  let id = confirmations.removeValue(forKey: token) else {
                throw AccountError.notFound
            }
            users[id]?.verified = true
        }
    }

    public func liveSessions(of email: String) -> Int {
        lock.withLock {
            guard let id = user(email)?.id else { return 0 }
            return sessions.values.filter { $0.userId == id && $0.expiresAt > clock }.count
        }
    }

    public func accepts(_ token: String) -> Bool {
        lock.withLock { (sessions[token]?.expiresAt ?? .distantPast) > clock }
    }

    public func endEverySession(of email: String) {
        lock.withLock {
            guard let id = user(email)?.id else { return }
            sessions = sessions.filter { $0.value.userId != id }
        }
    }

    public var aiSpendThisMonthUSD: Double { lock.withLock { ledger.spend(inMonthOf: clock) } }

    // MARK: Transport

    public func send(_ request: AccountHTTPRequest) async throws -> AccountHTTPResponse {
        try lock.withLock {
            guard _reachable else { throw AccountError.offline }
            received.append(request)
            do {
                return try route(request)
            } catch let refusal as Refusal {
                return answer(refusal.status, refusal.body, headers: refusal.headers)
            }
        }
    }

    private func answer(_ status: Int, _ body: [String: Any], headers: [String: String] = [:]) -> AccountHTTPResponse {
        var all = headers
        all["Content-Type"] = "application/json"
        return AccountHTTPResponse(status: status, headers: all, body: PlatformJSON.body(body))
    }

    /// An error as the platform's own calls write it.
    private func refuse(_ status: Int, _ code: String, _ message: String, retryAfter: Int? = nil) -> Refusal {
        var detail: [String: Any] = ["code": code, "message": message]
        if let retryAfter { detail["retry_after"] = retryAfter }
        return Refusal(status: status, body: ["error": detail], headers: retryAfter.map { ["Retry-After": String($0)] } ?? [:])
    }

    /// An error as the platform's sign-in library writes it.
    private func library(_ status: Int, _ code: String, _ message: String) -> Refusal {
        Refusal(status: status, body: ["code": code, "message": message])
    }

    private func route(_ request: AccountHTTPRequest) throws -> AccountHTTPResponse {
        guard request.url.scheme == "https" else { throw refuse(400, "insecure_transport", "Use HTTPS.") }
        let all = request.url.path.split(separator: "/").map(String.init)
        guard all.count >= 2, all[0] == "v1", all[1] == "customer" else { throw refuse(404, "not_found", "Not found.") }
        let path = Array(all.dropFirst(2))
        let method = request.method.uppercased()

        if method == "GET", path == ["status"] {
            let on = _settings.signInEnabled
            let open = on && _settings.signUpEnabled
            return answer(200, [
                "sign_in": on ? "enabled" : "not_configured",
                "sign_up": open ? "enabled" : "not_configured",
                "password_recovery": open ? "enabled" : "not_configured",
                "purchases": ["verification": "not_configured", "environment": "Production"],
                "account_required": false,
            ])
        }
        guard _settings.signInEnabled else { throw refuse(503, "not_configured", "Customer sign-in is not configured.") }

        if path.first == "auth" {
            return try auth(method, path.dropFirst().joined(separator: "/"), request)
        }
        if method == "GET", path == ["me"] {
            let (_, user) = try signedIn(request)
            return answer(200, ["customer": [
                "id": user.id, "email": user.email, "email_verified": true, "name": user.name, "created_at": stamp(user.createdAt),
            ]])
        }
        if method == "POST", path == ["me", "delete"] {
            return try deleteAccount(request)
        }
        if path.count >= 3, path[0] == "products" {
            let (session, user) = try signedIn(request)
            guard _settings.products.contains(path[1]) else { throw refuse(404, "not_found", "Not found.") }
            let rest = Array(path.dropFirst(2))
            switch (method, rest.first, rest.count) {
            case ("POST", "devices", 1): return try register(request, session, user, product: path[1])
            case ("GET", "devices", 1):
                let mine = devices.filter { $0.userId == user.id && $0.product == path[1] && !$0.revoked }
                return answer(200, ["devices": mine.map { shown($0, current: session.id) }])
            case ("DELETE", "devices", 2):
                guard let index = devices.firstIndex(where: { $0.id == rest[1] && $0.userId == user.id && $0.product == path[1] }) else {
                    throw refuse(404, "not_found", "Not found.")
                }
                if let ended = devices[index].sessionId {
                    sessions = sessions.filter { $0.value.id != ended }
                }
                devices[index].revoked = true
                devices[index].sessionId = nil
                return answer(200, ["revoked": true])
            case ("GET", "entitlements", 1):
                return answer(200, ["environment": "Production", "entitlements": [[String: Any]]()])
            case ("POST", "entitlements", 2):
                throw refuse(503, "not_configured", "Purchase verification is not configured.")
            case ("GET", "ai", 1):
                let allowance = ledger.allowance(of: user.id, at: clock, settings: _settings.ai, configured: _aiUpstream != nil)
                let body = (try? AccountJSON.encoder().encode(allowance)) ?? Data()
                return AccountHTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: body)
            case ("POST", "ai", 2) where rest[1] == "messages":
                return try askAI(request, user)
            default:
                break
            }
        }
        throw refuse(404, "not_found", "Not found.")
    }

    // MARK: Deleting the account

    /// As the platform does it: the password again, five tries per customer in each
    /// five-minute window, right or wrong, then the customer and everything linked to them.
    private func deleteAccount(_ request: AccountHTTPRequest) throws -> AccountHTTPResponse {
        let (_, user) = try signedIn(request)
        let body = try fields(request)
        guard body.count == 1, let password = body["password"] as? String, (1...128).contains(password.count) else {
            throw refuse(422, "invalid_input", "Send your password to delete your account.")
        }
        let window = Int(clock.timeIntervalSince1970 / 300)
        var tries = deleteTries[user.id] ?? (window, 0)
        if tries.window != window { tries = (window, 0) }
        tries.count += 1
        deleteTries[user.id] = tries
        guard tries.count <= 5 else {
            throw refuse(429, "rate_limited", "Too many tries. Wait five minutes.", retryAfter: 300)
        }
        guard password == user.password else { throw refuse(403, "invalid_password", "That password is not right.") }
        users[user.id] = nil
        sessions = sessions.filter { $0.value.userId != user.id }
        devices.removeAll { $0.userId == user.id }
        confirmations = confirmations.filter { $0.value != user.id }
        resets = resets.filter { $0.value != user.id }
        deleteTries[user.id] = nil
        return answer(200, ["status": "deleted"])
    }

    // MARK: Signing in

    private func fields(_ request: AccountHTTPRequest) throws -> [String: Any] {
        guard let body = request.body, let fields = PlatformJSON.object(body) else {
            throw refuse(400, "invalid_json", "The request could not be read.")
        }
        return fields
    }

    private func user(_ email: String) -> User? {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return users.values.first { $0.email == address }
    }

    private func bearer(_ request: AccountHTTPRequest) -> String? {
        guard let header = request.headers.first(where: { $0.key.lowercased() == "authorization" })?.value,
              header.hasPrefix("Bearer ") else { return nil }
        return String(header.dropFirst("Bearer ".count))
    }

    private func session(_ request: AccountHTTPRequest) -> (token: String, session: Session, user: User)? {
        guard let token = bearer(request), let session = sessions[token], session.expiresAt > clock,
              let user = users[session.userId] else { return nil }
        return (token, session, user)
    }

    /// The signed-in customer, for the platform's own calls.
    private func signedIn(_ request: AccountHTTPRequest) throws -> (Session, User) {
        guard let found = session(request) else { throw refuse(401, "unauthorized", "Sign in first.") }
        guard found.user.verified else { throw refuse(403, "email_not_verified", "Confirm your email address first.") }
        // Used, a sign-in lasts another thirty days.
        sessions[found.token]?.expiresAt = clock.addingTimeInterval(_settings.sessionLifetime)
        return (found.session, found.user)
    }

    private func shown(_ user: User) -> [String: Any] {
        [
            "id": user.id, "email": user.email, "name": user.name, "emailVerified": user.verified,
            "image": NSNull(), "createdAt": stamp(user.createdAt), "updatedAt": stamp(user.createdAt),
        ]
    }

    private func open(for user: User) -> String {
        let token = newToken()
        sessions[token] = Session(id: newID(), userId: user.id, expiresAt: clock.addingTimeInterval(_settings.sessionLifetime))
        return token
    }

    private func checkPassword(_ password: String) throws {
        if password.count < PlatformAccountService.shortestPassword { throw library(400, "PASSWORD_TOO_SHORT", "Password too short") }
        if password.count > PlatformAccountService.longestPassword { throw library(400, "PASSWORD_TOO_LONG", "Password too long") }
    }

    private func auth(_ method: String, _ path: String, _ request: AccountHTTPRequest) throws -> AccountHTTPResponse {
        let enrolment = ["sign-up/email", "send-verification-email", "verify-email", "request-password-reset", "reset-password"]
        if enrolment.contains(path), !_settings.signUpEnabled {
            throw refuse(503, "not_configured", "Sign-up and password recovery are not configured.")
        }
        switch (method, path) {
        case ("POST", "sign-up/email"):
            let body = try fields(request)
            guard let email = (body["email"] as? String)?.lowercased(), AccountService.looksLikeEmail(email),
                  let name = body["name"] as? String, !name.isEmpty, let password = body["password"] as? String else {
                throw library(400, "VALIDATION_ERROR", "Invalid body parameters")
            }
            try checkPassword(password)
            guard user(email) == nil else { throw library(422, "USER_ALREADY_EXISTS", "User already exists") }
            let made = User(id: newID(), email: email, name: name, password: password, verified: false, createdAt: clock)
            users[made.id] = made
            sendConfirmation(to: made, base: request.url)
            return answer(200, ["token": NSNull(), "user": shown(made)])

        case ("POST", "send-verification-email"):
            if let email = try fields(request)["email"] as? String, let known = user(email), !known.verified {
                sendConfirmation(to: known, base: request.url)
            }
            return answer(200, ["status": true])

        case ("GET", "verify-email"):
            let token = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "token" })?.value ?? ""
            guard let id = confirmations.removeValue(forKey: token) else { throw library(400, "INVALID_TOKEN", "Invalid token") }
            users[id]?.verified = true
            return answer(200, ["status": true])

        case ("POST", "sign-in/email"):
            let body = try fields(request)
            guard let email = body["email"] as? String, let password = body["password"] as? String,
                  let known = user(email), known.password == password else {
                throw library(401, "INVALID_EMAIL_OR_PASSWORD", "Invalid email or password")
            }
            guard known.verified else { throw library(403, "EMAIL_NOT_VERIFIED", "Email not verified") }
            return answer(200, ["redirect": false, "token": open(for: known), "user": shown(known)])

        case ("POST", "sign-out"):
            if let token = bearer(request) { sessions[token] = nil }
            return answer(200, ["success": true])

        case ("GET", "get-session"):
            guard let found = session(request) else {
                return AccountHTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data("null".utf8))
            }
            return answer(200, [
                "session": ["id": found.session.id, "userId": found.user.id, "expiresAt": stamp(found.session.expiresAt)],
                "user": shown(found.user),
            ])

        case ("POST", "request-password-reset"):
            // The same answer whether or not the address has an account.
            if let email = try fields(request)["email"] as? String, let known = user(email) {
                let code = newToken()
                resets[code] = known.id
                outbox.append(Mail(to: known.email, kind: .reset, link: nil, code: code))
            }
            return answer(200, ["status": true])

        case ("POST", "reset-password"):
            let body = try fields(request)
            guard let password = body["newPassword"] as? String else { throw library(400, "VALIDATION_ERROR", "Invalid body parameters") }
            try checkPassword(password)
            guard let code = body["token"] as? String, let id = resets.removeValue(forKey: code) else {
                throw library(400, "INVALID_TOKEN", "Invalid token")
            }
            users[id]?.password = password
            // Every sign-in of the account ends.
            sessions = sessions.filter { $0.value.userId != id }
            return answer(200, ["status": true])

        case ("POST", "change-password"):
            guard let found = session(request) else { throw library(401, "UNAUTHORIZED", "Unauthorized") }
            let body = try fields(request)
            guard let password = body["newPassword"] as? String else { throw library(400, "VALIDATION_ERROR", "Invalid body parameters") }
            try checkPassword(password)
            guard body["currentPassword"] as? String == found.user.password else {
                throw library(400, "INVALID_PASSWORD", "Invalid password")
            }
            users[found.user.id]?.password = password
            var token: Any = NSNull()
            if body["revokeOtherSessions"] as? Bool == true {
                // Every sign-in ends, this one included, and a new one is issued in exchange.
                sessions = sessions.filter { $0.value.userId != found.user.id }
                token = open(for: found.user)
            }
            return answer(200, ["token": token, "user": shown(found.user)])

        default:
            throw refuse(404, "not_found", "Not found.")
        }
    }

    private func sendConfirmation(to user: User, base: URL) {
        let token = newToken()
        confirmations[token] = user.id
        var link = URLComponents()
        link.scheme = "https"
        link.host = base.host
        link.path = "/v1/customer/auth/verify-email"
        link.queryItems = [URLQueryItem(name: "token", value: token)]
        outbox.append(Mail(to: user.email, kind: .confirmation, link: link.url, code: nil))
    }

    // MARK: Devices

    private func alive(_ sessionId: String?) -> Bool {
        guard let sessionId else { return false }
        return sessions.values.contains { $0.id == sessionId && $0.expiresAt > clock }
    }

    private func shown(_ device: Device, current: String) -> [String: Any] {
        [
            "id": device.id, "name": device.name, "platform": device.platform,
            "app_version": device.appVersion.map { $0 as Any } ?? NSNull(),
            "status": alive(device.sessionId) ? "active" : "signed_out",
            "created_at": stamp(device.createdAt), "last_seen_at": stamp(device.lastSeenAt),
            "current": device.sessionId == current,
        ]
    }

    /// One sign-in is one device of one product.
    private func register(_ request: AccountHTTPRequest, _ session: Session, _ user: User, product: String) throws -> AccountHTTPResponse {
        let body = try fields(request)
        let allowed = Set(["installation_id", "name", "platform", "app_version"])
        guard Set(body.keys).isSubset(of: allowed),
              let installation = body["installation_id"] as? String,
              installation.range(of: "^[A-Za-z0-9_-]{22,64}$", options: .regularExpression) != nil,
              let name = (body["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty, name.count <= 80,
              let platform = body["platform"] as? String, ["macos", "ios", "ipados"].contains(platform) else {
            throw refuse(422, "invalid_input", "The device details are not valid.")
        }
        let version = body["app_version"] as? String

        if let index = devices.firstIndex(where: { $0.sessionId == session.id && !$0.revoked }) {
            guard devices[index].product == product else {
                throw refuse(409, "session_in_use", "This sign-in is already registered as a device of another product. Sign in again.")
            }
            guard devices[index].installation == installation else {
                throw refuse(409, "session_in_use", "This sign-in is already registered from another installation. Sign in again.")
            }
            devices[index].name = name
            devices[index].platform = platform
            devices[index].appVersion = version
            devices[index].lastSeenAt = clock
            return answer(200, ["device": shown(devices[index], current: session.id)])
        }
        // The same installation signing in again takes over its device; the sign-in it replaces ends.
        if let index = devices.firstIndex(where: {
            $0.userId == user.id && $0.product == product && $0.installation == installation && !$0.revoked
        }) {
            if let replaced = devices[index].sessionId {
                sessions = sessions.filter { $0.value.id != replaced }
            }
            devices[index].sessionId = session.id
            devices[index].name = name
            devices[index].platform = platform
            devices[index].appVersion = version
            devices[index].lastSeenAt = clock
            return answer(200, ["device": shown(devices[index], current: session.id)])
        }
        // Only installations signed in right now count towards the ceiling.
        let active = devices.filter { $0.userId == user.id && $0.product == product && !$0.revoked && alive($0.sessionId) }.count
        guard active < _settings.maxDevices else {
            throw refuse(409, "device_limit", "Too many devices are signed in for this product. Revoke one first.")
        }
        let made = Device(
            id: newID(), userId: user.id, product: product, sessionId: session.id, installation: installation,
            name: name, platform: platform, appVersion: version, createdAt: clock, lastSeenAt: clock
        )
        devices.append(made)
        return answer(201, ["device": shown(made, current: session.id)])
    }

    // MARK: Penlift's AI

    private func askAI(_ request: AccountHTTPRequest, _ user: User) throws -> AccountHTTPResponse {
        guard let data = request.body, let asked = try? AccountJSON.decoder().decode(AIMessagesRequest.self, from: data) else {
            throw refuse(400, "invalid_json", "The request could not be read.")
        }
        let grant: AIGrant
        switch ledger.grant(asked, to: user.id, at: clock, settings: _settings.ai, configured: _aiUpstream != nil) {
        case .success(let given): grant = given
        case .failure(let refused): throw refuse(refused.status, refused.code, refused.message, retryAfter: refused.retryAfter)
        }
        guard let reply = _aiUpstream?(grant.upstreamBody), reply.status == 200 else {
            ledger.finish(grant, usage: nil, settings: _settings.ai)
            throw refuse(503, "ai_unavailable", "Penlift's AI is busy. Try again in a moment.")
        }
        var meter = AIUsageMeter()
        for line in String(decoding: reply.body, as: UTF8.self).split(whereSeparator: \.isNewline) {
            meter.read(line: String(line))
        }
        ledger.finish(grant, usage: meter.usage ?? AIUsage(inputTokens: 0, outputTokens: 0), settings: _settings.ai)
        return AccountHTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream"], body: reply.body)
    }

    // MARK: Small parts

    /// A date as JavaScript writes one, with milliseconds.
    private func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private func newID() -> String {
        counter += 1
        return UUID().uuidString.lowercased()
    }

    private func newToken() -> String {
        (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    }
}
