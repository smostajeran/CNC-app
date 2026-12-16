import XCTest
@testable import CNCCore

/// What happens when the account service cannot be reached, and what is never sent.
final class AccountOfflineTests: XCTestCase {
    func testAnOutageKeepsTheSignInAndTheProfileLastSeen() async throws {
        let server = ReferenceAccountServer()
        let network = RecordingTransport(server)
        let app = AccountTests.app(on: server, transport: network)
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)
        try await app.service.updateProfile(ProfilePatch(firstName: "Mina", lastName: "Rahimi"))

        network.isDown = true
        for _ in 0..<3 {
            let error = await thrownError(try await app.service.refreshCustomer())
            XCTAssertEqual(error, .offline)
        }
        let devices = await thrownError(try await app.service.devices())
        XCTAssertEqual(devices, .offline)

        // Still signed in, with the profile as last seen.
        let state = await app.service.state
        XCTAssertEqual(state.customer?.profile.shownName, "Mina Rahimi")
        XCTAssertNotNil(app.store.load())

        // And it carries on when the service is back.
        network.isDown = false
        let customer = try await app.service.refreshCustomer()
        XCTAssertEqual(customer.profile.firstName, "Mina")
    }

    func testAnOutageWhileTheAccessTokenIsExpiredDoesNotSignOut() async throws {
        let server = ReferenceAccountServer()
        let network = RecordingTransport(server)
        let app = AccountTests.app(on: server, transport: network)
        let signedIn = try await AccountTests.signIn(app, as: "mina@example.com", on: server)

        server.advance(by: 3600)
        network.isDown = true
        let error = await thrownError(try await app.service.refreshCustomer())
        XCTAssertEqual(error, .offline)
        let state = await app.service.state
        XCTAssertEqual(state.customer?.id, signedIn.customer.id)

        network.isDown = false
        _ = try await app.service.refreshCustomer()
    }

    func testARelaunchWithoutTheNetworkIsStillSignedInAndSendsNothing() async throws {
        let server = ReferenceAccountServer()
        let first = AccountTests.app(on: server)
        try await AccountTests.signIn(first, as: "mina@example.com", on: server)

        let network = RecordingTransport(server)
        network.isDown = true
        let relaunched = AccountTests.app(on: server, store: first.store, installation: first.installation, transport: network)
        let state = await relaunched.service.restore()

        XCTAssertEqual(state.customer?.profile.email, "mina@example.com")
        XCTAssertTrue(network.requests.isEmpty)
    }

    func testSigningInWhileOfflineFailsCleanly() async throws {
        let server = ReferenceAccountServer()
        server.isReachable = false
        let app = AccountTests.app(on: server)

        let error = await thrownError(try await app.service.startEmailSignIn("mina@example.com"))

        XCTAssertEqual(error, .offline)
        let state = await app.service.state
        XCTAssertEqual(state, .signedOut(nil))
        XCTAssertEqual(server.customerCount, 0)
    }

    func testSignOutWorksOfflineAndForgetsTheTokens() async throws {
        let server = ReferenceAccountServer()
        let network = RecordingTransport(server)
        let app = AccountTests.app(on: server, transport: network)
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)

        network.isDown = true
        await app.service.signOut()

        let state = await app.service.state
        XCTAssertEqual(state, .signedOut(.chosen))
        XCTAssertNil(app.store.load())
    }

    func testSignOutEndsTheSessionEvenWhenTheAccessTokenHasRunOut() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        let other = AccountTests.app(on: server, platform: .ipad)
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)
        try await AccountTests.signIn(other, as: "mina@example.com", on: server)

        server.advance(by: 3600)
        await app.service.signOut()

        let sessions = try await other.service.sessions()
        XCTAssertEqual(sessions.count, 1)
    }

    func testASignedOutAppSendsNothing() async throws {
        let server = ReferenceAccountServer()
        let network = RecordingTransport(server)
        let app = AccountTests.app(on: server, transport: network)

        await app.service.restore()
        await app.service.signOut()
        for call in [
            { _ = try await app.service.refreshCustomer() },
            { _ = try await app.service.devices() },
            { _ = try await app.service.plotters() },
            { _ = try await app.service.entitlements() },
            { _ = try await app.service.exportData() },
            { try await app.service.deleteAccount() },
            { _ = try await app.service.registerThisDevice(app.descriptor) },
        ] as [() async throws -> Void] {
            let error = await thrownError(try await call())
            XCTAssertEqual(error, .signedOut)
        }

        XCTAssertTrue(network.requests.isEmpty, "A signed-out app sent \(network.requests.count) requests")
    }

    // MARK: What leaves the device

    func testAPlotterRecordCarriesNoConnectionOrCalibration() throws {
        var machine = MachineProfile.ta4
        machine.name = "Bachin 3C TA4"
        machine.buildInfo = "[VER:1.3b.20211103:HomeWiFi-5G]\n[OPT:VNMSL,35,255,3]\n[MSG:Using machine:ESP32]"
        machine.baudRate = 57_600
        machine.stepsPerMmX = 80.123
        machine.homingDirInvertMask = 3
        machine.penUpZ = 4.4

        let draft = PlotterDraft.describing(machine, nickname: "  Studio plotter ")
        let json = String(decoding: try AccountJSON.encoder().encode(draft), as: UTF8.self)

        XCTAssertEqual(draft.nickname, "Studio plotter")
        XCTAssertEqual(draft.model, "Bachin 3C TA4")
        XCTAssertEqual(draft.controller, "1.3b.20211103")
        XCTAssertEqual(draft.penLift, "motor")
        // Only these six facts exist to be sent.
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]).keys.sorted()
        XCTAssertEqual(keys, ["controller", "model", "nickname", "pen_lift", "travel_x_mm", "travel_y_mm"])
        for secret in ["HomeWiFi", "57600", "80.123", "4.4", "OPT", "ESP32"] {
            XCTAssertFalse(json.contains(secret), "The plotter record contains \(secret)")
        }
    }

    func testAWholeAccountLifeTalksOnlyToTheAccountServiceOverHTTPS() async throws {
        let server = ReferenceAccountServer()
        server.appStoreVerifier = { _ in .init(originalPurchaseDate: Date(timeIntervalSince1970: 0), originalAppVersion: "1.0", environment: "Production") }
        let network = RecordingTransport(server)
        let app = AccountTests.app(on: server, transport: network)

        let tokens = try await AccountTests.signIn(app, as: "mina@example.com", on: server).tokens
        try await app.service.updateProfile(ProfilePatch(firstName: "Mina", country: "AE", language: "en"))
        try await app.service.registerThisDevice(app.descriptor)
        try await app.service.addPlotter(PlotterDraft.describing(.ta4))
        try await app.service.verifyAppStorePurchase(signedAppTransaction: "jws")
        _ = try await app.service.devices()
        _ = try await app.service.exportData()
        try await app.service.deleteAccount()

        XCTAssertFalse(network.requests.isEmpty)
        for request in network.requests {
            XCTAssertEqual(request.url.scheme, "https")
            XCTAssertEqual(request.url.host, AccountTests.baseURL.host)
            XCTAssertNil(request.url.query, "A request put data in its address")
            // Tokens travel in the Authorization header only.
            let body = String(decoding: request.body ?? Data(), as: UTF8.self)
            XCTAssertFalse(body.contains(tokens.refreshToken), "\(request.url.path) carried the refresh token")
            XCTAssertFalse(body.contains(tokens.accessToken), "\(request.url.path) carried the access token in its body")
            XCTAssertFalse(request.url.absoluteString.contains(tokens.accessToken))
        }
    }
}
