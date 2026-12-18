import CNCCore
import Foundation

/// The parts of the outside world the account screens use. The app gets the real ones;
/// the fixtures and the rehearsal get ones that answer from memory.
@MainActor
struct AccountEnvironment {
    /// Nil when no account service is set up: accounts are switched off.
    var service: (any AccountBackend)?
    /// Nil when this copy cannot offer Sign in with Apple.
    var apple: AppleSignInProviding?
    var purchases: PurchaseChecking
    var device: DeviceDescriptor
    /// The codes a demo service "sent", to show on screen in place of an email.
    var demoCodes: ((String) -> String?)?
    /// A demonstration platform, which has no email to send: the app opens its links
    /// and shows its codes itself.
    var demoPlatform: ReferencePlatformServer?

    /// The real thing: the configured service over HTTPS, credentials in the keychain.
    static var live: AccountEnvironment {
        // Accounts live on the Sasan Platform. Penlift's AI is a second address that
        // takes the same sign-in; without it the account works and the AI is not offered.
        var service: (any AccountBackend)?
        if let url = AccountConfiguration.serviceURL,
           let api = AccountAPIClient(
               baseURL: url, transport: URLSessionAccountTransport(), clientName: AccountConfiguration.clientName
           ) {
            let ai = AccountConfiguration.aiServiceURL.flatMap {
                AccountAPIClient(baseURL: $0, transport: URLSessionAccountTransport(), clientName: AccountConfiguration.clientName)
            }
            service = PlatformAccountService(
                api: api, ai: ai, product: AccountConfiguration.platformProduct,
                store: KeychainCredentialStore(), installation: KeychainInstallationIdentity()
            )
        }
        return AccountEnvironment(
            service: service,
            apple: AccountConfiguration.appleSignInEnabled ? SystemAppleSignIn() : nil,
            purchases: StoreKitPurchaseCheck(),
            device: DeviceFacts.descriptor
        )
    }

    /// Against a reference server in memory. Nothing is sent and nothing is kept.
    static func memory(
        _ server: ReferenceAccountServer,
        device: DeviceDescriptor,
        store: MemoryCredentialStore = MemoryCredentialStore(),
        installation: MemoryInstallationIdentity = MemoryInstallationIdentity(),
        transport: AccountHTTPTransport? = nil,
        apple: AppleSignInProviding? = nil,
        purchase: PurchaseResult = PurchaseResult(status: .notFromAppStore),
        showsCodes: Bool = false
    ) -> AccountEnvironment {
        let api = AccountAPIClient(
            baseURL: URL(string: "https://accounts.invalid")!, transport: transport ?? server,
            clientName: "Penlift/fixture"
        )
        let service = api.map {
            AccountService(
                api: $0, store: store, installation: installation, appVersion: device.appVersion,
                platform: device.platform, locale: "en", now: { server.now }
            )
        }
        return AccountEnvironment(
            service: service, apple: apple, purchases: ScriptedPurchaseCheck(result: purchase), device: device,
            demoCodes: showsCodes ? { server.latestCode(for: $0) } : nil
        )
    }

    /// No account service at all, as in a copy shipped before the service exists.
    /// The Sasan Platform, held in memory: the account service this app really uses.
    static func platform(
        _ server: ReferencePlatformServer,
        device: DeviceDescriptor,
        store: MemoryCredentialStore = MemoryCredentialStore(),
        installation: MemoryInstallationIdentity = MemoryInstallationIdentity(),
        purchase: PurchaseResult = PurchaseResult(status: .notFromAppStore),
        withAI: Bool = true
    ) -> AccountEnvironment {
        let api = AccountAPIClient(baseURL: URL(string: "https://accounts.invalid")!, transport: server, clientName: "Penlift/fixture")
        let ai = withAI
            ? AccountAPIClient(baseURL: URL(string: "https://ai.invalid")!, transport: server, clientName: "Penlift/fixture")
            : nil
        let service = api.map {
            PlatformAccountService(api: $0, ai: ai, store: store, installation: installation, now: { server.now })
        }
        return AccountEnvironment(
            service: service, apple: nil, purchases: ScriptedPurchaseCheck(result: purchase), device: device
        )
    }

