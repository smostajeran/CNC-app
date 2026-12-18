import Foundation

/// What a signed-in copy of the app keeps between launches: the session's tokens, and the
/// account as last seen, so the profile can be shown without the network.
public struct AccountCredentials: Codable, Equatable, Sendable {
    public var tokens: SessionTokens
    public var customer: Customer

    public init(tokens: SessionTokens, customer: Customer) {
        self.tokens = tokens
        self.customer = customer
    }
}

/// Where the credentials are kept. The app keeps them in the keychain; nothing here
/// may write them to a file, a preference or a log.
public protocol AccountCredentialStore: Sendable {
    func load() -> AccountCredentials?
    /// False when they could not be stored.
    func save(_ credentials: AccountCredentials) -> Bool
    func clear()
}

/// The identifier this copy of the app made for itself when it first needed one. It is a
/// random UUID: not a serial number, not a hardware address, not derived from the device.
public protocol InstallationIdentityStore: Sendable {
    func installationId() -> String
}

/// Credentials held in memory only, for the tests, the fixtures and the rehearsal.
public final class MemoryCredentialStore: AccountCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: AccountCredentials?
    /// Set to make the next saves fail, as a locked keychain would.
    public var refusesToSave = false

    public init(_ credentials: AccountCredentials? = nil) {
        self.credentials = credentials
    }

    public func load() -> AccountCredentials? {
        lock.withLock { credentials }
    }

    public func save(_ credentials: AccountCredentials) -> Bool {
        lock.withLock {
            guard !refusesToSave else { return false }
            self.credentials = credentials
            return true
        }
    }

    public func clear() {
        lock.withLock { credentials = nil }
    }
}

public final class MemoryInstallationIdentity: InstallationIdentityStore, @unchecked Sendable {
    private let id: String

    public init(_ id: String = UUID().uuidString.lowercased()) {
        self.id = id
    }

    public func installationId() -> String { id }
}

/// Why this copy of the app is no longer signed in.
public enum SignOutReason: Equatable, Sendable {
    /// The person chose Sign Out here.
    case chosen
    /// The session was ended from another device, or by the service.
    case revokedElsewhere
    /// The sign-in ran out.
    case expired
    /// The account was deleted.
    case accountDeleted
}

/// Whether there is a signed-in customer on this copy of the app.
public enum AccountState: Equatable, Sendable {
    case signedOut(SignOutReason?)
    case signedIn(Customer)

    public var customer: Customer? {
        if case .signedIn(let customer) = self { return customer }
        return nil
    }
}

