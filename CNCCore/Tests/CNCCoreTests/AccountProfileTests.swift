import XCTest
@testable import CNCCore

/// The profile, plotters, purchases, export, deletion and the shape of the records on the wire.
final class AccountProfileTests: XCTestCase {
    func testTheProfileCanBeFilledInAndIsTheSameOnEveryDevice() async throws {
        let server = ReferenceAccountServer()
        let mac = AccountTests.app(on: server, platform: .mac)
        let pad = AccountTests.app(on: server, platform: .ipad)
        let phone = AccountTests.app(on: server, platform: .iphone)
        let created = try await AccountTests.signIn(mac, as: "mina@example.com", on: server)

        let updated = try await mac.service.updateProfile(ProfilePatch(
            firstName: " Mina ", lastName: "Rahimi", displayName: "Mina R.", country: "ae", language: "fa",
            communication: CommunicationPreferences(productUpdates: true)
        ))
        XCTAssertEqual(updated.profile.firstName, "Mina")
        XCTAssertEqual(updated.profile.country, "AE")
        XCTAssertEqual(updated.profile.shownName, "Mina R.")
        XCTAssertEqual(updated.id, created.customer.id)
        XCTAssertEqual(updated.createdAt, created.customer.createdAt)

        for app in [pad, phone] {
            let signedIn = try await AccountTests.signIn(app, as: "mina@example.com", on: server)
            XCTAssertEqual(signedIn.customer, updated.withProductUse(at: server.now, emailUsedAt: server.now))
        }
        // A change on the phone is what the Mac reads next.
        try await phone.service.updateProfile(ProfilePatch(displayName: "Mina"))
        let onMac = try await mac.service.refreshCustomer()
        XCTAssertEqual(onMac.profile.displayName, "Mina")
        XCTAssertEqual(onMac.profile.lastName, "Rahimi", "A partial change wiped another field")
        XCTAssertEqual(app(mac).profile.displayName, "Mina")
    }

    private func app(_ app: AccountTestApp) -> Customer {
        app.store.load()!.customer
    }