    static func unavailable(device: DeviceDescriptor) -> AccountEnvironment {
        AccountEnvironment(
            service: nil, apple: nil, purchases: ScriptedPurchaseCheck(result: PurchaseResult(status: .notFromAppStore)),
            device: device
        )
    }
}

/// The account as the Settings screens show it: who is signed in, their devices, plotters
/// and purchase, and what is happening right now.
///
/// It is separate from everything that plots. It holds no project, no artwork and no
/// plotter connection, and the plotting side never waits on it.
@MainActor
final class AccountModel: ObservableObject {
    enum SignInStep: Equatable {
        case start
        /// A code was sent to `email`.
        case code(EmailChallenge, email: String)
        /// Making an account with a name, an address and a password.
        case create
        /// The account is made; its address waits to be confirmed by the emailed link.
        case confirmEmail(String)
        /// Asking for a code to reset a forgotten password.
        case forgot
        /// Entering the emailed code and a new password.
        case reset(String)
    }

    /// Whether an account service is set up for this copy of the app.
    @Published private(set) var isAvailable = false
    /// What this account has left of Penlift's AI. Nil until read, and when signed out.
    @Published private(set) var aiAllowance: AIAllowance?
    @Published private(set) var customer: Customer?
    @Published private(set) var signOutReason: SignOutReason?

    @Published private(set) var devices: [RegisteredDevice] = []
    @Published private(set) var sessions: [AuthSession] = []
    @Published private(set) var plotters: [PlotterProfileRecord] = []
    @Published private(set) var entitlements: [PurchaseEntitlement] = []
    @Published private(set) var events: [SecurityAuditEvent] = []
    @Published private(set) var consents: [ConsentRecord] = []
    @Published private(set) var picture: Data?
    @Published private(set) var purchase: LocalPurchase = .notChecked

    /// The lists are being fetched.
    @Published private(set) var isLoading = false
    /// The lists have been fetched at least once since signing in.
    @Published private(set) var hasLoaded = false
    /// The service could not be reached; what is on show is what was last seen.
    @Published private(set) var isOffline = false
    /// What is being done right now, in words, or nil.
    @Published private(set) var busy: String?
    /// Why the last thing asked for did not happen.
    @Published var failure: String?
    /// Something that went well and is worth saying.
    @Published var notice: String?

    @Published private(set) var signInStep: SignInStep = .start
    @Published var email = ""
    @Published var code = ""
    @Published var name = ""
    @Published var password = ""
    /// What the service has switched on, once asked. Nil until then.
    @Published private(set) var availability: AccountAvailability?
    /// What this copy's account service offers.
    @Published private(set) var capabilities = AccountCapabilities(signInMethod: .password)
    /// Getting back into an account, as opposed to an ordinary sign-in.
    @Published var isRecovering = false
    /// Settings is asking for the password to delete the account.
    @Published var isConfirmingDeletion = false
    @Published var recoverySignsOutOthers = true
    /// Shown only by a demo service, which has no email to send.
    @Published private(set) var demoCode: String?

    private(set) var device = DeviceDescriptor(name: "", platform: .mac, osVersion: "", appVersion: "")
    private var environment: AccountEnvironment?
    private var signedTransaction: String?
    private var pictureVersion: String?

    var isSignedIn: Bool { customer != nil }
    var canSignInWithApple: Bool { environment?.apple != nil }

    /// This copy of the app, if it is on the account.
    var thisDevice: RegisteredDevice? { devices.first(where: \.isCurrent) }
    var otherDevices: [RegisteredDevice] { devices.filter { !$0.isCurrent } }
    var hasOtherSessions: Bool { sessions.contains { !$0.isCurrent } }
    /// The Settings sections this account service has something to show in.
    var sections: [SettingsSection] {
        SettingsSection.allCases.filter { $0 != .plotters || capabilities.plotters }
    }
    var canLinkPurchase: Bool { signedTransaction != nil && isSignedIn }

    // MARK: Starting up

    /// Called once by the app at launch. Picks up a kept sign-in from the keychain.
    /// It sends nothing: the service is first contacted when Settings is opened.
    func start() async {
        guard environment == nil else { return }
        await use(.live)
    }

