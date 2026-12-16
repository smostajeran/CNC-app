import Foundation

// The records of a Penlift account, as they travel between the app and Software Business OS,
// the customer identity authority. Field names here are camelCase; on the wire they are
// snake_case (`AccountJSON`). `docs/account/api-v1.md` describes every field.

/// The kind of Apple device a copy of the app runs on.
public enum DevicePlatform: String, Codable, Sendable, CaseIterable {
    case mac
    case ipad
    case iphone

    public var title: String {
        switch self {
        case .mac: return "Mac"
        case .ipad: return "iPad"
        case .iphone: return "iPhone"
        }
    }
}

/// How a customer proves who they are.
public enum IdentityProvider: String, Codable, Sendable {
    case apple
    case email
}

/// What the customer has agreed to hear about. Everything is off until they switch it on.
public struct CommunicationPreferences: Codable, Equatable, Sendable {
    public var productUpdates: Bool
    public var tipsAndTutorials: Bool
    public var offers: Bool

    public init(productUpdates: Bool = false, tipsAndTutorials: Bool = false, offers: Bool = false) {
        self.productUpdates = productUpdates
        self.tipsAndTutorials = tipsAndTutorials
        self.offers = offers
    }
}

public struct CustomerProfile: Codable, Equatable, Sendable {
    public var firstName: String
    public var lastName: String
    public var displayName: String
    /// The address the customer has proved they receive mail at. Nil for an Apple sign-in
    /// that shared no address.
    public var email: String?
    public var emailVerified: Bool
    /// ISO 3166-1 alpha-2, for example "AE".
    public var country: String?
    /// BCP 47, for example "en" or "fa".
    public var language: String?
    /// Changes whenever the picture does; nil when there is none.
    public var imageVersion: String?
    public var communication: CommunicationPreferences

    public init(
        firstName: String = "", lastName: String = "", displayName: String = "",
        email: String? = nil, emailVerified: Bool = false,
        country: String? = nil, language: String? = nil, imageVersion: String? = nil,
        communication: CommunicationPreferences = CommunicationPreferences()
    ) {
        self.firstName = firstName
        self.lastName = lastName
        self.displayName = displayName
        self.email = email
        self.emailVerified = emailVerified
        self.country = country
        self.language = language
        self.imageVersion = imageVersion
        self.communication = communication
    }

    /// The name to show: the display name, else the full name, else the address.
    public var shownName: String {
        let display = displayName.trimmingCharacters(in: .whitespaces)
        if !display.isEmpty { return display }
        let full = [firstName, lastName]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if !full.isEmpty { return full }
        return email ?? "Penlift customer"
    }

    /// One or two letters for the picture's place when there is no picture.
    public var initials: String {
        let words = shownName.split(whereSeparator: { $0 == " " || $0 == "@" || $0 == "." })
        let letters = words.prefix(2).compactMap { $0.first }.map { String($0).uppercased() }
        return letters.isEmpty ? "P" : letters.joined()
    }
}

/// The fields of a profile a customer may change. Nil leaves a field as it is.
public struct ProfilePatch: Codable, Equatable, Sendable {
    public var firstName: String?
    public var lastName: String?
    public var displayName: String?
    public var country: String?
    public var language: String?
    public var communication: CommunicationPreferences?

    public init(
        firstName: String? = nil, lastName: String? = nil, displayName: String? = nil,
        country: String? = nil, language: String? = nil, communication: CommunicationPreferences? = nil
    ) {
        self.firstName = firstName
        self.lastName = lastName
        self.displayName = displayName
        self.country = country
        self.language = language
        self.communication = communication
    }
}

/// One way into an account: an Apple ID, or a verified email address.
public struct AuthIdentity: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var provider: IdentityProvider
    /// What to show for it: the address, or "Apple ID".
    public var label: String
    public var addedAt: Date
    public var lastUsedAt: Date?

    public init(id: String, provider: IdentityProvider, label: String, addedAt: Date, lastUsedAt: Date? = nil) {
        self.id = id
        self.provider = provider
        self.label = label
        self.addedAt = addedAt
        self.lastUsedAt = lastUsedAt
    }
}