/// Signing in and out, and everything a signed-in customer can do with their account.
///
/// It talks only to the account service's address. It never reads projects, artwork,
/// plotter connections or any other key, so it has none of them to send. While signed
/// out it sends nothing at all unless the person starts a sign-in.
public actor AccountService {
    private let api: AccountAPIClient
    private let store: AccountCredentialStore
    private let installation: InstallationIdentityStore
    private let appVersion: String
    private let platform: DevicePlatform
    private let locale: String?
    private let now: @Sendable () -> Date

    private var credentials: AccountCredentials?
    private var lastSignOut: SignOutReason?
    /// One renewal at a time: a second caller waits for the first one's tokens.
    private var renewal: Task<SessionTokens, Error>?

    public init(
        api: AccountAPIClient,
        store: AccountCredentialStore,
        installation: InstallationIdentityStore,
        appVersion: String,
        platform: DevicePlatform,
        locale: String? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.api = api
        self.store = store
        self.installation = installation
        self.appVersion = appVersion
        self.platform = platform
        self.locale = locale
        self.now = now
    }

    public var state: AccountState {
        if let credentials { return .signedIn(credentials.customer) }
        return .signedOut(lastSignOut)
    }

    public var installationId: String { installation.installationId() }

    public var currentSessionId: String? { credentials?.tokens.sessionId }

    private var client: ClientInfo {
        ClientInfo(appVersion: appVersion, platform: platform,
                   installationId: installation.installationId(), locale: locale)
    }

    // MARK: Signing in and out

    /// Picks up the sign-in kept from the last launch. Sends nothing.
    @discardableResult
    public func restore() -> AccountState {
        credentials = store.load()
        return state
    }

    public func startEmailSignIn(_ email: String, purpose: EmailChallengePurpose = .signIn) async throws -> EmailChallenge {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.looksLikeEmail(address) else {
            throw AccountError.invalid("Enter an email address, like name@example.com.")
        }
        return try await api.call(AccountAPI.startEmail(address, purpose: purpose, client: client))
    }

    /// Finishes an email sign-in with the code from the message.
    @discardableResult
    public func verifyEmail(
        _ challenge: EmailChallenge, code: String,
        policies: AcceptedPolicies = .current, revokeOtherSessions: Bool = false
    ) async throws -> SignInResult {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else { throw AccountError.codeInvalid }
        let result: SignInResult = try await api.call(AccountAPI.verifyEmail(
            challengeId: challenge.challengeId, code: digits, client: client,
            policies: policies, revokeOtherSessions: revokeOtherSessions
        ))
        try adopt(result)
        return result
    }

    @discardableResult
    public func signInWithApple(_ credential: AppleCredential, policies: AcceptedPolicies = .current) async throws -> SignInResult {
        let result: SignInResult = try await api.call(AccountAPI.signInWithApple(credential, client: client, policies: policies))
        try adopt(result)
        return result
    }

    /// Ends this session. The service is told if it can be reached; this copy of the app
    /// forgets the tokens either way. Nothing else on the device is touched.
    public func signOut() async {
        if credentials != nil {
            // Renews an access token that has run out first, so the service really ends the session.
            try? await perform(AccountAPI.signOut)
        }
        forget(.chosen)
    }

    private func adopt(_ result: SignInResult) throws {
        let fresh = AccountCredentials(tokens: result.tokens, customer: result.customer)
        guard store.save(fresh) else {
            // A sign-in that cannot be kept safely is not kept at all.
            throw AccountError.invalid("The sign-in could not be stored in the keychain on this device.")
        }
        credentials = fresh
        lastSignOut = nil
    }

    private func forget(_ reason: SignOutReason) {
        renewal?.cancel()
        renewal = nil
        credentials = nil
        store.clear()
        lastSignOut = reason
    }

    // MARK: Calls that need a signed-in customer

    /// Runs a call with the access token, renewing it first when it has run out, and
    /// once more if the service says it has. A session ended elsewhere signs this copy out.
    private func authorized<Answer: Sendable>(_ work: @Sendable (String) async throws -> Answer) async throws -> Answer {
        guard let current = credentials else { throw AccountError.signedOut }
        var token = current.tokens.accessToken
        if current.tokens.accessTokenExpiresAt <= now().addingTimeInterval(30) {
            token = try await renewTokens().accessToken
        }
        do {
            return try await work(token)
        } catch AccountError.signedOut {
            // The service no longer takes this access token; the refresh token may still be good.
            let renewed = try await renewTokens()
            do {
                return try await work(renewed.accessToken)
            } catch AccountError.signedOut {
                forget(.revokedElsewhere)
                throw AccountError.sessionRevoked
            } catch AccountError.sessionRevoked {
                forget(.revokedElsewhere)
                throw AccountError.sessionRevoked
            }
        } catch AccountError.sessionRevoked {
            forget(.revokedElsewhere)
            throw AccountError.sessionRevoked
        }
    }

    private func renewTokens() async throws -> SessionTokens {
        if let renewal { return try await renewal.value }
        guard let current = credentials else { throw AccountError.signedOut }
        let api = self.api
        let task = Task { () throws -> SessionTokens in
            try await api.call(AccountAPI.refresh(current.tokens.refreshToken), as: SessionTokens.self)
        }
        renewal = task
        defer { renewal = nil }
        do {
            let tokens = try await task.value
            guard var updated = credentials else { throw AccountError.signedOut }
            updated.tokens = tokens
            credentials = updated
            _ = store.save(updated)
            return tokens
        } catch AccountError.offline {
            // Not reachable: keep the sign-in for when it is.
            throw AccountError.offline
        } catch AccountError.sessionRevoked {
            forget(.revokedElsewhere)
            throw AccountError.sessionRevoked
        } catch AccountError.signedOut {
            forget(.expired)
            throw AccountError.signedOut
        }
    }

    private func call<Answer: Decodable & Sendable>(_ endpoint: AccountEndpoint, as type: Answer.Type = Answer.self) async throws -> Answer {
        let api = self.api
        return try await authorized { token in try await api.call(endpoint, token: token) }
    }

    private func perform(_ endpoint: AccountEndpoint) async throws {
        let api = self.api
        try await authorized { token in try await api.perform(endpoint, token: token) }
    }

    private func remember(_ customer: Customer) {
        guard var updated = credentials else { return }
        updated.customer = customer
        credentials = updated
        _ = store.save(updated)
    }

    // MARK: Penlift's AI

    public func aiAllowance() async throws -> AIAllowance {
        try await call(AccountAPI.aiAllowance)
    }

    /// The request that asks Penlift's AI, with a sign-in that is good now. The answer is
    /// a stream, so the app sends this itself and reads the lines as they come.
    public func aiCall(kind: AIKind, turns: [ClaudeTurn]) async throws -> AccountHTTPRequest {
        let api = self.api
        let endpoint = AccountAPI.aiMessages(AIMessagesRequest(kind: kind, turns: turns))
        var request = try await authorized { token in try api.request(endpoint, token: token) }
        request.headers["Accept"] = "text/event-stream"
        return request
    }

    // MARK: Profile

    /// The account as the service has it now.
    @discardableResult
    public func refreshCustomer() async throws -> Customer {
        let customer: Customer = try await call(AccountAPI.me)
        remember(customer)
        return customer
    }

    @discardableResult
    public func updateProfile(_ patch: ProfilePatch) async throws -> Customer {
        let customer: Customer = try await call(AccountAPI.updateProfile(patch))
        remember(customer)
        return customer
    }

    public func profileImage() async throws -> Data {
        let api = self.api
        return try await authorized { token in try await api.data(AccountAPI.profileImage, token: token) }
    }

    @discardableResult
    public func setProfileImage(_ image: Data, contentType: String) async throws -> Customer {
        guard image.count <= AccountAPI.maxProfileImageBytes else {
            throw AccountError.invalid("That picture is too large. Choose one under 1 MB.")
        }
        let customer: Customer = try await call(AccountAPI.setProfileImage(image, contentType: contentType))
        remember(customer)
        return customer
    }

    @discardableResult
    public func removeProfileImage() async throws -> Customer {
        let customer: Customer = try await call(AccountAPI.removeProfileImage)
        remember(customer)
        return customer
    }

    // MARK: Devices and sessions

    public func devices() async throws -> [RegisteredDevice] {
        try await call(AccountAPI.devices, as: ItemList<RegisteredDevice>.self).items
    }

    /// Lists this copy of the app on the account. Doing it again updates the one record.
    @discardableResult
    public func registerThisDevice(_ descriptor: DeviceDescriptor) async throws -> RegisteredDevice {
        var described = descriptor
        described.name = described.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !described.name.isEmpty else { throw AccountError.invalid("Give the device a name.") }
        return try await call(AccountAPI.registerDevice(installationId: installation.installationId(), described))
    }

    @discardableResult
    public func renameDevice(_ id: String, to name: String) async throws -> RegisteredDevice {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AccountError.invalid("Give the device a name.") }
        return try await call(AccountAPI.renameDevice(id, name: trimmed))
    }

    /// Takes a device off the account and ends its sessions. Nothing stored on that
    /// device is deleted, and no purchase is affected.
    public func removeDevice(_ id: String) async throws {
        try await perform(AccountAPI.removeDevice(id))
    }

    /// Signs a device out from here. It stays on the account.
    public func revokeDeviceSessions(_ id: String) async throws {
        try await perform(AccountAPI.revokeDeviceSessions(id))
    }

    public func sessions() async throws -> [AuthSession] {
        try await call(AccountAPI.sessions, as: ItemList<AuthSession>.self).items
    }

    public func revokeSession(_ id: String) async throws {
        try await perform(AccountAPI.revokeSession(id))
    }

    public func signOutOtherDevices() async throws {
        try await perform(AccountAPI.revokeOtherSessions)
    }

    // MARK: Plotters

    public func plotters() async throws -> [PlotterProfileRecord] {
        try await call(AccountAPI.plotters, as: ItemList<PlotterProfileRecord>.self).items
    }

    @discardableResult
    public func addPlotter(_ draft: PlotterDraft) async throws -> PlotterProfileRecord {
        try await call(AccountAPI.addPlotter(draft))
    }

    @discardableResult
    public func renamePlotter(_ id: String, to nickname: String) async throws -> PlotterProfileRecord {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AccountError.invalid("Give the plotter a name.") }
        return try await call(AccountAPI.renamePlotter(id, nickname: trimmed))
    }

    public func removePlotter(_ id: String) async throws {
        try await perform(AccountAPI.removePlotter(id))
    }

    // MARK: Purchases, consents, security

    public func entitlements() async throws -> [PurchaseEntitlement] {
        try await call(AccountAPI.entitlements, as: ItemList<PurchaseEntitlement>.self).items
    }

    /// Hands Apple's signed record of the purchase to the service to check with Apple.
    @discardableResult
    public func verifyAppStorePurchase(signedAppTransaction: String) async throws -> PurchaseEntitlement {
        try await call(AccountAPI.verifyAppStorePurchase(
            productId: Product.penlift.id, signedAppTransaction: signedAppTransaction
        ))
    }

    public func consents() async throws -> [ConsentRecord] {
        try await call(AccountAPI.consents, as: ItemList<ConsentRecord>.self).items
    }

    public func securityEvents() async throws -> [SecurityAuditEvent] {
        try await call(AccountAPI.securityEvents, as: ItemList<SecurityAuditEvent>.self).items
    }

    // MARK: Leaving

    /// Everything the service holds about the customer, as a JSON document to keep.
    public func exportData() async throws -> Data {
        let export: AccountExport = try await call(AccountAPI.exportData)
        return (try? AccountJSON.encoder(pretty: true).encode(export)) ?? Data()
    }

    /// Deletes the account and ends every session. This copy of the app is signed out;
    /// its projects, plotter settings and purchase stay as they are.
    public func deleteAccount() async throws {
        try await perform(AccountAPI.deleteAccount)
        forget(.accountDeleted)
    }

    public static func looksLikeEmail(_ address: String) -> Bool {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, address.count <= 254,
              !address.contains(where: { $0.isWhitespace }) else { return false }
        let domain = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return domain.count >= 2 && domain.allSatisfy { !$0.isEmpty }
    }
}