    func testInvalidProfileValuesAreRefused() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)

        for patch in [
            ProfilePatch(firstName: String(repeating: "x", count: 81)),
            ProfilePatch(country: "UAE"),
            ProfilePatch(country: "1!"),
            ProfilePatch(language: String(repeating: "x", count: 36)),
        ] {
            let error = await thrownError(try await app.service.updateProfile(patch))
            guard case .invalid = error else { return XCTFail("\(patch) was accepted") }
        }
    }

    func testCommunicationChoicesStartOffAndEveryChangeIsRecorded() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        let created = try await AccountTests.signIn(app, as: "mina@example.com", on: server)
        XCTAssertEqual(created.customer.profile.communication, CommunicationPreferences())

        try await app.service.updateProfile(ProfilePatch(communication: CommunicationPreferences(productUpdates: true, offers: true)))
        server.advance(by: 60)
        try await app.service.updateProfile(ProfilePatch(communication: CommunicationPreferences(productUpdates: true, offers: false)))

        let consents = try await app.service.consents().filter { $0.kind == "offers" || $0.kind == "product_updates" }
        XCTAssertEqual(consents.map(\.kind), ["product_updates", "offers", "offers"])
        XCTAssertEqual(consents.map(\.granted), [true, true, false])
    }

    func testTheProfilePictureCanBeSetReadAndRemoved() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)
        let picture = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])

        let none = await thrownError(try await app.service.profileImage())
        XCTAssertEqual(none, .notFound)
        let withPicture = try await app.service.setProfileImage(picture, contentType: "image/jpeg")
        XCTAssertNotNil(withPicture.profile.imageVersion)
        let read = try await app.service.profileImage()
        XCTAssertEqual(read, picture)

        let tooBig = await thrownError(try await app.service.setProfileImage(Data(count: 1_000_001), contentType: "image/jpeg"))
        guard case .invalid = tooBig else { return XCTFail("A picture over 1 MB was accepted") }
        let wrongKind = await thrownError(try await app.service.setProfileImage(picture, contentType: "application/pdf"))
        guard case .invalid = wrongKind else { return XCTFail("A PDF was accepted as a picture") }

        let removed = try await app.service.removeProfileImage()
        XCTAssertNil(removed.profile.imageVersion)
    }

    func testPlottersAreKeptApartFromDevices() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)
        try await app.service.registerThisDevice(app.descriptor)

        let known = try await app.service.addPlotter(PlotterDraft.describing(.ta4, nickname: "Desk plotter"))
        let unknown = try await app.service.addPlotter(
            PlotterDraft(nickname: "Big one", model: "HomeBuilt 900", travelXMm: 900, travelYMm: 600, penLift: "servo")
        )
        XCTAssertEqual(known.compatibility.status, .supported)
        XCTAssertEqual(unknown.compatibility.status, .unverified)
        XCTAssertNotNil(unknown.compatibility.note)

        let renamed = try await app.service.renamePlotter(unknown.id, to: "Workshop plotter")
        XCTAssertEqual(renamed.nickname, "Workshop plotter")
        try await app.service.removePlotter(known.id)

        let plotters = try await app.service.plotters()
        XCTAssertEqual(plotters.map(\.nickname), ["Workshop plotter"])
        let devices = try await app.service.devices()
        XCTAssertEqual(devices.count, 1, "Removing a plotter touched the devices")

        let bad = await thrownError(try await app.service.addPlotter(
            PlotterDraft(nickname: "x", model: "y", travelXMm: 0, travelYMm: 10, penLift: "laser")
        ))
        guard case .invalid = bad else { return XCTFail("An impossible plotter was accepted") }
    }

    func testAPurchaseIsVerifiedOnceAndOnlyWhenAppleConfirmsIt() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)

        let refused = await thrownError(try await app.service.verifyAppStorePurchase(signedAppTransaction: "forged"))
        guard case .invalid = refused else { return XCTFail("An unverified purchase was accepted") }
        let none = try await app.service.entitlements()
        XCTAssertTrue(none.isEmpty)

        let bought = Date(timeIntervalSince1970: 1_790_000_000)
        server.appStoreVerifier = { jws in
            jws == "signed-by-apple" ? .init(originalPurchaseDate: bought, originalAppVersion: "1.2", environment: "Production") : nil
        }
        let first = try await app.service.verifyAppStorePurchase(signedAppTransaction: "signed-by-apple")
        let second = try await app.service.verifyAppStorePurchase(signedAppTransaction: "signed-by-apple")

        XCTAssertEqual(first.status, .verified)
        XCTAssertEqual(first.productId, "penlift")
        XCTAssertEqual(first.originalPurchaseDate, bought)
        XCTAssertEqual(second.id, first.id)
        let entitlements = try await app.service.entitlements()
        XCTAssertEqual(entitlements.count, 1)
    }

    func testTheExportHoldsEverythingOnTheAccount() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)
        try await app.service.updateProfile(ProfilePatch(firstName: "Mina"))
        let device = try await app.service.registerThisDevice(app.descriptor)
        let plotter = try await app.service.addPlotter(PlotterDraft.describing(.ta4))

        let data = try await app.service.exportData()
        let export = try AccountJSON.decoder().decode(AccountExport.self, from: data)

        XCTAssertEqual(export.formatVersion, 1)
        XCTAssertEqual(export.customer.profile.firstName, "Mina")
        XCTAssertEqual(export.devices.map(\.id), [device.id])
        XCTAssertEqual(export.plotters, [plotter])
        XCTAssertEqual(export.sessions.count, 1)
        XCTAssertEqual(export.consents.count, 2)
        XCTAssertTrue(export.securityEvents.contains { $0.kind == "device_registered" })
        // The export is a record of the account, not a way into it.
        let text = String(decoding: data, as: UTF8.self)
        let tokens = try XCTUnwrap(app.store.load()?.tokens)
        XCTAssertFalse(text.contains(tokens.accessToken))
        XCTAssertFalse(text.contains(tokens.refreshToken))
        XCTAssertFalse(text.contains("token"))
    }

    func testDeletingAnAccountEndsEverySessionAndRemovesItsData() async throws {
        let server = ReferenceAccountServer()
        server.appStoreVerifier = { _ in .init(originalPurchaseDate: Date(timeIntervalSince1970: 0), originalAppVersion: "1.0", environment: "Production") }
        let mac = AccountTests.app(on: server, platform: .mac)
        let phone = AccountTests.app(on: server, platform: .iphone)
        let bystander = AccountTests.app(on: server, platform: .ipad)
        let account = try await AccountTests.signIn(mac, as: "mina@example.com", on: server)
        let phoneIn = try await AccountTests.signIn(phone, as: "mina@example.com", on: server)
        try await AccountTests.signIn(bystander, as: "omid@example.com", on: server)
        try await bystander.service.registerThisDevice(bystander.descriptor)
        try await mac.service.updateProfile(ProfilePatch(firstName: "Mina", lastName: "Rahimi"))
        try await mac.service.setProfileImage(Data([1, 2, 3]), contentType: "image/png")
        try await mac.service.registerThisDevice(mac.descriptor)
        try await phone.service.registerThisDevice(phone.descriptor)
        try await mac.service.addPlotter(PlotterDraft.describing(.ta4))
        try await mac.service.verifyAppStorePurchase(signedAppTransaction: "jws")
        XCTAssertGreaterThan(server.recordCount(ofCustomer: account.customer.id), 8)

        try await mac.service.deleteAccount()

        // This Mac is signed out, and so is every other device, at once.
        let state = await mac.service.state
        XCTAssertEqual(state, .signedOut(.accountDeleted))
        XCTAssertNil(mac.store.load())
        let api = AccountTests.client(server)
        let access = await thrownError(try await api.call(AccountAPI.me, token: phoneIn.tokens.accessToken, as: Customer.self))
        XCTAssertEqual(access, .signedOut)
        let refresh = await thrownError(try await api.call(AccountAPI.refresh(phoneIn.tokens.refreshToken), as: SessionTokens.self))
        XCTAssertEqual(refresh, .signedOut)
        let onPhone = await thrownError(try await phone.service.devices())
        XCTAssertEqual(onPhone, .signedOut)
        let phoneState = await phone.service.state
        XCTAssertNil(phoneState.customer)
        XCTAssertNil(phone.store.load())
        // Nothing that names the customer is left.
        XCTAssertEqual(server.recordCount(ofCustomer: account.customer.id), 0)
        XCTAssertEqual(server.customerCount, 1)
        // What is kept says only that an account was deleted, and when.
        let kept = server.deletionTombstones
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept[0].kind, "account_deleted")
        XCTAssertNil(kept[0].detail)
        XCTAssertNil(kept[0].sessionId)
        // The other customer is untouched.
        let others = try await bystander.service.devices()
        XCTAssertEqual(others.count, 1)
        // The address is free again: signing in with it makes a new, empty account.
        let again = try await AccountTests.signIn(mac, as: "mina@example.com", on: server)
        XCTAssertTrue(again.isNewAccount)
        XCTAssertNotEqual(again.customer.id, account.customer.id)
        XCTAssertEqual(again.customer.profile.firstName, "")
    }

    func testDeletionCanDemandARecentSignIn() async throws {
        let server = ReferenceAccountServer()
        var settings = server.settings
        settings.deletionNeedsSignInWithin = 600
        server.settings = settings
        let app = AccountTests.app(on: server)
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)

        server.advance(by: 3600)
        let error = await thrownError(try await app.service.deleteAccount())
        XCTAssertEqual(error, .recentSignInRequired)
        let state = await app.service.state
        XCTAssertNotNil(state.customer, "A refused deletion signed the app out")

        await app.service.signOut()
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)
        try await app.service.deleteAccount()
        XCTAssertEqual(server.customerCount, 0)
    }

    func testDeletionNeedsItsConfirmation() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        let signedIn = try await AccountTests.signIn(app, as: "mina@example.com", on: server)
        let api = AccountTests.client(server)

        var request = try api.request(AccountAPI.deleteAccount, token: signedIn.tokens.accessToken)
        request.body = Data(#"{"confirmation":"yes"}"#.utf8)
        let response = try await server.send(request)

        XCTAssertEqual(response.status, 400)
        XCTAssertEqual(server.customerCount, 1)
    }

    func testSecurityEventsTellTheAccountsStory() async throws {
        let server = ReferenceAccountServer()
        let mac = AccountTests.app(on: server, platform: .mac)
        let phone = AccountTests.app(on: server, platform: .iphone)
        try await AccountTests.signIn(mac, as: "mina@example.com", on: server)
        try await AccountTests.signIn(phone, as: "mina@example.com", on: server)
        let device = try await phone.service.registerThisDevice(phone.descriptor)
        try await mac.service.revokeDeviceSessions(device.id)

        let events = try await mac.service.securityEvents()

        XCTAssertEqual(events.map(\.kind), ["session_revoked", "device_registered", "sign_in", "sign_in", "account_created"])
        XCTAssertEqual(events[0].detail, "iPhone of the test")
        XCTAssertEqual(events[0].title, "Session ended from another device")
    }

    // MARK: The wire

    func testRecordsAreSnakeCaseWithISODatesOnTheWire() throws {
        let device = RegisteredDevice(
            id: "dev_1", installationId: "0c7e", name: "Studio Mac", platform: .mac, model: "Mac15,6",
            osVersion: "27.2", appVersion: "1.3 (13)", registeredAt: Date(timeIntervalSince1970: 1_797_000_000),
            lastAuthenticatedAt: Date(timeIntervalSince1970: 1_797_000_600), sessionStatus: .signedOut, isCurrent: true
        )
        let json = String(decoding: try AccountJSON.encoder().encode(device), as: UTF8.self)

        XCTAssertEqual(json, #"{"app_version":"1.3 (13)","id":"dev_1","installation_id":"0c7e","is_current":true,"#
            + #""last_authenticated_at":"2026-12-11T14:50:00Z","model":"Mac15,6","name":"Studio Mac","os_version":"27.2","#
            + #""platform":"mac","registered_at":"2026-12-11T14:40:00Z","session_status":"signed_out"}"#)
        XCTAssertEqual(try AccountJSON.decoder().decode(RegisteredDevice.self, from: Data(json.utf8)), device)
    }

    func testAnswersWithFieldsThisVersionDoesNotKnowStillRead() throws {
        let json = #"""
        {"id":"cus_1","created_at":"2026-12-11T19:20:00Z","loyalty_tier":"gold",
         "profile":{"first_name":"Mina","last_name":"","display_name":"","email":"mina@example.com","email_verified":true,
                    "communication":{"product_updates":false,"tips_and_tutorials":false,"offers":false},"pronouns":"she"},
         "identities":[],"products":[{"product_id":"inkwell","product_name":"Inkwell","first_used_at":"2026-12-11T19:20:00Z","last_used_at":"2026-12-11T19:20:00Z"}]}
        """#
        let customer = try AccountJSON.decoder().decode(Customer.self, from: Data(json.utf8))

        XCTAssertEqual(customer.profile.firstName, "Mina")
        XCTAssertNil(customer.profile.country)
        // A product this version has never heard of is still listed.
        XCTAssertEqual(customer.products.map(\.productName), ["Inkwell"])
    }

    func testFailuresAreReadFromTheirCodes() {
        func failure(_ status: Int, _ code: String, retry: Int? = nil) -> AccountError {
            let retryField = retry.map { #","retry_after":\#($0)"# } ?? ""
            let body = Data(#"{"error":{"code":"\#(code)","message":"In words."\#(retryField)}}"#.utf8)
            return AccountAPIClient.failure(status: status, body: body)
        }
        XCTAssertEqual(failure(401, "session_revoked"), .sessionRevoked)
        XCTAssertEqual(failure(401, "token_expired"), .signedOut)
        XCTAssertEqual(failure(400, "code_invalid"), .codeInvalid)
        XCTAssertEqual(failure(410, "code_expired"), .codeExpired)
        XCTAssertEqual(failure(429, "too_many_attempts"), .codeExpired)
        XCTAssertEqual(failure(429, "rate_limited", retry: 40), .rateLimited(retryAfter: 40))
        XCTAssertEqual(failure(403, "recent_sign_in_required"), .recentSignInRequired)
        XCTAssertEqual(failure(403, "forbidden"), .forbidden)
        XCTAssertEqual(failure(404, "not_found"), .notFound)
        XCTAssertEqual(failure(422, "validation_failed"), .invalid("In words."))
        XCTAssertEqual(failure(503, "maintenance"), .server(status: 503, code: "maintenance"))
        // An answer that is not the service's at all, such as a proxy's error page.
        XCTAssertEqual(AccountAPIClient.failure(status: 502, body: Data("<html>".utf8)), .server(status: 502, code: nil))
    }
}

private extension Customer {
    /// The same account after one more sign-in with Penlift by email at `date`.
    func withProductUse(at date: Date, emailUsedAt: Date) -> Customer {
        var copy = self
        for index in copy.products.indices { copy.products[index].lastUsedAt = date }
        for index in copy.identities.indices where copy.identities[index].provider == .email {
            copy.identities[index].lastUsedAt = emailUsedAt
        }
        return copy
    }
}
