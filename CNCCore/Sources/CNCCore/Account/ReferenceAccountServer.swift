import Foundation

/// Version 1 of the account contract, kept in memory.
///
/// It is the contract's worked example, and what the tests, the screen fixtures and the
/// rehearsals sign in to: it checks every token, gives each customer only their own
/// records, expires and revokes sessions, and deletes an account's data when asked.
/// Software Business OS is the real authority and should answer the same requests the
/// same way; `docs/account/handover.md` lists what it must add that memory cannot show.
///
/// It verifies nothing with Apple by itself: `appleVerifier` and `appStoreVerifier` are
/// nil until a test supplies them, and while they are nil those sign-ins and purchases
/// are refused. It is never the service of a shipped copy of the app.
public final class ReferenceAccountServer: AccountHTTPTransport, @unchecked Sendable {
    public struct Settings: Sendable {
        /// Seconds an access token works for.
        public var accessTokenLifetime: TimeInterval = 15 * 60
        /// Seconds a session lasts without being used.
        public var refreshTokenLifetime: TimeInterval = 60 * 24 * 60 * 60
        public var codeLifetime: TimeInterval = 10 * 60
        public var maxCodeAttempts = 5
        public var maxCodesPerHour = 5
        public var resendAfter = 30
        /// When set, an account can be deleted only from a session this young.
        public var deletionNeedsSignInWithin: TimeInterval?
        public var maxPlotters = 20
        public var maxDevices = 50
        /// The limits on Penlift's own AI.
        public var ai = AISettings()

        public init() {}
    }

    /// A message the service sent. A real service sends it by email.
    public struct Mail: Equatable, Sendable {
        public var to: String
        public var code: String
        public var purpose: EmailChallengePurpose
    }

    /// What Apple's signed token proved, once checked against Apple's keys.
    public struct AppleIdentity: Equatable, Sendable {
        /// Apple's stable identifier for the customer with this developer team.
        public var subject: String
        public var email: String?

        public init(subject: String, email: String? = nil) {
            self.subject = subject
            self.email = email
        }
    }

    /// What Apple's signed purchase record proved.
    public struct AppStorePurchase: Equatable, Sendable {
        public var originalPurchaseDate: Date
        public var originalAppVersion: String
        public var environment: String

        public init(originalPurchaseDate: Date, originalAppVersion: String, environment: String) {
            self.originalPurchaseDate = originalPurchaseDate
            self.originalAppVersion = originalAppVersion
            self.environment = environment
        }
    }

    private struct StoredImage: Codable {
        var data: Data
        var contentType: String
    }

    private struct CustomerRecord: Codable {
        var customer: Customer
        var appleSubject: String?
        var image: StoredImage?
    }

    private struct ChallengeRecord: Codable {
        var id: String
        var email: String
        var code: String
        var purpose: EmailChallengePurpose
        var createdAt: Date
        var expiresAt: Date
        var attempts = 0
        var used = false
    }

    private struct SessionRecord: Codable {
        var id: String
        var customerId: String
        var provider: IdentityProvider
        var platform: DevicePlatform
        var appVersion: String
        var installationId: String
        var createdAt: Date
        var lastUsedAt: Date
        var accessToken: String
        var accessExpiresAt: Date
        var refreshToken: String
        var refreshExpiresAt: Date
        /// In the order they were spent, so the saved state reads the same each time.
        var spentRefreshTokens: [String] = []
        var ended: SessionStatus?
    }

    private struct DeviceRecord: Codable {
        var id: String
        var customerId: String
        var installationId: String
        var name: String
        var platform: DevicePlatform
        var model: String?
        var osVersion: String
        var appVersion: String
        var registeredAt: Date
        var lastAuthenticatedAt: Date?
    }

    private struct Owned<Record: Codable>: Codable {
        var customerId: String
        var record: Record
    }

    /// What one account has asked of the AI, in the day and the month named.
    private struct AIMeter: Codable {
        var day: String
        var dayCount: Int
        var month: String
        var monthCount: Int
    }

    /// A request to Claude that is under way.
    private struct AIGrantRecord: Codable {
        var customerId: String
        var day: String
        var month: String
        var startedAt: Date
    }

    /// Everything the service must keep between one start and the next.
    private struct Saved: Codable {
        var version: Int
        var customers: [String: CustomerRecord]
        var challenges: [String: ChallengeRecord]
        var sessions: [String: SessionRecord]
        var devices: [String: DeviceRecord]
        var plotters: [Owned<PlotterProfileRecord>]
        var entitlements: [Owned<PurchaseEntitlement>]
        var consents: [Owned<ConsentRecord>]
        var events: [Owned<SecurityAuditEvent>]
        var counter: Int
        var aiMeters: [String: AIMeter]
        var aiSpend: [String: Double]
        var aiGrants: [String: AIGrantRecord]
    }

    private struct Failure: Error {
        var status: Int
        var code: String
        var message: String
        var retryAfter: Int?
    }

    /// Recursive, so a verifier or code generator supplied by a test may read the clock.
    private let lock = NSRecursiveLock()
    private var customers: [String: CustomerRecord] = [:]
    private var challenges: [String: ChallengeRecord] = [:]
    private var sessions: [String: SessionRecord] = [:]
    private var devices: [String: DeviceRecord] = [:]
    private var plotters: [Owned<PlotterProfileRecord>] = []
    private var entitlements: [Owned<PurchaseEntitlement>] = []
    private var consents: [Owned<ConsentRecord>] = []
    private var events: [Owned<SecurityAuditEvent>] = []
    private var mail: [Mail] = []
    private var received: [AccountHTTPRequest] = []
    private var clock: Date
    private var counter = 0
    private var aiMeters: [String: AIMeter] = [:]
    /// Dollars spent on Claude, by month.
    private var aiSpend: [String: Double] = [:]
    private var aiGrants: [String: AIGrantRecord] = [:]
    private var _aiUpstream: (@Sendable (Data) -> AIUpstreamReply)?
    private var _aiConfigured = false
    private var _keepsRequests = true