    /// Swaps the outside world. The fixtures and the rehearsal call this in place of `start`.
    func use(_ environment: AccountEnvironment) async {
        self.environment = environment
        device = environment.device
        isAvailable = environment.service != nil
        capabilities = environment.service?.capabilities ?? AccountCapabilities(signInMethod: .password)
        availability = nil
        name = ""
        password = ""
        clearLists()
        signInStep = .start
        failure = nil
        notice = nil
        isOffline = false
        if let service = environment.service {
            await service.restore()
        }
        await syncState()
    }

    private func syncState() async {
        guard let service = environment?.service else {
            customer = nil
            return
        }
        switch await service.state {
        case .signedIn(let customer):
            self.customer = customer
            signOutReason = nil
        case .signedOut(let reason):
            if customer != nil || reason != nil { signOutReason = reason }
            customer = nil
            aiAllowance = nil
            clearLists()
        }
    }

    private func clearLists() {
        isConfirmingDeletion = false
        devices = []
        sessions = []
        plotters = []
        entitlements = []
        events = []
        consents = []
        picture = nil
        pictureVersion = nil
        hasLoaded = false
    }

    // MARK: Loading

    /// Fetches the account and its lists. Called when Settings opens and after changes.
    func refresh() async {
        await checkPurchase(asking: false)
        guard let service = environment?.service, isSignedIn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let offers = service.capabilities
            customer = try await service.refreshCustomer()
            devices = try await service.devices()
            sessions = offers.sessions ? try await service.sessions() : []
            plotters = offers.plotters ? try await service.plotters() : []
            entitlements = try await service.entitlements()
            events = offers.activityLog ? try await service.securityEvents() : []
            consents = offers.consents ? try await service.consents() : []
            if offers.profilePicture { await loadPicture(service) }
            hasLoaded = true
            isOffline = false
        } catch let error as AccountError {
            await handle(error, quietlyOffline: true)
        } catch {
            failure = AccountError.server(status: 0, code: nil).message
        }
    }

    private func loadPicture(_ service: any AccountBackend) async {
        let version = customer?.profile.imageVersion
        guard version != pictureVersion else { return }
        pictureVersion = version
        picture = version == nil ? nil : try? await service.profileImage()
    }

    /// Runs one thing the person asked for, naming it while it runs.
    @discardableResult
    private func run(_ what: String, _ work: (any AccountBackend) async throws -> Void) async -> Bool {
        guard let service = environment?.service else {
            failure = AccountError.unavailable.message
            return false
        }
        guard busy == nil else { return false }
        busy = what
        failure = nil
        notice = nil
        defer { busy = nil }
        do {
            try await work(service)
            isOffline = false
            return true
        } catch let error as AccountError {
            await handle(error, quietlyOffline: false)
            return false
        } catch {
            failure = AccountError.server(status: 0, code: nil).message
            return false
        }
    }

    private func handle(_ error: AccountError, quietlyOffline: Bool) async {
        switch error {
        case .offline:
            isOffline = true
            // The banner says it; a second message would repeat it.
            failure = quietlyOffline ? nil : error.message
        case .sessionRevoked, .signedOut:
            // The service ended this sign-in. Nothing else on the device changes.
            failure = nil
            await syncState()
        default:
            failure = error.message
        }
    }

    // MARK: Signing in and out

    func sendCode() async {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let purpose: EmailChallengePurpose = isRecovering ? .recovery : .signIn
        await run("Sending a code") { service in
            let challenge = try await service.startEmailSignIn(address, purpose: purpose)
            self.code = ""
            self.signInStep = .code(challenge, email: address)
            self.demoCode = self.environment?.demoCodes?(address)
        }
    }

    func confirmCode() async {
        guard case .code(let challenge, _) = signInStep else { return }
        let revokeOthers = isRecovering && recoverySignsOutOthers
        let signedIn = await run("Signing in") { service in
            let result = try await service.verifyEmail(
                challenge, code: self.code, policies: .current, revokeOtherSessions: revokeOthers
            )
            self.notice = result.isNewAccount ? "Your Penlift account is ready." : nil
        }
        if signedIn { await finishSignIn() }
    }

    func useAnotherAddress() {
        signInStep = .start
        code = ""
        demoCode = nil
        failure = nil
    }

    func signInWithApple() async {
        guard let apple = environment?.apple, busy == nil else { return }
        let credential: AppleCredential
        busy = "Signing in with Apple"
        failure = nil
        do {
            credential = try await apple.credential()
            busy = nil
        } catch AppleSignInError.cancelled {
            // Closing Apple's sheet is not a failure.
            busy = nil
            return
        } catch {
            busy = nil
            failure = "Sign in with Apple did not finish. Try again, or use your email."
            return
        }
        let signedIn = await run("Signing in with Apple") { service in
            let result = try await service.signInWithApple(credential, policies: .current)
            self.notice = result.isNewAccount ? "Your Penlift account is ready." : nil
        }
        if signedIn { await finishSignIn() }
    }

    // MARK: Signing in with a password

    /// Asks the service what it has switched on. Called when the sign-in form is shown.
    func loadAvailability() async {
        guard let service = environment?.service, capabilities.signInMethod == .password, !isSignedIn else { return }
        do {
            availability = try await service.availability()
            isOffline = false
        } catch AccountError.offline {
            isOffline = true
        } catch {
            availability = AccountAvailability(signIn: false, signUp: false, passwordRecovery: false)
        }
    }

    /// Moves between the sign-in forms. The address typed so far is kept; the rest is cleared.
    func show(_ step: SignInStep) {
        signInStep = step
        password = ""
        code = ""
        failure = nil
        notice = nil
    }

    func signInWithPassword() async {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let word = password
        guard let service = environment?.service, busy == nil else { return }
        busy = "Signing in"
        failure = nil
        notice = nil
        do {
            _ = try await service.signIn(email: address, password: word, device: device)
            busy = nil
            isOffline = false
            await finishSignIn()
        } catch AccountError.emailNotConfirmed {
            // The account exists; its address only needs confirming.
            busy = nil
            password = ""
            signInStep = .confirmEmail(address)
        } catch let error as AccountError {
            busy = nil
            await handle(error, quietlyOffline: false)
        } catch {
            busy = nil
            failure = AccountError.server(status: 0, code: nil).message
        }
    }

    func createAccount() async {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = name
        let word = password
        let made = await run("Making your account") { service in
            try await service.signUp(name: shown, email: address, password: word)
        }
        if made {
            password = ""
            signInStep = .confirmEmail(address)
        }
    }

    func resendConfirmation() async {
        guard case .confirmEmail(let address) = signInStep else { return }
        await run("Sending the link again") { service in
            try await service.resendConfirmation(email: address)
            self.notice = "We sent the link again."
        }
    }

    /// A demonstration service is in use: no email is sent and nothing leaves the device.
    var isDemonstration: Bool { environment?.demoPlatform != nil }

    /// After opening the link in the email: back to the sign-in form.
    func confirmedEmail() {
        if case .confirmEmail(let address) = signInStep {
            // A demonstration has no email to open a link from.
            try? environment?.demoPlatform?.openConfirmationLink(for: address)
        }
        signInStep = .start
        failure = nil
        notice = nil
    }

    func askForPasswordReset() async {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let sent = await run("Sending a reset code") { service in
            try await service.requestPasswordReset(email: address)
        }
        if sent {
            code = ""
            password = ""
            demoCode = environment?.demoPlatform?.latestMail(to: address.lowercased())?.code
            signInStep = .reset(address)
        }
    }

    func resetPassword() async {
        let pasted = code
        let word = password
        let done = await run("Setting your new password") { service in
            try await service.resetPassword(code: pasted, newPassword: word)
        }
        if done {
            code = ""
            password = ""
            signInStep = .start
            notice = "Your password is changed. Sign in with the new one."
        }
    }

    @discardableResult
    func changePassword(current: String, new: String, signOutOthers: Bool) async -> Bool {
        let described = device
        let changed = await run("Changing your password") { service in
            try await service.changePassword(current: current, new: new, signOutOthers: signOutOthers, device: described)
            self.notice = signOutOthers
                ? "Your password is changed, and every other device is signed out."
                : "Your password is changed."
        }
        if changed, signOutOthers { await reloadDevices() }
        return changed
    }

    private func finishSignIn() async {
        signInStep = .start
        email = ""
        code = ""
        name = ""
        password = ""
        demoCode = nil
        isRecovering = false
        await syncState()
        await refresh()
    }

    /// Signs this device out. Projects, plotter settings and the purchase are untouched.
    func signOut() async {
        await run("Signing out") { service in
            await service.signOut()
        }
        await syncState()
    }

    // MARK: Profile

    func saveProfile(_ patch: ProfilePatch) async {
        await run("Saving your profile") { service in
            self.customer = try await service.updateProfile(patch)
            self.notice = "Profile saved."
        }
    }

    func setCommunication(_ preferences: CommunicationPreferences) async {
        await run("Saving your choice") { service in
            self.customer = try await service.updateProfile(ProfilePatch(communication: preferences))
            self.consents = (try? await service.consents()) ?? self.consents
        }
    }

    /// `image` is a JPEG already made small enough to send.
    func setPicture(_ image: Data) async {
        await run("Saving your picture") { service in
            self.customer = try await service.setProfileImage(image, contentType: "image/jpeg")
            self.picture = image
            self.pictureVersion = self.customer?.profile.imageVersion
        }
    }

    func removePicture() async {
        await run("Removing your picture") { service in
            self.customer = try await service.removeProfileImage()
            self.picture = nil
            self.pictureVersion = nil
        }
    }

    // MARK: Devices

    func registerThisDevice(named name: String) async {
        var described = device
        described.name = name
        let done = await run("Registering \(device.platform.thisDevice)") { service in
            _ = try await service.registerThisDevice(described)
        }
        if done { await reloadDevices() }
    }

    func rename(_ device: RegisteredDevice, to name: String) async {
        let done = await run("Renaming") { service in
            _ = try await service.renameDevice(device.id, to: name)
        }
        if done { await reloadDevices() }
    }

    /// Signs a device out from here. It stays on the account, and nothing on it is deleted.
    func signOutRemotely(_ device: RegisteredDevice) async {
        let done = await run("Signing \(device.name) out") { service in
            try await service.revokeDeviceSessions(device.id)
            self.notice = "\(device.name) is signed out. Nothing stored on it was changed."
        }
        if done { await reloadDevices() }
    }

    /// Takes a device off the account. Removing this device also signs it out.
    func remove(_ device: RegisteredDevice) async {
        let done = await run("Removing \(device.name)") { service in
            try await service.removeDevice(device.id)
            self.notice = "\(device.name) was removed. Its projects and your purchase are unaffected."
        }
        guard done else { return }
        if device.isCurrent {
            // Its own session went with it. Forget the tokens here too.
            let said = notice
            await environment?.service?.signOut()
            await syncState()
            notice = said
        } else {
            await reloadDevices()
        }
    }

    func signOutOtherDevices() async {
        let done = await run("Signing out other devices") { service in
            try await service.signOutOtherDevices()
            self.notice = "Every other device is signed out. Nothing stored on them was changed."
        }
        if done { await reloadDevices() }
    }

    func end(_ session: AuthSession) async {
        let done = await run("Ending that sign-in") { service in
            try await service.revokeSession(session.id)
        }
        if done { await reloadDevices() }
    }

    private func reloadDevices() async {
        guard let service = environment?.service, isSignedIn else { return }
        do {
            devices = try await service.devices()
            if service.capabilities.sessions { sessions = try await service.sessions() }
            if service.capabilities.activityLog { events = try await service.securityEvents() }
        } catch let error as AccountError {
            await handle(error, quietlyOffline: true)
        } catch {}
    }

    // MARK: Plotters

    /// Puts the plotter set up on this device on the account: its name, model, size and
    /// firmware. How to reach it, and its calibration, stay on this device.
    func addPlotter(_ machine: MachineProfile, nickname: String) async {
        await run("Adding the plotter") { service in
            let added = try await service.addPlotter(PlotterDraft.describing(machine, nickname: nickname))
            self.plotters.append(added)
        }
    }

    func rename(_ plotter: PlotterProfileRecord, to nickname: String) async {
        await run("Renaming") { service in
            let renamed = try await service.renamePlotter(plotter.id, to: nickname)
            if let index = self.plotters.firstIndex(where: { $0.id == renamed.id }) {
                self.plotters[index] = renamed
            }
        }
    }

    /// Takes a plotter off the account. The plotter set up on this device is not touched.
    func remove(_ plotter: PlotterProfileRecord) async {
        await run("Removing the plotter") { service in
            try await service.removePlotter(plotter.id)
            self.plotters.removeAll { $0.id == plotter.id }
        }
    }

    // MARK: Purchase

    func checkPurchase(asking: Bool) async {
        guard let environment else { return }
        if asking { purchase = .checking }
        let result = await environment.purchases.check(asking: asking)
        purchase = result.status
        signedTransaction = result.signedTransaction
    }

    /// Hands Apple's signed purchase record to the account service to verify with Apple.
    func linkPurchase() async {
        guard let signed = signedTransaction else { return }
        await run("Linking your purchase") { service in
            let entitlement = try await service.verifyAppStorePurchase(signedAppTransaction: signed)
            self.entitlements.removeAll { $0.id == entitlement.id }
            self.entitlements.append(entitlement)
            self.notice = "Your purchase is linked to your account."
        }
    }

    // MARK: Leaving

    /// Everything the service holds about the customer, as a JSON document.
    func exportData() async -> Data? {
        var document: Data?
        await run("Preparing your data") { service in
            document = try await service.exportData()
        }
        return document
    }

    /// Deletes the account everywhere. This device keeps its projects, its plotter
    /// settings and its purchase. A service that asks for the password again is sent
    /// `password`; one that does not ignores it.
    @discardableResult
    func deleteAccount(password: String? = nil) async -> Bool {
        let asksForPassword = capabilities.deletionAsksForPassword
        let done = await run("Deleting your account") { service in
            if asksForPassword {
                try await service.deleteAccount(password: password ?? "")
            } else {
                try await service.deleteAccount()
            }
        }
        if done {
            isConfirmingDeletion = false
            await syncState()
            notice = "Your account and its data were deleted. Projects and plotter settings on this device are unchanged."
        } else if failure == AccountError.wrongPassword.message {
            failure = "That password is not right. Nothing was deleted."
        }
        return done
    }
}