/// A software product a customer account can be used with. Penlift is the first.
public struct Product: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var platforms: [DevicePlatform]

    public init(id: String, name: String, platforms: [DevicePlatform]) {
        self.id = id
        self.name = name
        self.platforms = platforms
    }

    public static let penlift = Product(id: "penlift", name: "Penlift", platforms: DevicePlatform.allCases)
}

/// That a customer uses a product, and since when.
public struct ProductAssociation: Codable, Equatable, Sendable, Identifiable {
    public var productId: String
    public var productName: String
    public var firstUsedAt: Date
    public var lastUsedAt: Date

    public var id: String { productId }

    public init(productId: String, productName: String, firstUsedAt: Date, lastUsedAt: Date) {
        self.productId = productId
        self.productName = productName
        self.firstUsedAt = firstUsedAt
        self.lastUsedAt = lastUsedAt
    }
}

/// The account itself: who the customer is, how they sign in and what they use.
public struct Customer: Codable, Equatable, Sendable, Identifiable {
    /// Unique and never reused, for example "cus_3f9a…".
    public var id: String
    public var createdAt: Date
    public var profile: CustomerProfile
    public var identities: [AuthIdentity]
    public var products: [ProductAssociation]

    public init(
        id: String, createdAt: Date, profile: CustomerProfile,
        identities: [AuthIdentity] = [], products: [ProductAssociation] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.profile = profile
        self.identities = identities
        self.products = products
    }
}

/// Whether a registered device is signed in.
public enum DeviceSessionStatus: String, Codable, Sendable {
    /// Signed in, with a session that still works.
    case active
    /// Signed out on the device itself.
    case signedOut = "signed_out"
    /// Signed out from another device, or by the service.
    case revoked
    /// The sign-in ran out without being used.
    case expired
}

/// A copy of the app its owner chose to list on their account.
public struct RegisteredDevice: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// Made by the app when it was installed. Never a serial number or a hardware address.
    public var installationId: String
    public var name: String
    public var platform: DevicePlatform
    public var model: String?
    public var osVersion: String
    public var appVersion: String
    public var registeredAt: Date
    public var lastAuthenticatedAt: Date?
    public var sessionStatus: DeviceSessionStatus
    /// The device the request came from.
    public var isCurrent: Bool

    public init(
        id: String, installationId: String, name: String, platform: DevicePlatform, model: String? = nil,
        osVersion: String, appVersion: String, registeredAt: Date, lastAuthenticatedAt: Date? = nil,
        sessionStatus: DeviceSessionStatus = .signedOut, isCurrent: Bool = false
    ) {
        self.id = id
        self.installationId = installationId
        self.name = name
        self.platform = platform
        self.model = model
        self.osVersion = osVersion
        self.appVersion = appVersion
        self.registeredAt = registeredAt
        self.lastAuthenticatedAt = lastAuthenticatedAt
        self.sessionStatus = sessionStatus
        self.isCurrent = isCurrent
    }
}

/// What a copy of the app says about its device when its owner registers it.
public struct DeviceDescriptor: Codable, Equatable, Sendable {
    public var name: String
    public var platform: DevicePlatform
    public var model: String?
    public var osVersion: String
    public var appVersion: String

    public init(name: String, platform: DevicePlatform, model: String? = nil, osVersion: String, appVersion: String) {
        self.name = name
        self.platform = platform
        self.model = model
        self.osVersion = osVersion
        self.appVersion = appVersion
    }
}

public enum SessionStatus: String, Codable, Sendable {
    case active
    case signedOut = "signed_out"
    case revoked
    case expired
}

