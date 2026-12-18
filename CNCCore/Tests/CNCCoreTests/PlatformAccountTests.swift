import XCTest
@testable import CNCCore

/// Penlift accounts on the Sasan Platform: email and password, a confirmation link, one
/// device per sign-in, and Penlift's AI asked with the same sign-in. The stand-in server is
/// written from the platform's published contract.
final class PlatformAccountTests: XCTestCase {
    private var server: ReferencePlatformServer!
    private let password = "correct horse battery"

    private struct App {
        let service: PlatformAccountService
        let store: MemoryCredentialStore
        let installation: MemoryInstallationIdentity
    }

    override func setUp() {
        super.setUp()
        server = ReferencePlatformServer()
    }

    private func app(
        store: MemoryCredentialStore = MemoryCredentialStore(),
        installation: MemoryInstallationIdentity = MemoryInstallationIdentity(),
        withAI: Bool = true
    ) -> App {
        let api = AccountAPIClient(baseURL: URL(string: "https://api.platform.invalid")!, transport: server, clientName: "Penlift/test")!
        let ai = withAI
            ? AccountAPIClient(baseURL: URL(string: "https://ai.platform.invalid")!, transport: server, clientName: "Penlift/test")
            : nil
        let service = PlatformAccountService(
            api: api, ai: ai, product: "penlift", store: store, installation: installation,
            now: { [server] in server!.now }
        )
        return App(service: service, store: store, installation: installation)
    }

    private func device(_ name: String = "Ada's Mac", _ platform: DevicePlatform = .mac) -> DeviceDescriptor {
        DeviceDescriptor(name: name, platform: platform, osVersion: "27.2", appVersion: "1.3")
    }

    /// Makes an account the way its owner would: sign up, open the link in the email, sign in.
    @discardableResult
    private func join(_ app: App, as email: String = "ada@example.test", name: String = "Ada Lovelace") async throws -> Customer {
        try await app.service.signUp(name: name, email: email, password: password)
        try server.openConfirmationLink(for: email)
        return try await app.service.signIn(email: email, password: password, device: device())
    }

    // MARK: What is switched on

    func testItSaysWhatThePlatformOffers() async throws {
        var offered = try await app().service.availability()
        XCTAssertEqual(offered, AccountAvailability(signIn: true, signUp: true, passwordRecovery: true))

        server.settings.signUpEnabled = false
        offered = try await app().service.availability()
        XCTAssertEqual(offered, AccountAvailability(signIn: true, signUp: false, passwordRecovery: false))

        // As the platform answers today: customers are not switched on.
        server.settings.signInEnabled = false
        offered = try await app().service.availability()
        XCTAssertEqual(offered, AccountAvailability(signIn: false, signUp: false, passwordRecovery: false))
        do {
            _ = try await app().service.signIn(email: "ada@example.test", password: password, device: device())
            XCTFail("signed in to a platform with customers switched off")
        } catch {
            XCTAssertEqual(error as? AccountError, .unavailable)
        }
    }

    func testItsAbilitiesAreThePlatforms() {
        let abilities = app().service.capabilities
        XCTAssertEqual(abilities.signInMethod, .password)
        XCTAssertTrue(abilities.changesPassword && abilities.penliftAI)
        XCTAssertTrue(abilities.deletesAccount && abilities.deletionAsksForPassword)
        XCTAssertFalse(abilities.plotters || abilities.exportsData || abilities.editsProfile)
        XCTAssertFalse(app(withAI: false).service.capabilities.penliftAI)
    }

    // MARK: Making an account and signing in

    func testAnAccountNeedsItsEmailConfirmedBeforeItCanSignIn() async throws {
        let app = app()
        try await app.service.signUp(name: "Ada Lovelace", email: " Ada@Example.test ", password: password)
        let mail = try XCTUnwrap(server.latestMail(to: "ada@example.test"))
        XCTAssertEqual(mail.kind, .confirmation)
        let state = await app.service.state
        XCTAssertEqual(state, .signedOut(nil), "signing up must not sign anyone in")

        do {
            _ = try await app.service.signIn(email: "ada@example.test", password: password, device: device())
            XCTFail("signed in before the address was confirmed")
        } catch {
            XCTAssertEqual(error as? AccountError, .emailNotConfirmed)
        }

        try server.openConfirmationLink(for: "ada@example.test")
        let customer = try await app.service.signIn(email: "ADA@example.test", password: password, device: device())
        XCTAssertEqual(customer.profile.email, "ada@example.test")
        XCTAssertEqual(customer.profile.shownName, "Ada Lovelace")
        XCTAssertTrue(customer.profile.emailVerified)
        let now = await app.service.state
        XCTAssertEqual(now.customer?.id, customer.id)
    }