// MARK: - Penlift's AI

extension AccountModel: PenliftAISource {
    var canAskPenliftAI: Bool { isAvailable && isSignedIn && capabilities.penliftAI }

    func penliftAICall(kind: AIKind, turns: [ClaudeTurn]) async throws -> AccountHTTPRequest {
        guard let service = environment?.service else { throw AccountError.signedOut }
        return try await service.aiCall(kind: kind, turns: turns)
    }

    func penliftAIAnswered() {
        Task { await refreshAIAllowance() }
    }

    /// Reads what is left of the allowance. Being offline leaves the last reading.
    func refreshAIAllowance() async {
        guard let service = environment?.service, isSignedIn else {
            aiAllowance = nil
            return
        }
        do {
            aiAllowance = try await service.aiAllowance()
        } catch AccountError.offline {
            return
        } catch {
            await syncState()
        }
    }

    /// The allowance in a line, for under the Generate heading.
    var aiAllowanceLine: String? {
        guard let allowance = aiAllowance else { return nil }
        if allowance.available {
            let left = max(min(allowance.dailyLimit - allowance.dailyUsed, allowance.monthlyLimit - allowance.monthlyUsed), 0)
            return "Penlift’s AI: \(left) of \(allowance.dailyLimit) requests left today."
        }
        switch allowance.reason {
        case "paused":
            return "Penlift’s AI is resting until next month. Your own key still works."
        case "not_configured":
            return "Penlift’s AI is not set up yet. Your own key still works."
        default:
            return allowance.monthlyUsed >= allowance.monthlyLimit
                ? "You have used this month’s AI requests. They come back next month."
                : "You have used today’s AI requests. They come back tomorrow."
        }
    }
}