    private var _settings = Settings()
    private var _reachable = true
    private var _appleVerifier: (@Sendable (AppleCredential) -> AppleIdentity?)?
    private var _appStoreVerifier: (@Sendable (String) -> AppStorePurchase?)?
    private var _codeGenerator: @Sendable () -> String = {
        let number = Int.random(in: 0..<1_000_000)
        let digits = String(number)
        return String(repeating: "0", count: 6 - digits.count) + digits
    }

    /// Models the service knows Penlift works with.
    public static let supportedPlotterModels: Set<String> = ["ta-4", "ta4", "bachin ta4", "bachin t-a4", "bachin 3c ta4"]

    public init(startingAt date: Date = Date(timeIntervalSince1970: 1_797_000_000)) {
        clock = date
    }

    /// A service picking up where one that called `savedState()` left off.
    public convenience init(restoring data: Data, startingAt date: Date = Date()) throws {
        let saved = try JSONDecoder().decode(Saved.self, from: data)
        guard saved.version == 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unknown saved state version \(saved.version)."))
        }
        self.init(startingAt: date)
        customers = saved.customers
        challenges = saved.challenges
        sessions = saved.sessions
        devices = saved.devices
        plotters = saved.plotters
        entitlements = saved.entitlements
        consents = saved.consents
        events = saved.events
        counter = saved.counter
        aiMeters = saved.aiMeters
        aiSpend = saved.aiSpend
        aiGrants = saved.aiGrants
    }

    /// Every record, as one document that reads the same for the same records. Mail not
    /// yet handed over and the test controls are not part of it.
    public func savedState() throws -> Data {
        try lock.withLock {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(Saved(
                version: 1, customers: customers, challenges: challenges, sessions: sessions, devices: devices,
                plotters: plotters, entitlements: entitlements, consents: consents, events: events,
                counter: counter, aiMeters: aiMeters, aiSpend: aiSpend, aiGrants: aiGrants
            ))
        }
    }

    // MARK: Controls for tests and fixtures

    public var settings: Settings {
        get { lock.withLock { _settings } }
        set { lock.withLock { _settings = newValue } }
    }

    /// False makes every request fail as an unreachable service does.
    public var isReachable: Bool {
        get { lock.withLock { _reachable } }
        set { lock.withLock { _reachable = newValue } }
    }

    /// Checks Apple's identity token. Nil refuses every Sign in with Apple.
    public var appleVerifier: (@Sendable (AppleCredential) -> AppleIdentity?)? {
        get { lock.withLock { _appleVerifier } }
        set { lock.withLock { _appleVerifier = newValue } }
    }

    /// Checks Apple's signed purchase record. Nil refuses every purchase.
    public var appStoreVerifier: (@Sendable (String) -> AppStorePurchase?)? {
        get { lock.withLock { _appStoreVerifier } }
        set { lock.withLock { _appStoreVerifier = newValue } }
    }

    public var codeGenerator: @Sendable () -> String {
        get { lock.withLock { _codeGenerator } }
        set { lock.withLock { _codeGenerator = newValue } }
    }

    /// Asks Claude and returns the whole answer. A service that streams the answer leaves
    /// this unset, sets `aiConfigured`, and uses `beginAI` and `finishAI` itself.
    public var aiUpstream: (@Sendable (Data) -> AIUpstreamReply)? {
        get { lock.withLock { _aiUpstream } }
        set { lock.withLock { _aiUpstream = newValue } }
    }

    /// The service has a key for Claude.
    public var aiConfigured: Bool {
        get { lock.withLock { _aiConfigured || _aiUpstream != nil } }
        set { lock.withLock { _aiConfigured = newValue } }
    }

    /// False stops the list of requests received from growing, as a running service needs.
    public var keepsRequests: Bool {
        get { lock.withLock { _keepsRequests } }
        set { lock.withLock { _keepsRequests = newValue; if !newValue { received = [] } } }
    }

    /// What has been spent on Claude this month, in dollars.
    public var aiSpendThisMonthUSD: Double {
        lock.withLock { aiSpend[AICalendar.month(clock)] ?? 0 }
    }

    public var now: Date { lock.withLock { clock } }

    /// Sets the clock, for a service that runs on real time.
    public func sync(to date: Date) {
        lock.withLock { clock = date }
    }

    /// The mail waiting to be sent, which is then forgotten here.
    public func takeOutbox() -> [Mail] {
        lock.withLock {
            let waiting = mail
            mail = []
            return waiting
        }
    }

    public func advance(by seconds: TimeInterval) {
        lock.withLock { clock = clock.addingTimeInterval(seconds) }
    }

    /// Every code "sent", oldest first.
    public var outbox: [Mail] { lock.withLock { mail } }

    public func latestCode(for email: String) -> String? {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lock.withLock { mail.last { $0.to == address }?.code }
    }

    /// Every request received, for checking what the app sends.
    public var requests: [AccountHTTPRequest] { lock.withLock { received } }

    public var customerCount: Int { lock.withLock { customers.count } }

    /// How many records of any kind still name this customer.
    public func recordCount(ofCustomer id: String) -> Int {
        lock.withLock {
            // Added a line at a time: as one sum, the Linux compiler gives up on it.
            var count = customers[id] == nil ? 0 : 1
            count += sessions.values.filter { $0.customerId == id }.count
            count += devices.values.filter { $0.customerId == id }.count
            count += plotters.filter { $0.customerId == id }.count
            count += entitlements.filter { $0.customerId == id }.count
            count += consents.filter { $0.customerId == id }.count
            count += events.filter { $0.customerId == id }.count
            count += aiMeters[id] == nil ? 0 : 1
            count += aiGrants.values.filter { $0.customerId == id }.count
            return count
        }
    }

    /// What is kept after accounts are deleted: that a deletion happened and when, under a
    /// key that is not the customer's ID. No name, address, device or purchase.
    public var deletionTombstones: [SecurityAuditEvent] {
        lock.withLock { events.filter { $0.customerId.hasPrefix("deleted_") }.map(\.record) }
    }

    // MARK: Transport

    public func send(_ request: AccountHTTPRequest) async throws -> AccountHTTPResponse {
        try lock.withLock {
            guard _reachable else { throw AccountError.offline }
            if _keepsRequests { received.append(request) }
            do {
                return try route(request)
            } catch let failure as Failure {
                return answer(failure)
            }
        }
    }

    private func answer(_ failure: Failure) -> AccountHTTPResponse {
        let envelope = AccountErrorEnvelope(error: .init(
            code: failure.code, message: failure.message, retryAfter: failure.retryAfter
        ))
        let body = (try? AccountJSON.encoder().encode(envelope)) ?? Data()
        return AccountHTTPResponse(status: failure.status, headers: ["Content-Type": "application/json"], body: body)
    }

    private func route(_ request: AccountHTTPRequest) throws -> AccountHTTPResponse {
        guard request.url.scheme == "https" else {
            throw Failure(status: 400, code: "insecure_transport", message: "Use HTTPS.")
        }
        let all = request.url.path.split(separator: "/").map(String.init)
        guard let versionAt = all.firstIndex(of: AccountAPI.version) else {
            throw Failure(status: 404, code: "not_found", message: "Unknown version.")
        }
        let path = Array(all[(versionAt + 1)...])
        let method = request.method.uppercased()

        switch (method, path.first, path.count) {
        case ("POST", "auth", _):
            switch path.dropFirst().joined(separator: "/") {
            case "email/start": return try startEmail(request)
            case "email/verify": return try verifyEmail(request)
            case "apple": return try signInWithApple(request)
            case "token/refresh": return try refresh(request)
            case "sign-out":
                let session = try authenticate(request)
                end(session.id, as: .signedOut)
                log("sign_out", for: session.customerId, session: session.id, detail: deviceName(of: session))
                return empty()
            default: break
            }
        case (_, "me", _):
            let session = try authenticate(request)
            return try routeCustomer(method, Array(path.dropFirst()), request, session)
        default:
            break
        }
        throw Failure(status: 404, code: "not_found", message: "No such call.")
    }

    private func routeCustomer(
        _ method: String, _ path: [String], _ request: AccountHTTPRequest, _ session: SessionRecord
    ) throws -> AccountHTTPResponse {
        let id = session.customerId
        switch (method, path.first, path.count) {
        case ("GET", nil, 0):
            return try json(customer(id))
        case ("DELETE", nil, 0):
            return try deleteAccount(request, session)
        case ("PATCH", "profile", 1):
            return try updateProfile(request, session)
        case (_, "profile", 2) where path[1] == "image":
            return try profileImage(method, request, session)
        case ("POST", "export", 1):
            log("data_exported", for: id, session: session.id)
            return try json(export(session))
        case ("GET", "devices", 1):
            return try json(ItemList(items: deviceList(session)))
        case ("PUT", "devices", 3) where path[1] == "by-installation":
            return try registerDevice(installationId: path[2], request, session)
        case ("PATCH", "devices", 2):
            return try renameDevice(path[1], request, session)
        case ("DELETE", "devices", 2):
            let device = try ownedDevice(path[1], id)
            endSessions(ofCustomer: id, installationId: device.installationId)
            devices[device.id] = nil
            log("device_removed", for: id, session: session.id, detail: device.name)
            return empty()
        case ("POST", "devices", 3) where path[2] == "revoke-sessions":
            let device = try ownedDevice(path[1], id)
            endSessions(ofCustomer: id, installationId: device.installationId)
            log("session_revoked", for: id, session: session.id, detail: device.name)
            return empty()
        case ("GET", "sessions", 1):
            return try json(ItemList(items: sessionList(session)))
        case ("POST", "sessions", 2) where path[1] == "revoke-others":
            for other in sessions.values where other.customerId == id && other.id != session.id && status(of: other) == .active {
                end(other.id, as: .revoked)
            }
            log("sessions_revoked", for: id, session: session.id)
            return empty()
        case ("DELETE", "sessions", 2):
            guard let target = sessions[path[1]], target.customerId == id else { throw notFound() }
            end(target.id, as: .revoked)
            log("session_revoked", for: id, session: session.id, detail: deviceName(of: target))
            return empty()
        case ("GET", "plotters", 1):
            return try json(ItemList(items: plotters.filter { $0.customerId == id }.map(\.record)))
        case ("POST", "plotters", 1):
            return try addPlotter(request, session)
        case ("PATCH", "plotters", 2):
            guard let index = plotters.firstIndex(where: { $0.customerId == id && $0.record.id == path[1] }) else { throw notFound() }
            let body: [String: String] = try decode(request)
            plotters[index].record.nickname = try name(body["nickname"], what: "plotter")
            return try json(plotters[index].record)
        case ("DELETE", "plotters", 2):
            guard let index = plotters.firstIndex(where: { $0.customerId == id && $0.record.id == path[1] }) else { throw notFound() }
            let removed = plotters.remove(at: index)
            log("plotter_removed", for: id, session: session.id, detail: removed.record.nickname)
            return empty()
        case ("GET", "entitlements", 1):
            return try json(ItemList(items: entitlements.filter { $0.customerId == id }.map(\.record)))
        case ("POST", "entitlements", 2) where path[1] == "app-store":
            return try verifyPurchase(request, session)
        case ("GET", "consents", 1):
            return try json(ItemList(items: consents.filter { $0.customerId == id }.map(\.record)))
        case ("GET", "ai", 1):
            return try json(allowance(of: id))
        case ("POST", "ai", 2) where path[1] == "messages":
            return try askAI(request, session)
        case ("GET", "security-events", 1):
            let own = events.filter { $0.customerId == id }.map(\.record)
            return try json(ItemList(items: Array(own.reversed().prefix(50))))
        default:
            throw Failure(status: 404, code: "not_found", message: "No such call.")
        }
    }

    // MARK: Signing in

    private func startEmail(_ request: AccountHTTPRequest) throws -> AccountHTTPResponse {
        let body: AccountAPI.EmailStart = try decode(request)
        let email = body.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard AccountService.looksLikeEmail(email) else {
            throw Failure(status: 422, code: "validation_failed", message: "Enter an email address, like name@example.com.")
        }
        let recent = challenges.values.filter { $0.email == email && $0.createdAt > clock.addingTimeInterval(-3600) }
        if recent.count >= _settings.maxCodesPerHour {
            let oldest = recent.map(\.createdAt).min() ?? clock
            let wait = Int(oldest.addingTimeInterval(3600).timeIntervalSince(clock).rounded(.up))
            throw Failure(status: 429, code: "rate_limited", message: "Too many codes asked for.", retryAfter: max(wait, 1))
        }
        // The same answer whether or not the address has an account.
        let challenge = ChallengeRecord(
            id: newID("chl"), email: email, code: _codeGenerator(), purpose: body.purpose,
            createdAt: clock, expiresAt: clock.addingTimeInterval(_settings.codeLifetime)
        )
        challenges[challenge.id] = challenge
        mail.append(Mail(to: email, code: challenge.code, purpose: body.purpose))
        return try json(
            EmailChallenge(challengeId: challenge.id, expiresAt: challenge.expiresAt, resendAfter: _settings.resendAfter),
            status: 202
        )
    }

    private func verifyEmail(_ request: AccountHTTPRequest) throws -> AccountHTTPResponse {
        let body: AccountAPI.EmailVerify = try decode(request)
        guard var challenge = challenges[body.challengeId], !challenge.used, challenge.expiresAt > clock else {
            throw Failure(status: 410, code: "code_expired", message: "That code can no longer be used.")
        }
        guard challenge.attempts < _settings.maxCodeAttempts else {
            throw Failure(status: 429, code: "too_many_attempts", message: "Too many wrong codes. Ask for a new one.")
        }
        guard Self.sameCode(challenge.code, body.code) else {
            challenge.attempts += 1
            challenges[challenge.id] = challenge
            if let existing = customerID(forEmail: challenge.email) {
                log("sign_in_failed", for: existing, session: nil)
            }
            throw Failure(status: 400, code: "code_invalid", message: "That code is not right.")
        }
        challenge.used = true
        challenges[challenge.id] = challenge

        var isNew = false
        let customerId: String
        if let existing = customerID(forEmail: challenge.email) {
            customerId = existing
            touchIdentity(.email, of: customerId)
        } else {
            isNew = true
            customerId = createCustomer(
                profile: CustomerProfile(email: challenge.email, emailVerified: true, language: body.client.locale),
                identity: AuthIdentity(id: newID("idn"), provider: .email, label: challenge.email, addedAt: clock, lastUsedAt: clock),
                appleSubject: nil, policies: body.acceptedPolicies
            )
        }
        if challenge.purpose == .recovery, body.revokeOtherSessions {
            for other in sessions.values where other.customerId == customerId && status(of: other) == .active {
                end(other.id, as: .revoked)
            }
            log("sessions_revoked", for: customerId, session: nil)
        }
        return try json(signIn(customerId, provider: .email, client: body.client, isNew: isNew))
    }

    private func signInWithApple(_ request: AccountHTTPRequest) throws -> AccountHTTPResponse {
        let body: AccountAPI.AppleSignIn = try decode(request)
        guard let identity = _appleVerifier?(body.credential) else {
            throw Failure(status: 400, code: "apple_token_invalid", message: "Apple did not confirm this sign-in. Try again.")
        }
        var isNew = false
        let customerId: String
        if let existing = customers.values.first(where: { $0.appleSubject == identity.subject })?.customer.id {
            customerId = existing
            touchIdentity(.apple, of: customerId)
        } else if let email = identity.email?.lowercased(), let existing = customerID(forEmail: email) {
            // Apple vouches for the address, so the Apple ID joins the account that owns it.
            customerId = existing
            customers[existing]?.appleSubject = identity.subject
            customers[existing]?.customer.identities.append(
                AuthIdentity(id: newID("idn"), provider: .apple, label: "Apple ID", addedAt: clock, lastUsedAt: clock)
            )
        } else {
            isNew = true
            let email = identity.email?.lowercased()
            customerId = createCustomer(
                profile: CustomerProfile(
                    firstName: body.credential.firstName ?? "", lastName: body.credential.lastName ?? "",
                    email: email, emailVerified: email != nil, language: body.client.locale
                ),
                identity: AuthIdentity(id: newID("idn"), provider: .apple, label: "Apple ID", addedAt: clock, lastUsedAt: clock),
                appleSubject: identity.subject, policies: body.acceptedPolicies
            )
        }
        return try json(signIn(customerId, provider: .apple, client: body.client, isNew: isNew))
    }

    private func refresh(_ request: AccountHTTPRequest) throws -> AccountHTTPResponse {
        let body: AccountAPI.Refresh = try decode(request)
        if var reused = sessions.values.first(where: { $0.spentRefreshTokens.contains(body.refreshToken) }) {
            // A refresh token is used once. Seeing one again means it was copied.
            if reused.ended == nil {
                reused.ended = .revoked
                sessions[reused.id] = reused
                log("refresh_token_reused", for: reused.customerId, session: reused.id)
            }
            throw Failure(status: 401, code: "session_revoked", message: "This session was ended.")
        }
        guard var session = sessions.values.first(where: { $0.refreshToken == body.refreshToken }) else {
            throw Failure(status: 401, code: "unauthorized", message: "Sign in again.")
        }
        switch status(of: session) {
        case .revoked:
            throw Failure(status: 401, code: "session_revoked", message: "This session was ended.")
        case .signedOut, .expired:
            throw Failure(status: 401, code: "unauthorized", message: "Sign in again.")
        case .active:
            break
        }
        session.spentRefreshTokens.append(session.refreshToken)
        session.accessToken = newToken("at")
        session.refreshToken = newToken("rt")
        session.accessExpiresAt = clock.addingTimeInterval(_settings.accessTokenLifetime)
        session.refreshExpiresAt = clock.addingTimeInterval(_settings.refreshTokenLifetime)
        session.lastUsedAt = clock
        sessions[session.id] = session
        return try json(tokens(of: session))
    }

    private func signIn(_ customerId: String, provider: IdentityProvider, client: ClientInfo, isNew: Bool) throws -> SignInResult {
        let session = SessionRecord(
            id: newID("ses"), customerId: customerId, provider: provider, platform: client.platform,
            appVersion: client.appVersion, installationId: client.installationId,
            createdAt: clock, lastUsedAt: clock,
            accessToken: newToken("at"), accessExpiresAt: clock.addingTimeInterval(_settings.accessTokenLifetime),
            refreshToken: newToken("rt"), refreshExpiresAt: clock.addingTimeInterval(_settings.refreshTokenLifetime)
        )
        sessions[session.id] = session
        touchDevice(of: session)
        useProduct(client.productId, by: customerId)
        log("sign_in", for: customerId, session: session.id, detail: deviceName(of: session) ?? client.platform.title)
        return SignInResult(tokens: tokens(of: session), customer: try customer(customerId), isNewAccount: isNew)
    }

    private func createCustomer(
        profile: CustomerProfile, identity: AuthIdentity, appleSubject: String?, policies: AcceptedPolicies
    ) -> String {
        let id = newID("cus")
        customers[id] = CustomerRecord(
            customer: Customer(id: id, createdAt: clock, profile: profile, identities: [identity]),
            appleSubject: appleSubject
        )
        record(consent: "terms_of_service", granted: true, version: policies.terms, for: id)
        record(consent: "privacy_policy", granted: true, version: policies.privacy, for: id)
        log("account_created", for: id, session: nil)
        return id
    }

    /// The session a request's token belongs to, if the token still works.
    private func authenticate(_ request: AccountHTTPRequest) throws -> SessionRecord {
        let header = request.headers.first { $0.key.lowercased() == "authorization" }?.value ?? ""
        guard header.hasPrefix("Bearer ") else {
            throw Failure(status: 401, code: "unauthorized", message: "Sign in first.")
        }
        let token = String(header.dropFirst("Bearer ".count))
        guard var session = sessions.values.first(where: { $0.accessToken == token }) else {
            throw Failure(status: 401, code: "unauthorized", message: "Sign in again.")
        }
        switch status(of: session) {
        case .revoked:
            throw Failure(status: 401, code: "session_revoked", message: "This session was ended.")
        case .signedOut, .expired:
            throw Failure(status: 401, code: "unauthorized", message: "Sign in again.")
        case .active:
            break
        }
        guard session.accessExpiresAt > clock else {
            throw Failure(status: 401, code: "token_expired", message: "Renew the access token.")
        }
        session.lastUsedAt = clock
        sessions[session.id] = session
        touchDevice(of: session)
        return session
    }

    // MARK: Profile

    private func updateProfile(_ request: AccountHTTPRequest, _ session: SessionRecord) throws -> AccountHTTPResponse {
        let patch: ProfilePatch = try decode(request)
        let id = session.customerId
        guard var profile = customers[id]?.customer.profile else { throw notFound() }
        for value in [patch.firstName, patch.lastName, patch.displayName] {
            if let value, value.count > 80 {
                throw Failure(status: 422, code: "validation_failed", message: "Names can be up to 80 characters.")
            }
        }
        if let country = patch.country, !country.isEmpty {
            guard country.count == 2, country.allSatisfy({ $0.isLetter && $0.isASCII }) else {
                throw Failure(status: 422, code: "validation_failed", message: "Country must be a two-letter code.")
            }
        }
        if let language = patch.language, language.count > 35 {
            throw Failure(status: 422, code: "validation_failed", message: "That language is not recognised.")
        }
        if let value = patch.firstName { profile.firstName = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let value = patch.lastName { profile.lastName = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let value = patch.displayName { profile.displayName = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let value = patch.country { profile.country = value.isEmpty ? nil : value.uppercased() }
        if let value = patch.language { profile.language = value.isEmpty ? nil : value }
        if let wanted = patch.communication {
            let before = profile.communication
            if wanted.productUpdates != before.productUpdates {
                record(consent: "product_updates", granted: wanted.productUpdates, version: nil, for: id)
            }
            if wanted.tipsAndTutorials != before.tipsAndTutorials {
                record(consent: "tips_and_tutorials", granted: wanted.tipsAndTutorials, version: nil, for: id)
            }
            if wanted.offers != before.offers {
                record(consent: "offers", granted: wanted.offers, version: nil, for: id)
            }
            profile.communication = wanted
        }
        customers[id]?.customer.profile = profile
        log("profile_updated", for: id, session: session.id)
        return try json(customer(id))
    }

    private func profileImage(_ method: String, _ request: AccountHTTPRequest, _ session: SessionRecord) throws -> AccountHTTPResponse {
        let id = session.customerId
        switch method {
        case "GET":
            guard let image = customers[id]?.image else { throw notFound() }
            return AccountHTTPResponse(status: 200, headers: ["Content-Type": image.contentType], body: image.data)
        case "PUT":
            let type = request.headers.first { $0.key.lowercased() == "content-type" }?.value ?? ""
            guard type == "image/jpeg" || type == "image/png" else {
                throw Failure(status: 422, code: "validation_failed", message: "The picture must be a JPEG or a PNG.")
            }
            guard let data = request.body, !data.isEmpty, data.count <= AccountAPI.maxProfileImageBytes else {
                throw Failure(status: 413, code: "too_large", message: "That picture is too large. Choose one under 1 MB.")
            }
            customers[id]?.image = StoredImage(data: data, contentType: type)
            customers[id]?.customer.profile.imageVersion = newID("img")
            return try json(customer(id))
        case "DELETE":
            customers[id]?.image = nil
            customers[id]?.customer.profile.imageVersion = nil
            return try json(customer(id))
        default:
            throw Failure(status: 404, code: "not_found", message: "No such call.")
        }
    }

    private func export(_ session: SessionRecord) throws -> AccountExport {
        let id = session.customerId
        return AccountExport(
            exportedAt: clock,
            customer: try customer(id),
            devices: deviceList(session),
            sessions: sessionList(session),
            plotters: plotters.filter { $0.customerId == id }.map(\.record),
            entitlements: entitlements.filter { $0.customerId == id }.map(\.record),
            consents: consents.filter { $0.customerId == id }.map(\.record),
            securityEvents: events.filter { $0.customerId == id }.map(\.record)
        )
    }

    private func deleteAccount(_ request: AccountHTTPRequest, _ session: SessionRecord) throws -> AccountHTTPResponse {
        let body: AccountAPI.Deletion = try decode(request)
        guard body.confirmation == AccountAPI.deletionConfirmation else {
            throw Failure(status: 400, code: "confirmation_required", message: "Deleting an account needs its confirmation.")
        }
        if let limit = _settings.deletionNeedsSignInWithin, session.createdAt < clock.addingTimeInterval(-limit) {
            throw Failure(status: 403, code: "recent_sign_in_required", message: "Sign in again before deleting the account.")
        }
        let id = session.customerId
        // Every session stops working at once, on every device.
        sessions = sessions.filter { $0.value.customerId != id }
        devices = devices.filter { $0.value.customerId != id }
        plotters.removeAll { $0.customerId == id }
        entitlements.removeAll { $0.customerId == id }
        consents.removeAll { $0.customerId == id }
        events.removeAll { $0.customerId == id }
        // What the account asked of the AI goes too. The month's spend is the service's own.
        aiMeters[id] = nil
        aiGrants = aiGrants.filter { $0.value.customerId != id }
        customers[id] = nil
        // Kept: that an account was deleted, and when. Nothing that says whose.
        events.append(Owned(
            customerId: newID("deleted"),
            record: SecurityAuditEvent(id: newID("evt"), kind: "account_deleted", occurredAt: clock)
        ))
        return empty()
    }

    // MARK: Devices and sessions

    private func registerDevice(installationId: String, _ request: AccountHTTPRequest, _ session: SessionRecord) throws -> AccountHTTPResponse {
        // A copy of the app can list itself, and nothing else.
        guard installationId == session.installationId else {
            throw Failure(status: 403, code: "forbidden", message: "A device can only register itself.")
        }
        let descriptor: DeviceDescriptor = try decode(request)
        let deviceName = try name(descriptor.name, what: "device")
        let id = session.customerId
        if var existing = devices.values.first(where: { $0.customerId == id && $0.installationId == installationId }) {
            existing.name = deviceName
            existing.platform = descriptor.platform
            existing.model = descriptor.model
            existing.osVersion = descriptor.osVersion
            existing.appVersion = descriptor.appVersion
            existing.lastAuthenticatedAt = clock
            devices[existing.id] = existing
            return try json(view(of: existing, for: session))
        }
        guard devices.values.filter({ $0.customerId == id }).count < _settings.maxDevices else {
            throw Failure(status: 409, code: "limit_reached", message: "This account has as many devices as it can hold. Remove one first.")
        }
        let device = DeviceRecord(
            id: newID("dev"), customerId: id, installationId: installationId, name: deviceName,
            platform: descriptor.platform, model: descriptor.model.map { String($0.prefix(40)) },
            osVersion: String(descriptor.osVersion.prefix(40)), appVersion: String(descriptor.appVersion.prefix(40)),
            registeredAt: clock, lastAuthenticatedAt: clock
        )
        devices[device.id] = device
        log("device_registered", for: id, session: session.id, detail: device.name)
        return try json(view(of: device, for: session), status: 201)
    }

    private func renameDevice(_ deviceId: String, _ request: AccountHTTPRequest, _ session: SessionRecord) throws -> AccountHTTPResponse {
        var device = try ownedDevice(deviceId, session.customerId)
        let body: AccountAPI.Rename = try decode(request)
        device.name = try name(body.name, what: "device")
        devices[device.id] = device
        log("device_renamed", for: session.customerId, session: session.id, detail: device.name)
        return try json(view(of: device, for: session))
    }

    /// Another customer's device is answered exactly as one that does not exist.
    private func ownedDevice(_ deviceId: String, _ customerId: String) throws -> DeviceRecord {
        guard let device = devices[deviceId], device.customerId == customerId else { throw notFound() }
        return device
    }

    private func deviceList(_ session: SessionRecord) -> [RegisteredDevice] {
        devices.values
            .filter { $0.customerId == session.customerId }
            .map { view(of: $0, for: session) }
            .sorted { ($0.isCurrent ? 0 : 1, $0.registeredAt, $0.id) < ($1.isCurrent ? 0 : 1, $1.registeredAt, $1.id) }
    }

    private func view(of device: DeviceRecord, for session: SessionRecord) -> RegisteredDevice {
        let own = sessions.values.filter { $0.customerId == device.customerId && $0.installationId == device.installationId }
        let sessionStatus: DeviceSessionStatus
        if own.contains(where: { status(of: $0) == .active }) {
            sessionStatus = .active
        } else if let last = own.max(by: { $0.lastUsedAt < $1.lastUsedAt }) {
            switch status(of: last) {
            case .revoked: sessionStatus = .revoked
            case .expired: sessionStatus = .expired
            default: sessionStatus = .signedOut
            }
        } else {
            sessionStatus = .signedOut
        }
        return RegisteredDevice(
            id: device.id, installationId: device.installationId, name: device.name, platform: device.platform,
            model: device.model, osVersion: device.osVersion, appVersion: device.appVersion,
            registeredAt: device.registeredAt, lastAuthenticatedAt: device.lastAuthenticatedAt,
            sessionStatus: sessionStatus, isCurrent: device.installationId == session.installationId
        )
    }

    private func sessionList(_ session: SessionRecord) -> [AuthSession] {
        sessions.values
            .filter { $0.customerId == session.customerId && status(of: $0) == .active }
            .map { record in
                let device = devices.values.first {
                    $0.customerId == record.customerId && $0.installationId == record.installationId
                }
                return AuthSession(
                    id: record.id, provider: record.provider, platform: record.platform, appVersion: record.appVersion,
                    deviceId: device?.id, deviceName: device?.name, createdAt: record.createdAt,
                    lastUsedAt: record.lastUsedAt, expiresAt: record.refreshExpiresAt,
                    status: .active, isCurrent: record.id == session.id
                )
            }
            .sorted { ($0.isCurrent ? 0 : 1, $1.lastUsedAt, $0.id) < ($1.isCurrent ? 0 : 1, $0.lastUsedAt, $1.id) }
    }

    private func status(of session: SessionRecord) -> SessionStatus {
        if let ended = session.ended { return ended }
        return session.refreshExpiresAt <= clock ? .expired : .active
    }

    private func end(_ sessionId: String, as status: SessionStatus) {
        guard var session = sessions[sessionId], session.ended == nil else { return }
        session.ended = status
        sessions[sessionId] = session
    }

    private func endSessions(ofCustomer customerId: String, installationId: String) {
        for session in sessions.values where session.customerId == customerId && session.installationId == installationId {
            end(session.id, as: .revoked)
        }
    }

    /// A device record outlives its sessions: it remembers when it was last signed in.
    private func touchDevice(of session: SessionRecord) {
        guard let device = devices.values.first(where: {
            $0.customerId == session.customerId && $0.installationId == session.installationId
        }) else { return }
        devices[device.id]?.lastAuthenticatedAt = clock
        devices[device.id]?.appVersion = session.appVersion
    }

    private func deviceName(of session: SessionRecord) -> String? {
        devices.values.first { $0.customerId == session.customerId && $0.installationId == session.installationId }?.name
    }

    // MARK: Plotters and purchases

    private func addPlotter(_ request: AccountHTTPRequest, _ session: SessionRecord) throws -> AccountHTTPResponse {
        let draft: PlotterDraft = try decode(request)
        let id = session.customerId
        guard plotters.filter({ $0.customerId == id }).count < _settings.maxPlotters else {
            throw Failure(status: 409, code: "limit_reached", message: "This account has as many plotters as it can hold. Remove one first.")
        }
        guard (1...5000).contains(draft.travelXMm), (1...5000).contains(draft.travelYMm),
              draft.penLift == "motor" || draft.penLift == "servo" else {
            throw Failure(status: 422, code: "validation_failed", message: "That plotter's size or pen lift is not valid.")
        }
        let model = try name(draft.model, what: "plotter model")
        let known = Self.supportedPlotterModels.contains(model.lowercased())
        let record = PlotterProfileRecord(
            id: newID("plt"), nickname: try name(draft.nickname, what: "plotter"), model: model,
            controller: draft.controller.map { String($0.prefix(40)) },
            travelXMm: draft.travelXMm, travelYMm: draft.travelYMm, penLift: draft.penLift,
            compatibility: PlotterCompatibility(
                status: known ? .supported : .unverified,
                note: known ? nil : "Penlift has not been checked with this model. GRBL plotters usually work."
            ),
            addedAt: clock
        )
        plotters.append(Owned(customerId: id, record: record))
        log("plotter_added", for: id, session: session.id, detail: record.nickname)
        return try json(record, status: 201)
    }

    private func verifyPurchase(_ request: AccountHTTPRequest, _ session: SessionRecord) throws -> AccountHTTPResponse {
        let body: AccountAPI.AppStoreTransaction = try decode(request)
        guard let purchase = _appStoreVerifier?(body.signedAppTransaction) else {
            throw Failure(status: 422, code: "purchase_not_verified", message: "Apple did not confirm this purchase.")
        }
        let id = session.customerId
        let entitlement = PurchaseEntitlement(
            id: newID("ent"), productId: body.productId, status: .verified,
            originalPurchaseDate: purchase.originalPurchaseDate, originalAppVersion: purchase.originalAppVersion,
            environment: purchase.environment, verifiedAt: clock
        )
        if let index = entitlements.firstIndex(where: {
            $0.customerId == id && $0.record.productId == body.productId && $0.record.source == "app_store"
        }) {
            var updated = entitlement
            updated.id = entitlements[index].record.id
            entitlements[index].record = updated
            return try json(updated)
        }
        entitlements.append(Owned(customerId: id, record: entitlement))
        log("purchase_verified", for: id, session: session.id)
        return try json(entitlement, status: 201)
    }

    // MARK: Penlift's AI

    private func meter(of customerId: String) -> AIMeter {
        let day = AICalendar.day(clock), month = AICalendar.month(clock)
        var meter = aiMeters[customerId] ?? AIMeter(day: day, dayCount: 0, month: month, monthCount: 0)
        if meter.day != day { meter.day = day; meter.dayCount = 0 }
        if meter.month != month { meter.month = month; meter.monthCount = 0 }
        return meter
    }

    private func allowance(of customerId: String) -> AIAllowance {
        let limits = _settings.ai
        let used = meter(of: customerId)
        var answer = AIAllowance(
            available: true, dailyLimit: limits.dailyRequests, dailyUsed: used.dayCount,
            monthlyLimit: limits.monthlyRequests, monthlyUsed: used.monthCount
        )
        if !(_aiConfigured || _aiUpstream != nil) {
            answer.available = false
            answer.reason = "not_configured"
        } else if (aiSpend[used.month] ?? 0) >= limits.monthlyCeilingUSD {
            answer.available = false
            answer.reason = "paused"
            answer.resetsAt = AICalendar.nextMonth(after: clock)
        } else if used.monthCount >= limits.monthlyRequests {
            answer.available = false
            answer.reason = "allowance_used"
            answer.resetsAt = AICalendar.nextMonth(after: clock)
        } else if used.dayCount >= limits.dailyRequests {
            answer.available = false
            answer.reason = "allowance_used"
            answer.resetsAt = AICalendar.nextDay(after: clock)
        }
        return answer
    }

    /// Checks a request and counts it against the account. Throws what to answer instead.
    private func grantAI(_ request: AccountHTTPRequest, _ session: SessionRecord) throws -> AIGrant {
        let asked: AIMessagesRequest = try decode(request)
        switch AIRules.check(asked, settings: _settings.ai) {
        case .invalid(let message):
            throw Failure(status: 422, code: "validation_failed", message: message)
        case .tooLarge(let message):
            throw Failure(status: 413, code: "too_large", message: message)
        case nil:
            break
        }
        let id = session.customerId
        let state = allowance(of: id)
        if !state.available {
            let wait = state.resetsAt.map { max(Int($0.timeIntervalSince(clock).rounded(.up)), 1) }
            switch state.reason {
            case "not_configured":
                throw Failure(status: 503, code: "ai_not_configured", message: "Penlift's AI is not set up yet. Use your own key for now.")
            case "paused":
                throw Failure(
                    status: 503, code: "ai_paused",
                    message: "Penlift's AI is resting until next month. Use your own key until then.", retryAfter: wait
                )
            default:
                let whole = state.monthlyUsed >= state.monthlyLimit
                throw Failure(
                    status: 409, code: "ai_allowance_used",
                    message: whole
                        ? "You have used this month's \(state.monthlyLimit) AI requests. They come back next month."
                        : "You have used today's \(state.dailyLimit) AI requests. They come back tomorrow.",
                    retryAfter: wait
                )
            }
        }
        guard let body = try? AIRules.upstreamBody(for: asked) else {
            throw Failure(status: 500, code: "server_error", message: "The request could not be written.")
        }
        var used = meter(of: id)
        used.dayCount += 1
        used.monthCount += 1
        aiMeters[id] = used
        // A request that was never closed, because the service stopped, is forgotten after an hour.
        aiGrants = aiGrants.filter { $0.value.startedAt > clock.addingTimeInterval(-3600) }
        let grant = AIGrant(id: newID("aig"), upstreamBody: body)
        aiGrants[grant.id] = AIGrantRecord(customerId: id, day: used.day, month: used.month, startedAt: clock)
        return grant
    }

    /// For a service that streams Claude's answer: checks the sign-in and the request,
    /// counts it, and hands back what to send to Claude. Close it with `finishAI`.
    public func beginAI(_ request: AccountHTTPRequest) -> AIBegin {
        lock.withLock {
            do {
                return .granted(try grantAI(request, try authenticate(request)))
            } catch let failure as Failure {
                return .refused(answer(failure))
            } catch {
                return .refused(answer(Failure(status: 500, code: "server_error", message: "The request could not be handled.")))
            }
        }
    }

    /// Closes a request with what it used. With no usage, nothing came back from Claude
    /// and the request is given back to the account.
    public func finishAI(_ grant: AIGrant, usage: AIUsage?) {
        lock.withLock {
            guard let record = aiGrants.removeValue(forKey: grant.id) else { return }
            if let usage {
                aiSpend[record.month, default: 0] += usage.costUSD(_settings.ai)
            } else if var used = aiMeters[record.customerId] {
                if used.day == record.day { used.dayCount = max(used.dayCount - 1, 0) }
                if used.month == record.month { used.monthCount = max(used.monthCount - 1, 0) }
                aiMeters[record.customerId] = used
            }
        }
    }

    private func askAI(_ request: AccountHTTPRequest, _ session: SessionRecord) throws -> AccountHTTPResponse {
        let grant = try grantAI(request, session)
        guard let upstream = _aiUpstream else {
            finishAI(grant, usage: nil)
            throw Failure(status: 503, code: "ai_unavailable", message: "Penlift's AI is busy. Try again in a moment.")
        }
        let reply = upstream(grant.upstreamBody)
        guard reply.status == 200 else {
            finishAI(grant, usage: nil)
            throw Failure(status: 503, code: "ai_unavailable", message: "Penlift's AI is busy. Try again in a moment.")
        }
        var meter = AIUsageMeter()
        for line in String(decoding: reply.body, as: UTF8.self).split(whereSeparator: \.isNewline) {
            meter.read(line: String(line))
        }
        finishAI(grant, usage: meter.usage ?? AIUsage(inputTokens: 0, outputTokens: 0))
        return AccountHTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream"], body: reply.body)
    }

    // MARK: Small parts

    private func customer(_ id: String) throws -> Customer {
        guard let record = customers[id] else { throw notFound() }
        return record.customer
    }

    private func customerID(forEmail email: String) -> String? {
        customers.values.first { $0.customer.profile.email == email && $0.customer.profile.emailVerified }?.customer.id
    }

    private func touchIdentity(_ provider: IdentityProvider, of customerId: String) {
        guard let index = customers[customerId]?.customer.identities.firstIndex(where: { $0.provider == provider }) else { return }
        customers[customerId]?.customer.identities[index].lastUsedAt = clock
    }

    private func useProduct(_ productId: String, by customerId: String) {
        guard var products = customers[customerId]?.customer.products else { return }
        if let index = products.firstIndex(where: { $0.productId == productId }) {
            products[index].lastUsedAt = clock
        } else {
            let name = productId == Product.penlift.id ? Product.penlift.name : productId
            products.append(ProductAssociation(productId: productId, productName: name, firstUsedAt: clock, lastUsedAt: clock))
        }
        customers[customerId]?.customer.products = products
    }

    private func record(consent kind: String, granted: Bool, version: String?, for customerId: String) {
        consents.append(Owned(customerId: customerId, record: ConsentRecord(
            id: newID("con"), kind: kind, granted: granted, policyVersion: version, recordedAt: clock
        )))
    }

    private func log(_ kind: String, for customerId: String, session: String?, detail: String? = nil) {
        events.append(Owned(customerId: customerId, record: SecurityAuditEvent(
            id: newID("evt"), kind: kind, occurredAt: clock, sessionId: session, detail: detail
        )))
    }

    private func tokens(of session: SessionRecord) -> SessionTokens {
        SessionTokens(
            sessionId: session.id, accessToken: session.accessToken,
            accessTokenExpiresAt: session.accessExpiresAt, refreshToken: session.refreshToken
        )
    }

    private func name(_ value: String?, what: String) throws -> String {
        let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 60 else {
            throw Failure(status: 422, code: "validation_failed", message: "Give the \(what) a name of up to 60 characters.")
        }
        return trimmed
    }

    private func notFound() -> Failure {
        Failure(status: 404, code: "not_found", message: "That is not on this account.")
    }

    private func newID(_ prefix: String) -> String {
        counter += 1
        let random = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)
        return "\(prefix)_\(random)\(counter)"
    }

    private func newToken(_ prefix: String) -> String {
        "\(prefix)_" + (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// Compares every character whatever the first difference, as a service should.
    private static func sameCode(_ expected: String, _ given: String) -> Bool {
        let a = Array(expected.utf8), b = Array(given.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        return difference == 0
    }

    private func decode<Body: Decodable>(_ request: AccountHTTPRequest) throws -> Body {
        guard let data = request.body, let body = try? AccountJSON.decoder().decode(Body.self, from: data) else {
            throw Failure(status: 400, code: "bad_request", message: "The request could not be read.")
        }
        return body
    }

    private func json<Body: Encodable>(_ body: Body, status: Int = 200) throws -> AccountHTTPResponse {
        guard let data = try? AccountJSON.encoder().encode(body) else {
            throw Failure(status: 500, code: "server_error", message: "The answer could not be written.")
        }
        return AccountHTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: data)
    }

    private func empty() -> AccountHTTPResponse {
        AccountHTTPResponse(status: 204)
    }
}
