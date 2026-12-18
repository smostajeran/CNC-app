import Foundation

/// What an account service can do. The app shows only what its service offers.
public struct AccountCapabilities: Equatable, Sendable {
    public enum SignInMethod: Equatable, Sendable {
        /// A code sent by email each time.
        case emailCode
        /// An email address and a password, with the address confirmed by a link.
        case password
    }

    public var signInMethod: SignInMethod
    public var changesPassword = false
    /// Name, country, language and email preferences can be edited.
    public var editsProfile = false
    public var profilePicture = false
    /// A device is added by hand. Without this, signing in registers it.
    public var registersDevicesByHand = false
    public var renamesDevices = false
    /// A device's sign-in can be ended while the device stays listed.
    public var signsDevicesOut = false
    public var signsOutOtherDevices = false
    public var sessions = false
    public var plotters = false
    public var linksPurchase = false
    public var exportsData = false
    public var deletesAccount = false
    /// Deleting the account asks for the password again, and goes through
    /// `deleteAccount(password:)`.
    public var deletionAsksForPassword = false
    public var activityLog = false
    public var consents = false
    /// Penlift's own AI can be asked with this sign-in.
    public var penliftAI = false

    public init(signInMethod: SignInMethod) {
        self.signInMethod = signInMethod
    }

    /// Everything in version 1 of Penlift's own account contract.
    public static var contractV1: AccountCapabilities {
        var all = AccountCapabilities(signInMethod: .emailCode)
        all.editsProfile = true
        all.profilePicture = true
        all.registersDevicesByHand = true
        all.renamesDevices = true
        all.signsDevicesOut = true
        all.signsOutOtherDevices = true
        all.sessions = true
        all.plotters = true
        all.linksPurchase = true
        all.exportsData = true
        all.deletesAccount = true
        all.activityLog = true
        all.consents = true
        all.penliftAI = true
        return all
    }
}

/// What a password service has switched on, read without signing in.
public struct AccountAvailability: Equatable, Sendable {
    public var signIn: Bool
    public var signUp: Bool
    public var passwordRecovery: Bool

    public init(signIn: Bool, signUp: Bool, passwordRecovery: Bool) {
        self.signIn = signIn
        self.signUp = signUp
        self.passwordRecovery = passwordRecovery
    }

    public static let everything = AccountAvailability(signIn: true, signUp: true, passwordRecovery: true)
}

/// An account service as the app uses one. A service implements what it offers; the rest
/// answers `AccountError.unavailable` here, without a call.
public protocol AccountBackend: AnyObject, Sendable {
    var capabilities: AccountCapabilities { get }
    var state: AccountState { get async }

    @discardableResult func restore() async -> AccountState
    func signOut() async

    // Signing in with a code.
    func startEmailSignIn(_ email: String, purpose: EmailChallengePurpose) async throws -> EmailChallenge
    @discardableResult func verifyEmail(
        _ challenge: EmailChallenge, code: String, policies: AcceptedPolicies, revokeOtherSessions: Bool
    ) async throws -> SignInResult
    @discardableResult func signInWithApple(_ credential: AppleCredential, policies: AcceptedPolicies) async throws -> SignInResult

    // Signing in with a password.
    func availability() async throws -> AccountAvailability
    func signUp(name: String, email: String, password: String) async throws
    func resendConfirmation(email: String) async throws
    @discardableResult func signIn(email: String, password: String, device: DeviceDescriptor) async throws -> Customer
    func requestPasswordReset(email: String) async throws
    func resetPassword(code: String, newPassword: String) async throws
    func changePassword(current: String, new: String, signOutOthers: Bool, device: DeviceDescriptor) async throws

    // The account.
    @discardableResult func refreshCustomer() async throws -> Customer
    func updateProfile(_ patch: ProfilePatch) async throws -> Customer
    func profileImage() async throws -> Data
    func setProfileImage(_ image: Data, contentType: String) async throws -> Customer
    func removeProfileImage() async throws -> Customer

    func devices() async throws -> [RegisteredDevice]
    func registerThisDevice(_ descriptor: DeviceDescriptor) async throws -> RegisteredDevice
    func renameDevice(_ id: String, to name: String) async throws -> RegisteredDevice
    func removeDevice(_ id: String) async throws
    func revokeDeviceSessions(_ id: String) async throws
    func sessions() async throws -> [AuthSession]
    func revokeSession(_ id: String) async throws
    func signOutOtherDevices() async throws