/// One sign-in on one copy of the app. Sessions come and go; device records stay.
public struct AuthSession: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var provider: IdentityProvider
    public var platform: DevicePlatform?
    public var appVersion: String?
    /// The registered device it belongs to, if that copy of the app is registered.
    public var deviceId: String?
    public var deviceName: String?
    public var createdAt: Date
    public var lastUsedAt: Date
    public var expiresAt: Date
    public var status: SessionStatus
    public var isCurrent: Bool

    public init(
        id: String, provider: IdentityProvider, platform: DevicePlatform? = nil, appVersion: String? = nil,
        deviceId: String? = nil, deviceName: String? = nil, createdAt: Date, lastUsedAt: Date, expiresAt: Date,
        status: SessionStatus = .active, isCurrent: Bool = false
    ) {
        self.id = id
        self.provider = provider
        self.platform = platform
        self.appVersion = appVersion
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.expiresAt = expiresAt
        self.status = status
        self.isCurrent = isCurrent
    }
}

/// The two tokens of a session. The access token is short-lived and goes with every
/// request; the refresh token buys the next pair and is replaced each time it is used.
public struct SessionTokens: Codable, Equatable, Sendable {
    public var sessionId: String
    public var accessToken: String
    public var accessTokenExpiresAt: Date
    public var refreshToken: String

    public init(sessionId: String, accessToken: String, accessTokenExpiresAt: Date, refreshToken: String) {
        self.sessionId = sessionId
        self.accessToken = accessToken
        self.accessTokenExpiresAt = accessTokenExpiresAt
        self.refreshToken = refreshToken
    }
}

/// The answer to a successful sign-in.
public struct SignInResult: Codable, Equatable, Sendable {
    public var tokens: SessionTokens
    public var customer: Customer
    /// The sign-in made the account.
    public var isNewAccount: Bool

    public init(tokens: SessionTokens, customer: Customer, isNewAccount: Bool) {
        self.tokens = tokens
        self.customer = customer
        self.isNewAccount = isNewAccount
    }
}

/// Why a code is being sent to an address.
public enum EmailChallengePurpose: String, Codable, Sendable {
    /// Sign in, or make an account if the address has none.
    case signIn = "sign_in"
    /// Get back into an account. Every other session can be ended in the same step.
    case recovery
}

/// A code is on its way to an address. The answer is the same whether or not the address
/// has an account, so it tells nobody which addresses are customers.
public struct EmailChallenge: Codable, Equatable, Sendable {
    public var challengeId: String
    public var expiresAt: Date
    /// Seconds before another code may be asked for.
    public var resendAfter: Int

    public init(challengeId: String, expiresAt: Date, resendAfter: Int) {
        self.challengeId = challengeId
        self.expiresAt = expiresAt
        self.resendAfter = resendAfter
    }
}

/// What Sign in with Apple hands the app, passed on unchanged for the service to verify.
public struct AppleCredential: Codable, Equatable, Sendable {
    /// Apple's signed token naming the customer.
    public var identityToken: String
    public var authorizationCode: String?
    /// The unhashed nonce whose SHA-256 the app put in the request to Apple.
    public var nonce: String
    /// Apple gives the name once, at the first sign-in.
    public var firstName: String?
    public var lastName: String?

    public init(
        identityToken: String, authorizationCode: String? = nil, nonce: String,
        firstName: String? = nil, lastName: String? = nil
    ) {
        self.identityToken = identityToken
        self.authorizationCode = authorizationCode
        self.nonce = nonce
        self.firstName = firstName
        self.lastName = lastName
    }
}

/// The versions of the terms and the privacy policy the customer was shown.
public struct AcceptedPolicies: Codable, Equatable, Sendable {
    public var terms: String
    public var privacy: String

    public init(terms: String, privacy: String) {
        self.terms = terms
        self.privacy = privacy
    }

    /// The versions this build shows. Change them when the published texts change.
    public static let current = AcceptedPolicies(terms: "2026-12", privacy: "2026-12")
}

/// Which copy of which product is signing in.
public struct ClientInfo: Codable, Equatable, Sendable {
    public var productId: String
    public var appVersion: String
    public var platform: DevicePlatform
    /// Made by the app at install time; ties a session to a device the owner registers.
    public var installationId: String
    public var locale: String?