    func testWhatIsTypedIsCheckedBeforeAnythingIsSent() async throws {
        let app = app()
        let before = server.requests.count
        for (name, email, word) in [
            ("", "ada@example.test", password), ("Ada", "not an address", password), ("Ada", "ada@example.test", "too short"),
        ] {
            do {
                try await app.service.signUp(name: name, email: email, password: word)
                XCTFail("accepted \(name) / \(email) / \(word)")
            } catch {
                guard case .invalid = error as? AccountError else { return XCTFail("\(error)") }
            }
        }
        XCTAssertEqual(server.requests.count, before)
        XCTAssertEqual(PlatformAccountService.passwordProblem("too short"), "Use at least 12 characters.")
        XCTAssertNil(PlatformAccountService.passwordProblem(password))
    }

    func testAWrongPasswordAndAnUnknownAddressReadTheSame() async throws {
        let app = app()
        try await join(app)
        await app.service.signOut()
        for (email, word) in [("ada@example.test", "not the password!"), ("nobody@example.test", password)] {
            do {
                _ = try await app.service.signIn(email: email, password: word, device: device())
                XCTFail("signed in as \(email)")
            } catch {
                XCTAssertEqual(error as? AccountError, .wrongPassword)
            }
        }
    }

    func testAnAddressCanOnlyHaveOneAccount() async throws {
        let app = app()
        try await join(app)
        do {
            try await app.service.signUp(name: "Someone Else", email: "ada@example.test", password: password)
            XCTFail("made a second account for the same address")
        } catch {
            guard case .invalid(let message) = error as? AccountError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("already has an account"), message)
        }
    }

    func testTheConfirmationCanBeSentAgain() async throws {
        let app = app()
        try await app.service.signUp(name: "Ada", email: "ada@example.test", password: password)
        let first = server.mail.count
        try await app.service.resendConfirmation(email: "ada@example.test")
        XCTAssertEqual(server.mail.count, first + 1)
        XCTAssertEqual(server.mail.last?.kind, .confirmation)
    }

    // MARK: Staying signed in

    func testASignInIsKeptAndPickedUpAgain() async throws {
        let first = app()
        let customer = try await join(first)
        let kept = try XCTUnwrap(first.store.load())
        XCTAssertEqual(kept.customer.id, customer.id)
        XCTAssertFalse(kept.tokens.accessToken.isEmpty)

        // The next launch: the same keychain, a new service.
        let again = app(store: first.store, installation: first.installation)
        let restored = await again.service.restore()
        XCTAssertEqual(restored.customer?.id, customer.id)
        let fresh = try await again.service.refreshCustomer()
        XCTAssertEqual(fresh.profile.email, "ada@example.test")
    }

    func testASignInThatCannotBeKeptIsNotKept() async throws {
        let store = MemoryCredentialStore()
        let app = app(store: store)
        try await app.service.signUp(name: "Ada", email: "ada@example.test", password: password)
        try server.openConfirmationLink(for: "ada@example.test")
        store.refusesToSave = true
        do {
            _ = try await app.service.signIn(email: "ada@example.test", password: password, device: device())
            XCTFail("kept a sign-in the keychain refused")
        } catch {
            guard case .invalid = error as? AccountError else { return XCTFail("\(error)") }
        }
        let state = await app.service.state
        XCTAssertEqual(state, .signedOut(nil))
        XCTAssertEqual(server.liveSessions(of: "ada@example.test"), 0, "the sign-in was left open on the platform")
    }

    func testSigningOutEndsTheSignInOnThePlatformToo() async throws {
        let app = app()
        try await join(app)
        let token = try XCTUnwrap(app.store.load()).tokens.accessToken
        await app.service.signOut()
        let state = await app.service.state
        XCTAssertEqual(state, .signedOut(.chosen))
        XCTAssertNil(app.store.load())
        XCTAssertFalse(server.accepts(token))
    }

    func testASignInEndedElsewhereSignsThisCopyOut() async throws {
        let app = app()
        try await join(app)
        server.endEverySession(of: "ada@example.test")
        do {
            _ = try await app.service.refreshCustomer()
            XCTFail("a dead sign-in still worked")
        } catch {
            XCTAssertEqual(error as? AccountError, .sessionRevoked)
        }
        let state = await app.service.state
        XCTAssertEqual(state, .signedOut(.revokedElsewhere))
        XCTAssertNil(app.store.load())
    }

    func testBeingOfflineKeepsTheSignIn() async throws {
        let app = app()
        try await join(app)
        server.reachable = false
        do {
            _ = try await app.service.refreshCustomer()
            XCTFail("reached a server that is off")
        } catch {
            XCTAssertEqual(error as? AccountError, .offline)
        }
        let state = await app.service.state
        XCTAssertNotNil(state.customer)
    }

    // MARK: Devices

    func testSigningInRegistersThisDevice() async throws {
        let app = app()
        try await join(app)
        let devices = try await app.service.devices()
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices.first?.name, "Ada's Mac")
        XCTAssertEqual(devices.first?.platform, .mac)
        XCTAssertEqual(devices.first?.appVersion, "1.3")
        XCTAssertEqual(devices.first?.sessionStatus, .active)
        XCTAssertEqual(devices.first?.isCurrent, true)
        // Only what the platform asks for is sent: no model, no system version, no serial.
        let sent = try XCTUnwrap(server.lastBody(to: "/v1/customer/products/penlift/devices"))
        XCTAssertEqual(Set(sent.keys), ["installation_id", "name", "platform", "app_version"])
        XCTAssertEqual(sent["platform"] as? String, "macos")
        XCTAssertEqual(sent["installation_id"] as? String, app.installation.installationId())
    }

    func testTheSameCopySigningInAgainKeepsOneDevice() async throws {
        let app = app()
        try await join(app)
        await app.service.signOut()
        _ = try await app.service.signIn(email: "ada@example.test", password: password, device: device("Ada's Mac, renamed"))
        let devices = try await app.service.devices()
        XCTAssertEqual(devices.map(\.name), ["Ada's Mac, renamed"])
    }

    func testAnotherDeviceCanBeSignedOutFromHere() async throws {
        let mac = app()
        try await join(mac)
        let phone = app()
        _ = try await phone.service.signIn(email: "ada@example.test", password: password, device: device("Ada's iPhone", .iphone))

        let seen = try await mac.service.devices()
        XCTAssertEqual(Set(seen.map(\.name)), ["Ada's Mac", "Ada's iPhone"])
        XCTAssertEqual(seen.filter(\.isCurrent).map(\.name), ["Ada's Mac"])
        let other = try XCTUnwrap(seen.first { !$0.isCurrent })
        XCTAssertEqual(other.platform, .iphone)

        try await mac.service.removeDevice(other.id)
        let left = try await mac.service.devices()
        XCTAssertEqual(left.map(\.name), ["Ada's Mac"])
        do {
            _ = try await phone.service.refreshCustomer()
            XCTFail("the removed phone is still signed in")
        } catch {
            XCTAssertEqual(error as? AccountError, .sessionRevoked)
        }
    }

    func testTooManyDevicesIsSaidInWords() async throws {
        server.settings.maxDevices = 1
        let mac = app()
        try await join(mac)
        do {
            _ = try await app().service.signIn(email: "ada@example.test", password: password, device: device("Second Mac"))
            XCTFail("went over the device ceiling")
        } catch {
            guard case .invalid(let message) = error as? AccountError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("Too many devices"), message)
        }
        XCTAssertEqual(server.liveSessions(of: "ada@example.test"), 1, "the refused sign-in was left open")
    }

    // MARK: Passwords

    func testAForgottenPasswordIsResetWithTheEmailedCode() async throws {
        let app = app()
        try await join(app)
        try await app.service.requestPasswordReset(email: "ada@example.test")
        let mail = try XCTUnwrap(server.latestMail(to: "ada@example.test"))
        XCTAssertEqual(mail.kind, .reset)
        let code = try XCTUnwrap(mail.code)

        do {
            try await app.service.resetPassword(code: "not-the-code", newPassword: "a brand new password")
            XCTFail("reset with a wrong code")
        } catch {
            XCTAssertEqual(error as? AccountError, .codeExpired)
        }
        try await app.service.resetPassword(code: " \(code) ", newPassword: "a brand new password")
        // Every sign-in ended with the old password.
        do {
            _ = try await app.service.refreshCustomer()
            XCTFail("the old sign-in survived a reset")
        } catch {
            XCTAssertEqual(error as? AccountError, .sessionRevoked)
        }
        _ = try await app.service.signIn(email: "ada@example.test", password: "a brand new password", device: device())
    }

    func testAskingToResetAnUnknownAddressLooksTheSame() async throws {
        try await app().service.requestPasswordReset(email: "nobody@example.test")
        XCTAssertNil(server.latestMail(to: "nobody@example.test"))
    }

    func testThePasswordCanBeChangedWhileSignedIn() async throws {
        let mac = app()
        try await join(mac)
        let phone = app()
        _ = try await phone.service.signIn(email: "ada@example.test", password: password, device: device("Ada's iPhone", .iphone))

        do {
            try await mac.service.changePassword(current: "not the password!", new: "another long password", signOutOthers: true, device: device())
            XCTFail("changed the password without knowing it")
        } catch {
            XCTAssertEqual(error as? AccountError, .wrongPassword)
        }
        try await mac.service.changePassword(current: password, new: "another long password", signOutOthers: true, device: device())
        // This copy stays signed in, with the token the platform issued in exchange.
        let still = try await mac.service.refreshCustomer()
        XCTAssertEqual(still.profile.email, "ada@example.test")
        let devices = try await mac.service.devices()
        XCTAssertEqual(devices.filter(\.isCurrent).map(\.name), ["Ada's Mac"], "this copy lost its device with the old sign-in")
        do {
            _ = try await phone.service.refreshCustomer()
            XCTFail("the other device stayed signed in")
        } catch {
            XCTAssertEqual(error as? AccountError, .sessionRevoked)
        }
    }

    // MARK: Deleting the account

    func testAnAccountIsDeletedWithItsPasswordAndEverySignInEnds() async throws {
        let mac = app()
        try await join(mac)
        let phone = app()
        _ = try await phone.service.signIn(email: "ada@example.test", password: password, device: device("Ada's iPhone", .iphone))

        do {
            try await mac.service.deleteAccount(password: "not the password!")
            XCTFail("deleted the account without knowing its password")
        } catch {
            XCTAssertEqual(error as? AccountError, .wrongPassword)
        }
        let kept = await mac.service.state
        XCTAssertEqual(kept, .signedIn(try XCTUnwrap(mac.store.load()).customer), "a wrong password signed this copy out")

        let token = try XCTUnwrap(mac.store.load()).tokens.accessToken
        try await mac.service.deleteAccount(password: password)
        XCTAssertEqual(server.lastBody(to: "/v1/customer/me/delete") as? [String: String], ["password": password])
        let state = await mac.service.state
        XCTAssertEqual(state, .signedOut(.accountDeleted))
        XCTAssertNil(mac.store.load(), "the deleted account's sign-in was kept on this device")
        XCTAssertFalse(server.accepts(token))
        do {
            _ = try await phone.service.refreshCustomer()
            XCTFail("the other device stayed signed in to a deleted account")
        } catch {
            XCTAssertEqual(error as? AccountError, .sessionRevoked)
        }
        do {
            _ = try await mac.service.signIn(email: "ada@example.test", password: password, device: device())
            XCTFail("a deleted account signed in")
        } catch {
            XCTAssertEqual(error as? AccountError, .wrongPassword)
        }
        // The address is free for a new account.
        let again = try await join(app(), as: "ada@example.test")
        XCTAssertEqual(again.profile.email, "ada@example.test")
    }

    func testNoPasswordIsNotSentAtAll() async throws {
        let app = app()
        try await join(app)
        let before = server.requests.count
        do {
            try await app.service.deleteAccount(password: "")
            XCTFail("asked to delete with no password")
        } catch {
            XCTAssertEqual(error as? AccountError, .wrongPassword)
        }
        XCTAssertEqual(server.requests.count, before)
        let state = await app.service.state
        XCTAssertNotEqual(state, .signedOut(.accountDeleted))
    }

    func testGuessingThePasswordIsStoppedAndSaysHowLongToWait() async throws {
        let app = app()
        try await join(app)
        for guess in 1...5 {
            do {
                try await app.service.deleteAccount(password: "guess number \(guess)")
                XCTFail("a guess deleted the account")
            } catch {
                XCTAssertEqual(error as? AccountError, .wrongPassword)
            }
        }
        do {
            try await app.service.deleteAccount(password: password)
            XCTFail("the right password got through after five wrong ones")
        } catch {
            XCTAssertEqual(error as? AccountError, .rateLimited(retryAfter: 300))
        }
        let state = await app.service.state
        XCTAssertNotEqual(state, .signedOut(.accountDeleted), "being stopped signed this copy out")
        server.advance(by: 300)
        try await app.service.deleteAccount(password: password)
        let gone = await app.service.state
        XCTAssertEqual(gone, .signedOut(.accountDeleted))
    }

    func testDeletingAfterTheSignInEndedElsewhereSignsThisCopyOut() async throws {
        let app = app()
        try await join(app)
        server.endEverySession(of: "ada@example.test")
        do {
            try await app.service.deleteAccount(password: password)
            XCTFail("a dead sign-in deleted the account")
        } catch {
            XCTAssertEqual(error as? AccountError, .sessionRevoked)
        }
        let state = await app.service.state
        XCTAssertEqual(state, .signedOut(.revokedElsewhere))
    }

    // MARK: Answers as the platform really writes them

    func testDatesWithFractionsOfASecondAreRead() async throws {
        let app = app()
        let customer = try await join(app)
        // The platform writes dates as JavaScript does: 2026-12-18T16:00:52.123Z.
        XCTAssertEqual(customer.createdAt.timeIntervalSince1970, server.now.timeIntervalSince1970, accuracy: 1)
        let devices = try await app.service.devices()
        XCTAssertNotNil(devices.first?.lastAuthenticatedAt)
        XCTAssertNotNil(PlatformJSON.date("2026-12-18T16:00:52.123Z"))
        XCTAssertNotNil(PlatformJSON.date("2026-12-18T16:00:52Z"))
        XCTAssertNil(PlatformJSON.date("yesterday"))
    }

    func testBothWaysThePlatformWritesAnErrorAreUnderstood() {
        let own = Data(#"{"error":{"code":"device_limit","message":"Too many devices are signed in for this product. Revoke one first."}}"#.utf8)
        XCTAssertEqual(
            PlatformAccountService.failure(status: 409, headers: [:], body: own, signingIn: false),
            .invalid("Too many devices are signed in for this product. Revoke one first.")
        )
        let library = Data(#"{"code":"INVALID_EMAIL_OR_PASSWORD","message":"Invalid email or password"}"#.utf8)
        XCTAssertEqual(PlatformAccountService.failure(status: 401, headers: [:], body: library, signingIn: true), .wrongPassword)
        XCTAssertEqual(PlatformAccountService.failure(status: 401, headers: [:], body: own, signingIn: false), .sessionRevoked)
        XCTAssertEqual(
            PlatformAccountService.failure(status: 429, headers: ["Retry-After": "60"], body: Data(), signingIn: true),
            .rateLimited(retryAfter: 60)
        )
        XCTAssertEqual(
            PlatformAccountService.failure(status: 503, headers: [:], body: Data(#"{"error":{"code":"not_configured","message":"x"}}"#.utf8), signingIn: false),
            .unavailable
        )
        XCTAssertEqual(PlatformAccountService.failure(status: 502, headers: [:], body: Data("<html>".utf8), signingIn: false), .server(status: 502, code: nil))
    }

    func testTheSignInGoesOnlyToThePlatformAndTheAIService() async throws {
        let app = app()
        try await join(app)
        _ = try await app.service.devices()
        _ = try await app.service.aiAllowance()
        let token = try XCTUnwrap(app.store.load()).tokens.accessToken
        for request in server.requests {
            XCTAssertEqual(request.url.scheme, "https")
            XCTAssertTrue(["api.platform.invalid", "ai.platform.invalid"].contains(request.url.host ?? ""), request.url.absoluteString)
            // The password is in a body twice at most: signing up and signing in.
            XCTAssertFalse(request.url.absoluteString.contains(password.replacingOccurrences(of: " ", with: "%20")))
            XCTAssertFalse(request.url.absoluteString.contains(token))
        }
        let withPassword = server.requests.filter { String(decoding: $0.body ?? Data(), as: UTF8.self).contains(password) }
        XCTAssertEqual(withPassword.map(\.url.path), ["/v1/customer/auth/sign-up/email", "/v1/customer/auth/sign-in/email"])
    }

    // MARK: Penlift's AI

    func testPenliftsAIIsAskedWithThePlatformSignIn() async throws {
        server.aiUpstream = { _ in AIUpstreamReply(status: 200, body: Data("data: {\"type\":\"message_stop\"}\n\n".utf8)) }
        let app = app()
        try await join(app)
        let allowance = try await app.service.aiAllowance()
        XCTAssertTrue(allowance.available)
        XCTAssertEqual(allowance.dailyLimit, 5)

        let call = try await app.service.aiCall(kind: .drawing, turns: [ClaudeTurn(role: .user, text: "A kite")])
        XCTAssertEqual(call.method, "POST")
        XCTAssertEqual(call.url.absoluteString, "https://ai.platform.invalid/v1/customer/products/penlift/ai/messages")
        XCTAssertEqual(call.headers["Accept"], "text/event-stream")
        let answer = try await server.send(call)
        XCTAssertEqual(answer.status, 200)
        let used = try await app.service.aiAllowance()
        XCTAssertEqual(used.dailyUsed, 1)

        // Someone signed out cannot ask, and neither can a made-up token.
        var forged = call
        forged.headers["Authorization"] = "Bearer made-up"
        let refused = try await server.send(forged)
        XCTAssertEqual(refused.status, 401)
        await app.service.signOut()
        do {
            _ = try await app.service.aiCall(kind: .drawing, turns: [ClaudeTurn(role: .user, text: "A kite")])
            XCTFail("a signed-out copy could still ask")
        } catch {
            XCTAssertEqual(error as? AccountError, .signedOut)
        }
    }

    func testWithNoAIServiceTheAccountStillWorks() async throws {
        let app = app(withAI: false)
        try await join(app)
        do {
            _ = try await app.service.aiAllowance()
            XCTFail("asked an AI service that is not set up")
        } catch {
            XCTAssertEqual(error as? AccountError, .unavailable)
        }
    }

    func testTheAllowanceRunsOutAndComesBack() async throws {
        server.settings.ai.dailyRequests = 2
        server.aiUpstream = { _ in AIUpstreamReply(status: 200, body: Data("data: {\"type\":\"message_stop\"}\n\n".utf8)) }
        let app = app()
        try await join(app)
        for _ in 0..<2 {
            let call = try await app.service.aiCall(kind: .summary, turns: [ClaudeTurn(role: .user, text: "Shorten this.")])
            let answer = try await server.send(call)
            XCTAssertEqual(answer.status, 200)
        }
        let call = try await app.service.aiCall(kind: .summary, turns: [ClaudeTurn(role: .user, text: "Shorten this.")])
        let refused = try await server.send(call)
        XCTAssertEqual(refused.status, 409)
        XCTAssertEqual(
            AIRefusal.failure(status: refused.status, body: refused.body),
            .other("You have used today's 2 AI requests. They come back tomorrow.")
        )
        server.advance(by: 24 * 60 * 60)
        let tomorrow = try await app.service.aiAllowance()
        XCTAssertTrue(tomorrow.available)
        XCTAssertEqual(tomorrow.dailyUsed, 0)
    }

    // MARK: What the platform does not offer

    func testWhatThePlatformLacksIsRefusedHereWithoutACall() async throws {
        let app = app()
        try await join(app)
        let before = server.requests.count
        do {
            // The platform deletes only with the password.
            try await app.service.deleteAccount()
            XCTFail("deleted an account without its password")
        } catch {
            XCTAssertEqual(error as? AccountError, .unavailable)
        }
        do {
            _ = try await app.service.plotters()
            XCTFail("listed plotters the platform does not keep")
        } catch {
            XCTAssertEqual(error as? AccountError, .unavailable)
        }
        XCTAssertEqual(server.requests.count, before)
    }
}

/// The ledger behind Penlift's AI, by itself: what the relay service does with a request.
final class AILedgerTests: XCTestCase {
    private let settings = AISettings()
    private let noon = Date(timeIntervalSince1970: 1_797_595_200) // 2026-12-18 12:00 UTC
    private func ask(_ text: String = "A kite") -> AIMessagesRequest {
        AIMessagesRequest(kind: .drawing, turns: [ClaudeTurn(role: .user, text: text)])
    }

    func testARequestIsCountedAndItsCostAddedWhenItFinishes() throws {
        var ledger = AILedger()
        let grant = try ledger.grant(ask(), to: "c1", at: noon, settings: settings, configured: true).get()
        XCTAssertEqual(ledger.allowance(of: "c1", at: noon, settings: settings, configured: true).dailyUsed, 1)
        XCTAssertEqual(ledger.allowance(of: "c2", at: noon, settings: settings, configured: true).dailyUsed, 0)
        ledger.finish(grant, usage: AIUsage(inputTokens: 1_000_000, outputTokens: 1_000_000), settings: settings)
        XCTAssertEqual(ledger.spend(inMonthOf: noon), 24.0, accuracy: 0.001)
        // Closing it twice adds nothing.
        ledger.finish(grant, usage: AIUsage(inputTokens: 1_000_000, outputTokens: 1_000_000), settings: settings)
        XCTAssertEqual(ledger.spend(inMonthOf: noon), 24.0, accuracy: 0.001)
    }

    func testARequestThatGotNothingIsGivenBack() throws {
        var ledger = AILedger()
        let grant = try ledger.grant(ask(), to: "c1", at: noon, settings: settings, configured: true).get()
        ledger.finish(grant, usage: nil, settings: settings)
        XCTAssertEqual(ledger.allowance(of: "c1", at: noon, settings: settings, configured: true).dailyUsed, 0)
    }

    func testTheRefusalsCarryTheirStatusCodeAndWords() {
        var ledger = AILedger()
        var tight = settings
        tight.dailyRequests = 1
        _ = ledger.grant(ask(), to: "c1", at: noon, settings: tight, configured: true)
        guard case .failure(let used) = ledger.grant(ask(), to: "c1", at: noon, settings: tight, configured: true) else {
            return XCTFail("went over the allowance")
        }
        XCTAssertEqual(used.status, 409)
        XCTAssertEqual(used.code, "ai_allowance_used")
        XCTAssertEqual(used.retryAfter, 12 * 60 * 60)

        guard case .failure(let off) = ledger.grant(ask(), to: "c2", at: noon, settings: settings, configured: false) else {
            return XCTFail("granted with no key")
        }
        XCTAssertEqual(off.status, 503)
        XCTAssertEqual(off.code, "ai_not_configured")

        guard case .failure(let empty) = ledger.grant(ask("   "), to: "c2", at: noon, settings: settings, configured: true) else {
            return XCTFail("granted an empty request")
        }
        XCTAssertEqual(empty.status, 422)

        var spent = AILedger()
        let grant = try? spent.grant(ask(), to: "c1", at: noon, settings: settings, configured: true).get()
        spent.finish(grant!, usage: AIUsage(inputTokens: 5_000_000, outputTokens: 2_000_000), settings: settings)
        guard case .failure(let paused) = spent.grant(ask(), to: "c3", at: noon, settings: settings, configured: true) else {
            return XCTFail("granted past the ceiling")
        }
        XCTAssertEqual(paused.code, "ai_paused")
    }

    func testItSurvivesBeingSavedAndRead() throws {
        var ledger = AILedger()
        _ = ledger.grant(ask(), to: "c1", at: noon, settings: settings, configured: true)
        let saved = try JSONEncoder().encode(ledger)
        var read = try JSONDecoder().decode(AILedger.self, from: saved)
        XCTAssertEqual(read.allowance(of: "c1", at: noon, settings: settings, configured: true).dailyUsed, 1)
        read.forget("c1")
        XCTAssertEqual(read.allowance(of: "c1", at: noon, settings: settings, configured: true).dailyUsed, 0)
    }
}
