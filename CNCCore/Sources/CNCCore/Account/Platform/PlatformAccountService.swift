import Foundation

/// Reading the Sasan Platform's answers. It writes dates as JavaScript does, with
/// fractions of a second, which the plain ISO 8601 reader refuses.
public enum PlatformJSON {
    public static func date(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: text)
    }

    /// For answers read into Penlift's own types: snake_case keys, either kind of date.
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = date(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a date: \(text)"))
            }
            return date
        }
        return decoder
    }

    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func body(_ fields: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data("{}".utf8)
    }
}

/// Penlift accounts on the Sasan Platform, the Software Business OS back end.
///
/// A customer has an email address and a password, and confirms the address with a link
/// before the first sign-in. Signing in returns one session token, kept in the keychain
/// and sent as a bearer token; it lasts thirty days from its last use. Each sign-in is
/// registered as one device of the product. Penlift's AI is a second service that takes
/// the same token.
///
/// The contract is the platform's `openapi.json`, under `/v1/customer`.
public actor PlatformAccountService: AccountBackend {
    /// The platform's own limits on a password.
    public static let shortestPassword = 12
    public static let longestPassword = 128

    private let api: AccountAPIClient
    private let ai: AccountAPIClient?
    private let product: String
    private let store: AccountCredentialStore
    private let installation: InstallationIdentityStore
    private let now: @Sendable () -> Date

    private var credentials: AccountCredentials?
    private var lastSignOut: SignOutReason?

    public nonisolated let capabilities: AccountCapabilities

    /// - Parameters:
    ///   - api: The platform, for example `https://api.example.com`.
    ///   - ai: The service that answers for Penlift's AI, or nil when there is none.
    ///   - product: The product's public name on the platform.
    public init(
        api: AccountAPIClient,
        ai: AccountAPIClient?,
        product: String = "penlift",
        store: AccountCredentialStore,
        installation: InstallationIdentityStore,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.api = api
        self.ai = ai
        self.product = product
        self.store = store
        self.installation = installation
        self.now = now
        var abilities = AccountCapabilities(signInMethod: .password)
        abilities.changesPassword = true
        abilities.deletesAccount = true
        abilities.deletionAsksForPassword = true
        abilities.penliftAI = ai != nil
        capabilities = abilities
    }

    public var state: AccountState {
        if let credentials { return .signedIn(credentials.customer) }
        return .signedOut(lastSignOut)
    }

    @discardableResult
    public func restore() -> AccountState {
        credentials = store.load()
        return state
    }

    // MARK: What was typed

    /// What is wrong with a password, in words, or nil when the platform will take it.
    public static func passwordProblem(_ password: String) -> String? {
        if password.count < shortestPassword { return "Use at least \(shortestPassword) characters." }
        if password.count > longestPassword { return "Use at most \(longestPassword) characters." }
        return nil
    }

    private static func address(_ email: String) throws -> String {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard AccountService.looksLikeEmail(address) else {
            throw AccountError.invalid("Enter an email address, like name@example.com.")
        }
        return address
    }

    // MARK: Calls

    private func endpoint(_ method: String, _ path: String, _ fields: [String: Any]? = nil, auth: Bool = true) -> AccountEndpoint {
        AccountEndpoint(method, "/customer" + path, body: fields.map(PlatformJSON.body), auth: auth)
    }

    /// Sends a call and reads its answer as an object. An answer with no body is empty.
    private func send(
        _ endpoint: AccountEndpoint, token: String? = nil, signingIn: Bool = false, on client: AccountAPIClient? = nil
    ) async throws -> [String: Any] {
        let answer = try await (client ?? api).answer(endpoint, token: token)
        guard (200..<300).contains(answer.status) else {
            throw Self.failure(status: answer.status, headers: answer.headers, body: answer.body, signingIn: signingIn)
        }
        return PlatformJSON.object(answer.body) ?? [:]
    }

    /// A call that needs the sign-in. A sign-in the platform no longer takes is forgotten here.
    private func signedIn(_ endpoint: AccountEndpoint, on client: AccountAPIClient? = nil) async throws -> [String: Any] {
        guard let token = credentials?.tokens.accessToken else { throw AccountError.signedOut }
        do {
            return try await send(endpoint, token: token, on: client)
        } catch AccountError.sessionRevoked {
            forget(.revokedElsewhere)
            throw AccountError.sessionRevoked
        }
    }

    /// The platform's refusal as the app's error. It writes errors two ways: its own calls
    /// as `{"error": {"code", "message"}}`, and its sign-in library as `{"code", "message"}`.
    static func failure(status: Int, headers: [String: String], body: Data, signingIn: Bool) -> AccountError {
        let whole = PlatformJSON.object(body) ?? [:]
        let detail = whole["error"] as? [String: Any] ?? whole
        let code = (detail["code"] as? String ?? "").lowercased()
        let message = detail["message"] as? String
        switch (status, code) {
        case (_, "email_not_verified"):
            return .emailNotConfirmed
        case (_, "not_configured"):
            return .unavailable
        case (_, "user_already_exists"), (_, "user_already_exists_use_another_email"):
            return .invalid("That address already has an account. Sign in, or reset the password.")
        case (_, "invalid_token"), (_, "token_expired"):
            return .codeExpired
        case (_, "invalid_password"):
            return .wrongPassword
        case (401, _):
            // Asked without a sign-in, the only 401 is a wrong address or password.
            return signingIn ? .wrongPassword : .sessionRevoked
        case (429, _):
            let wait = headers.first { ["retry-after", "x-retry-after"].contains($0.key.lowercased()) }?.value
            return .rateLimited(retryAfter: wait.flatMap(Int.init))
        case (403, _):
            return .forbidden
        case (404, _):
            return .notFound
        case (400, _), (409, _), (413, _), (422, _):
            return .invalid(message ?? "The account service refused that.")
        default:
            return .server(status: status, code: code.isEmpty ? nil : code)
        }
    }

    // MARK: Making an account

    public func availability() async throws -> AccountAvailability {
        let status = try await send(endpoint("GET", "/status", auth: false))
        func on(_ key: String) -> Bool { status[key] as? String == "enabled" }
        return AccountAvailability(signIn: on("sign_in"), signUp: on("sign_up"), passwordRecovery: on("password_recovery"))
    }

    public func signUp(name: String, email: String, password: String) async throws {
        let shown = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shown.isEmpty, shown.count <= 80 else {
            throw AccountError.invalid("Enter your name, up to 80 characters.")
        }
        let address = try Self.address(email)
        if let problem = Self.passwordProblem(password) { throw AccountError.invalid(problem) }
        _ = try await send(
            endpoint("POST", "/auth/sign-up/email", ["name": shown, "email": address, "password": password], auth: false),
            signingIn: true
        )
    }

    public func resendConfirmation(email: String) async throws {
        let address = try Self.address(email)
        _ = try await send(endpoint("POST", "/auth/send-verification-email", ["email": address], auth: false), signingIn: true)
    }

    // MARK: Signing in and out

    @discardableResult
    public func signIn(email: String, password: String, device: DeviceDescriptor) async throws -> Customer {
        let address = try Self.address(email)
        guard !password.isEmpty else { throw AccountError.wrongPassword }
        let answer = try await send(
            endpoint("POST", "/auth/sign-in/email", ["email": address, "password": password], auth: false),
            signingIn: true
        )
        guard let token = answer["token"] as? String, !token.isEmpty else {
            throw AccountError.server(status: 200, code: "unreadable_answer")
        }
        do {
            // One sign-in is one device of the product: without it nothing else is allowed.
            _ = try await send(endpoint("POST", "/products/\(product)/devices", Self.fields(of: device, installation.installationId())), token: token)
            let customer = try Self.customer(try await send(endpoint("GET", "/me"), token: token))
            let fresh = AccountCredentials(
                tokens: SessionTokens(
                    sessionId: "", accessToken: token,
                    accessTokenExpiresAt: now().addingTimeInterval(30 * 24 * 60 * 60), refreshToken: ""
                ),
                customer: customer
            )
            guard store.save(fresh) else {
                // A sign-in that cannot be kept safely is not kept at all.
                throw AccountError.invalid("The sign-in could not be stored in the keychain on this device.")
            }
            credentials = fresh
            lastSignOut = nil
            return customer
        } catch {
            // Not left open on the platform when this copy could not finish with it.
            _ = try? await send(endpoint("POST", "/auth/sign-out", [:]), token: token)
            throw error
        }
    }

    public func signOut() async {
        if let token = credentials?.tokens.accessToken {
            _ = try? await send(endpoint("POST", "/auth/sign-out", [:]), token: token)
        }
        forget(.chosen)
    }

    private func forget(_ reason: SignOutReason) {
        credentials = nil
        store.clear()
        lastSignOut = reason
    }

    // MARK: Passwords

    public func requestPasswordReset(email: String) async throws {
        let address = try Self.address(email)
        _ = try await send(endpoint("POST", "/auth/request-password-reset", ["email": address], auth: false), signingIn: true)
    }

    public func resetPassword(code: String, newPassword: String) async throws {
        let token = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw AccountError.codeExpired }
        if let problem = Self.passwordProblem(newPassword) { throw AccountError.invalid(problem) }
        _ = try await send(
            endpoint("POST", "/auth/reset-password", ["token": token, "newPassword": newPassword], auth: false), signingIn: true
        )
    }

    public func changePassword(current: String, new: String, signOutOthers: Bool, device: DeviceDescriptor) async throws {
        guard var kept = credentials else { throw AccountError.signedOut }
        if let problem = Self.passwordProblem(new) { throw AccountError.invalid(problem) }
        let answer: [String: Any]
        do {
            answer = try await send(
                endpoint("POST", "/auth/change-password", [
                    "currentPassword": current, "newPassword": new, "revokeOtherSessions": signOutOthers,
                ]),
                token: kept.tokens.accessToken, signingIn: true
            )
        } catch AccountError.invalid {
            // The library answers a wrong current password as a bad request.
            throw AccountError.wrongPassword
        }
        // Ending the other sign-ins replaces this one's token, and the new sign-in takes
        // this copy's device over from the one that ended.
        if let token = answer["token"] as? String, !token.isEmpty {
            kept.tokens.accessToken = token
            guard store.save(kept) else {
                forget(.expired)
                throw AccountError.invalid("The password was changed, but the new sign-in could not be stored. Sign in again.")
            }
            credentials = kept
            _ = try? await send(
                endpoint("POST", "/products/\(product)/devices", Self.fields(of: device, installation.installationId())), token: token
            )
        }
    }

    // MARK: The account

    @discardableResult
    public func refreshCustomer() async throws -> Customer {
        let customer = try Self.customer(try await signedIn(endpoint("GET", "/me")))
        if var kept = credentials {
            kept.customer = customer
            credentials = kept
            _ = store.save(kept)
        }
        return customer
    }

    public func devices() async throws -> [RegisteredDevice] {
        let answer = try await signedIn(endpoint("GET", "/products/\(product)/devices"))
        return (answer["devices"] as? [[String: Any]] ?? []).compactMap(Self.device)
    }

    /// Ends that device's sign-in and takes it off the account.
    public func removeDevice(_ id: String) async throws {
        _ = try await signedIn(endpoint("DELETE", "/products/\(product)/devices/\(id)"))
    }

    public func entitlements() async throws -> [PurchaseEntitlement] {
        let answer = try await signedIn(endpoint("GET", "/products/\(product)/entitlements"))
        return (answer["entitlements"] as? [[String: Any]] ?? []).compactMap { Self.entitlement($0, product: product) }
    }

    // MARK: Deleting the account

    /// Deletes the account and everything the platform holds about it: every sign-in, the
    /// password, devices and purchase records. It cannot be undone. A wrong password is
    /// `wrongPassword`; after five tries in five minutes, right or wrong, `rateLimited`.
    public func deleteAccount(password: String) async throws {
        guard credentials != nil else { throw AccountError.signedOut }
        // An empty password is never right, and is not worth one of the five tries.
        guard !password.isEmpty else { throw AccountError.wrongPassword }
        _ = try await signedIn(endpoint("POST", "/me/delete", ["password": password]))
        forget(.accountDeleted)
    }

    // MARK: Penlift's AI

    public func aiAllowance() async throws -> AIAllowance {
        guard let ai else { throw AccountError.unavailable }
        guard let token = credentials?.tokens.accessToken else { throw AccountError.signedOut }
        let answer = try await ai.answer(endpoint("GET", "/products/\(product)/ai"), token: token)
        guard (200..<300).contains(answer.status) else {
            throw Self.failure(status: answer.status, headers: answer.headers, body: answer.body, signingIn: false)
        }
        guard let allowance = try? PlatformJSON.decoder().decode(AIAllowance.self, from: answer.body) else {
            throw AccountError.server(status: 200, code: "unreadable_answer")
        }
        return allowance
    }

    public func aiCall(kind: AIKind, turns: [ClaudeTurn]) async throws -> AccountHTTPRequest {
        guard let ai else { throw AccountError.unavailable }
        guard let token = credentials?.tokens.accessToken else { throw AccountError.signedOut }
        let body = try? AccountJSON.encoder().encode(AIMessagesRequest(kind: kind, turns: turns))
        var request = try ai.request(
            AccountEndpoint("POST", "/customer/products/\(product)/ai/messages", body: body), token: token
        )
        request.headers["Accept"] = "text/event-stream"
        return request
    }

    // MARK: Reading answers

    private static func fields(of device: DeviceDescriptor, _ installation: String) -> [String: Any] {
        let platform: String
        switch device.platform {
        case .mac: platform = "macos"
        case .ipad: platform = "ipados"
        case .iphone: platform = "ios"
        }
        let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            "installation_id": installation,
            "name": String((name.isEmpty ? device.platform.title : name).prefix(80)),
            "platform": platform,
            "app_version": String(device.appVersion.prefix(40)),
        ]
    }

    private static func when(_ value: Any?) -> Date? {
        (value as? String).flatMap(PlatformJSON.date)
    }

    static func customer(_ answer: [String: Any]) throws -> Customer {
        guard let fields = answer["customer"] as? [String: Any], let id = fields["id"] as? String,
              let email = fields["email"] as? String else {
            throw AccountError.server(status: 200, code: "unreadable_answer")
        }
        let created = when(fields["created_at"]) ?? Date(timeIntervalSince1970: 0)
        return Customer(
            id: id, createdAt: created,
            profile: CustomerProfile(displayName: fields["name"] as? String ?? "", email: email, emailVerified: true),
            identities: [AuthIdentity(id: "email", provider: .email, label: email, addedAt: created, lastUsedAt: nil)]
        )
    }

    static func device(_ fields: [String: Any]) -> RegisteredDevice? {
        guard let id = fields["id"] as? String, let name = fields["name"] as? String else { return nil }
        let platform: DevicePlatform
        switch fields["platform"] as? String {
        case "ios": platform = .iphone
        case "ipados": platform = .ipad
        default: platform = .mac
        }
        return RegisteredDevice(
            id: id, installationId: "", name: name, platform: platform, osVersion: "",
            appVersion: fields["app_version"] as? String ?? "",
            registeredAt: when(fields["created_at"]) ?? Date(timeIntervalSince1970: 0),
            lastAuthenticatedAt: when(fields["last_seen_at"]),
            sessionStatus: fields["status"] as? String == "active" ? .active : .signedOut,
            isCurrent: fields["current"] as? Bool ?? false
        )
    }

    static func entitlement(_ fields: [String: Any], product: String) -> PurchaseEntitlement? {
        guard let id = fields["id"] as? String else { return nil }
        return PurchaseEntitlement(
            id: id, productId: product, source: fields["source"] as? String ?? "app_store", status: .verified,
            originalPurchaseDate: when(fields["purchased_at"]), environment: fields["environment"] as? String,
            verifiedAt: when(fields["verified_at"])
        )
    }
}