    public init(productId: String = Product.penlift.id, appVersion: String, platform: DevicePlatform,
                installationId: String, locale: String? = nil) {
        self.productId = productId
        self.appVersion = appVersion
        self.platform = platform
        self.installationId = installationId
        self.locale = locale
    }
}

public enum EntitlementStatus: String, Codable, Sendable {
    /// Apple confirmed the purchase.
    case verified
    /// Received, not yet checked with Apple.
    case pending
    /// Apple did not confirm it.
    case rejected
}

/// That a customer owns a product, as confirmed with the store it was bought from.
/// It belongs to the customer, not to a device: removing a device never touches it.
public struct PurchaseEntitlement: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var productId: String
    /// Where it was bought. "app_store" is the only source so far.
    public var source: String
    public var status: EntitlementStatus
    public var originalPurchaseDate: Date?
    public var originalAppVersion: String?
    /// "Production", "Sandbox" or "Xcode", as Apple reports it.
    public var environment: String?
    public var verifiedAt: Date?

    public init(
        id: String, productId: String, source: String = "app_store", status: EntitlementStatus,
        originalPurchaseDate: Date? = nil, originalAppVersion: String? = nil,
        environment: String? = nil, verifiedAt: Date? = nil
    ) {
        self.id = id
        self.productId = productId
        self.source = source
        self.status = status
        self.originalPurchaseDate = originalPurchaseDate
        self.originalAppVersion = originalAppVersion
        self.environment = environment
        self.verifiedAt = verifiedAt
    }
}

public enum PlotterCompatibilityStatus: String, Codable, Sendable {
    /// Penlift is known to work with this model.
    case supported
    /// Not a model Penlift has been checked against.
    case unverified
    case unsupported
}

public struct PlotterCompatibility: Codable, Equatable, Sendable {
    public var status: PlotterCompatibilityStatus
    public var note: String?

    public init(status: PlotterCompatibilityStatus, note: String? = nil) {
        self.status = status
        self.note = note
    }
}

/// What the app tells the service about a plotter: what it is and how big it is. Nothing
/// about how to reach it, and none of its calibration.
public struct PlotterDraft: Codable, Equatable, Sendable {
    public var nickname: String
    public var model: String
    /// The controller's own description of its firmware, for example "Grbl 1.3b".
    public var controller: String?
    public var travelXMm: Double
    public var travelYMm: Double
    /// "motor" or "servo".
    public var penLift: String

    public init(nickname: String, model: String, controller: String? = nil,
                travelXMm: Double, travelYMm: Double, penLift: String) {
        self.nickname = nickname
        self.model = model
        self.controller = controller
        self.travelXMm = travelXMm
        self.travelYMm = travelYMm
        self.penLift = penLift
    }

    /// The facts of the plotter set up on this device that may leave it. The serial port,
    /// the bridge address, the baud rate and every calibration value stay behind.
    public static func describing(_ machine: MachineProfile, nickname: String? = nil) -> PlotterDraft {
        let name = (nickname ?? machine.name).trimmingCharacters(in: .whitespacesAndNewlines)
        return PlotterDraft(
            nickname: name.isEmpty ? machine.name : name,
            model: machine.name,
            controller: machine.buildInfo.flatMap(Self.firmwareName),
            travelXMm: (machine.travelX * 10).rounded() / 10,
            travelYMm: (machine.travelY * 10).rounded() / 10,
            penLift: machine.penHeadType == .servo ? "servo" : "motor"
        )
    }

    /// The firmware's name and version out of its build line, and nothing else: the line
    /// can carry a network name on Wi-Fi controllers.
    static func firmwareName(_ buildInfo: String) -> String? {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._- ")
        var line = buildInfo
        if let range = line.range(of: "[VER:") {
            line = String(line[range.upperBound...])
        }
        let head = line.prefix { $0 != ":" && $0 != "]" && $0 != "\n" && $0 != "\r" }
        let cleaned = String(head.filter { allowed.contains($0) }).trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(40))
    }
}