    func plotters() async throws -> [PlotterProfileRecord]
    func addPlotter(_ draft: PlotterDraft) async throws -> PlotterProfileRecord
    func renamePlotter(_ id: String, to nickname: String) async throws -> PlotterProfileRecord
    func removePlotter(_ id: String) async throws

    func entitlements() async throws -> [PurchaseEntitlement]
    func verifyAppStorePurchase(signedAppTransaction: String) async throws -> PurchaseEntitlement
    func consents() async throws -> [ConsentRecord]
    func securityEvents() async throws -> [SecurityAuditEvent]
    func exportData() async throws -> Data
    func deleteAccount() async throws
    /// Deletes the account for a service that asks for the password again. On success this
    /// copy is signed out, with `SignOutReason.accountDeleted`.
    func deleteAccount(password: String) async throws

    // Penlift's AI.
    func aiAllowance() async throws -> AIAllowance
    func aiCall(kind: AIKind, turns: [ClaudeTurn]) async throws -> AccountHTTPRequest
}

public extension AccountBackend {
    func startEmailSignIn(_ email: String, purpose: EmailChallengePurpose) async throws -> EmailChallenge { throw AccountError.unavailable }
    func verifyEmail(
        _ challenge: EmailChallenge, code: String, policies: AcceptedPolicies, revokeOtherSessions: Bool
    ) async throws -> SignInResult { throw AccountError.unavailable }
    func signInWithApple(_ credential: AppleCredential, policies: AcceptedPolicies) async throws -> SignInResult { throw AccountError.unavailable }

    func availability() async throws -> AccountAvailability { .everything }
    func signUp(name: String, email: String, password: String) async throws { throw AccountError.unavailable }
    func resendConfirmation(email: String) async throws { throw AccountError.unavailable }
    func signIn(email: String, password: String, device: DeviceDescriptor) async throws -> Customer { throw AccountError.unavailable }
    func requestPasswordReset(email: String) async throws { throw AccountError.unavailable }
    func resetPassword(code: String, newPassword: String) async throws { throw AccountError.unavailable }
    func changePassword(current: String, new: String, signOutOthers: Bool, device: DeviceDescriptor) async throws { throw AccountError.unavailable }

    func updateProfile(_ patch: ProfilePatch) async throws -> Customer { throw AccountError.unavailable }
    func profileImage() async throws -> Data { throw AccountError.unavailable }
    func setProfileImage(_ image: Data, contentType: String) async throws -> Customer { throw AccountError.unavailable }
    func removeProfileImage() async throws -> Customer { throw AccountError.unavailable }

    func registerThisDevice(_ descriptor: DeviceDescriptor) async throws -> RegisteredDevice { throw AccountError.unavailable }
    func renameDevice(_ id: String, to name: String) async throws -> RegisteredDevice { throw AccountError.unavailable }
    func revokeDeviceSessions(_ id: String) async throws { throw AccountError.unavailable }
    func sessions() async throws -> [AuthSession] { throw AccountError.unavailable }
    func revokeSession(_ id: String) async throws { throw AccountError.unavailable }
    func signOutOtherDevices() async throws { throw AccountError.unavailable }

    func plotters() async throws -> [PlotterProfileRecord] { throw AccountError.unavailable }
    func addPlotter(_ draft: PlotterDraft) async throws -> PlotterProfileRecord { throw AccountError.unavailable }
    func renamePlotter(_ id: String, to nickname: String) async throws -> PlotterProfileRecord { throw AccountError.unavailable }
    func removePlotter(_ id: String) async throws { throw AccountError.unavailable }

    func verifyAppStorePurchase(signedAppTransaction: String) async throws -> PurchaseEntitlement { throw AccountError.unavailable }
    func consents() async throws -> [ConsentRecord] { throw AccountError.unavailable }
    func securityEvents() async throws -> [SecurityAuditEvent] { throw AccountError.unavailable }
    func exportData() async throws -> Data { throw AccountError.unavailable }
    func deleteAccount() async throws { throw AccountError.unavailable }
    func deleteAccount(password: String) async throws { throw AccountError.unavailable }

    func aiAllowance() async throws -> AIAllowance { throw AccountError.unavailable }
    func aiCall(kind: AIKind, turns: [ClaudeTurn]) async throws -> AccountHTTPRequest { throw AccountError.unavailable }
}

extension AccountService: AccountBackend {
    public nonisolated var capabilities: AccountCapabilities { .contractV1 }
}