/// A plotter on a customer's account. Separate from their Apple devices.
public struct PlotterProfileRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var nickname: String
    public var model: String
    public var controller: String?
    public var travelXMm: Double
    public var travelYMm: Double
    public var penLift: String
    public var compatibility: PlotterCompatibility
    public var addedAt: Date

    public init(
        id: String, nickname: String, model: String, controller: String? = nil,
        travelXMm: Double, travelYMm: Double, penLift: String,
        compatibility: PlotterCompatibility, addedAt: Date
    ) {
        self.id = id
        self.nickname = nickname
        self.model = model
        self.controller = controller
        self.travelXMm = travelXMm
        self.travelYMm = travelYMm
        self.penLift = penLift
        self.compatibility = compatibility
        self.addedAt = addedAt
    }
}

/// That a customer agreed to, or withdrew from, something, and when.
public struct ConsentRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// "terms_of_service", "privacy_policy", "product_updates", "tips_and_tutorials", "offers".
    public var kind: String
    public var granted: Bool
    public var policyVersion: String?
    public var recordedAt: Date

    public init(id: String, kind: String, granted: Bool, policyVersion: String? = nil, recordedAt: Date) {
        self.id = id
        self.kind = kind
        self.granted = granted
        self.policyVersion = policyVersion
        self.recordedAt = recordedAt
    }
}

/// Something that happened to the account's security, for the customer to look over.
public struct SecurityAuditEvent: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// For example "sign_in", "session_revoked", "device_registered". New kinds may appear.
    public var kind: String
    public var occurredAt: Date
    public var sessionId: String?
    /// In words, for example the device's name.
    public var detail: String?

    public init(id: String, kind: String, occurredAt: Date, sessionId: String? = nil, detail: String? = nil) {
        self.id = id
        self.kind = kind
        self.occurredAt = occurredAt
        self.sessionId = sessionId
        self.detail = detail
    }

    /// The kind in plain words.
    public var title: String {
        switch kind {
        case "account_created": return "Account created"
        case "sign_in": return "Signed in"
        case "sign_out": return "Signed out"
        case "session_revoked": return "Session ended from another device"
        case "sessions_revoked": return "Signed out of other devices"
        case "sign_in_failed": return "Sign-in code refused"
        case "refresh_token_reused": return "Session ended: an old sign-in was reused"
        case "device_registered": return "Device registered"
        case "device_renamed": return "Device renamed"
        case "device_removed": return "Device removed"
        case "profile_updated": return "Profile changed"
        case "plotter_added": return "Plotter added"
        case "plotter_removed": return "Plotter removed"
        case "purchase_verified": return "Purchase verified"
        case "data_exported": return "Data exported"
        case "account_deleted": return "Account deleted"
        default: return kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

/// Everything the service holds about a customer, for them to keep.
public struct AccountExport: Codable, Equatable, Sendable {
    public var formatVersion: Int
    public var exportedAt: Date
    public var customer: Customer
    public var devices: [RegisteredDevice]
    public var sessions: [AuthSession]
    public var plotters: [PlotterProfileRecord]
    public var entitlements: [PurchaseEntitlement]
    public var consents: [ConsentRecord]
    public var securityEvents: [SecurityAuditEvent]

    public init(
        formatVersion: Int = 1, exportedAt: Date, customer: Customer, devices: [RegisteredDevice],
        sessions: [AuthSession], plotters: [PlotterProfileRecord], entitlements: [PurchaseEntitlement],
        consents: [ConsentRecord], securityEvents: [SecurityAuditEvent]
    ) {
        self.formatVersion = formatVersion
        self.exportedAt = exportedAt
        self.customer = customer
        self.devices = devices
        self.sessions = sessions
        self.plotters = plotters
        self.entitlements = entitlements
        self.consents = consents
        self.securityEvents = securityEvents
    }
}

/// A list in an answer, wrapped so more can be added beside it later.
public struct ItemList<Item: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var items: [Item]

    public init(items: [Item]) {
        self.items = items
    }
}

/// How account records are written as JSON: snake_case names, dates as ISO 8601 in UTC.
public enum AccountJSON {
    public static func encoder(pretty: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted] : [.sortedKeys]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
