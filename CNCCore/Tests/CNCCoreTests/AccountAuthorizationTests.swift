import XCTest
@testable import CNCCore

/// One customer can never read or change another's records, whatever IDs they send.
final class AccountAuthorizationTests: XCTestCase {
    private struct World {
        let server: ReferenceAccountServer
        let mina: AccountTestApp
        let omid: AccountTestApp
        let minaToken: String
        let omidToken: String
        let minaDevice: RegisteredDevice
        let minaPlotter: PlotterProfileRecord
        let minaSession: String
    }

    private func world() async throws -> World {
        let server = ReferenceAccountServer()
        server.appStoreVerifier = { _ in .init(originalPurchaseDate: server.now, originalAppVersion: "1.0", environment: "Production") }
        let mina = AccountTests.app(on: server)
        let omid = AccountTests.app(on: server, platform: .ipad)
        let minaIn = try await AccountTests.signIn(mina, as: "mina@example.com", on: server)
        let omidIn = try await AccountTests.signIn(omid, as: "omid@example.com", on: server)
        let device = try await mina.service.registerThisDevice(mina.descriptor)
        let plotter = try await mina.service.addPlotter(
            PlotterDraft(nickname: "Studio plotter", model: "TA-4", travelXMm: 298, travelYMm: 199, penLift: "motor")
        )
        try await mina.service.updateProfile(ProfilePatch(firstName: "Mina", lastName: "Rahimi", country: "AE"))
        try await mina.service.verifyAppStorePurchase(signedAppTransaction: "jws")
        return World(
            server: server, mina: mina, omid: omid,
            minaToken: minaIn.tokens.accessToken, omidToken: omidIn.tokens.accessToken,
            minaDevice: device, minaPlotter: plotter, minaSession: minaIn.tokens.sessionId
        )
    }

    func testEachCustomerSeesOnlyTheirOwnRecords() async throws {
        let w = try await world()

        let profile = try await w.omid.service.refreshCustomer()
        let devices = try await w.omid.service.devices()
        let sessions = try await w.omid.service.sessions()
        let plotters = try await w.omid.service.plotters()
        let entitlements = try await w.omid.service.entitlements()
        let events = try await w.omid.service.securityEvents()
        let export = try await w.omid.service.exportData()

        XCTAssertEqual(profile.profile.email, "omid@example.com")
        XCTAssertEqual(profile.profile.firstName, "")
        XCTAssertTrue(devices.isEmpty)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertTrue(plotters.isEmpty)
        XCTAssertTrue(entitlements.isEmpty)
        XCTAssertFalse(events.contains { $0.detail == w.minaDevice.name })
        let text = String(decoding: export, as: UTF8.self)
        for secret in ["mina@example.com", "Rahimi", w.minaDevice.id, w.minaPlotter.id, "Studio plotter"] {
            XCTAssertFalse(text.contains(secret), "Omid's export contains \(secret)")
        }
    }

    func testAnotherCustomersIDsAreAnsweredAsIfTheyDidNotExist() async throws {
        let w = try await world()

        let rename = await thrownError(try await w.omid.service.renameDevice(w.minaDevice.id, to: "Mine now"))
        let remove = await thrownError(try await w.omid.service.removeDevice(w.minaDevice.id))
        let revoke = await thrownError(try await w.omid.service.revokeDeviceSessions(w.minaDevice.id))
        let session = await thrownError(try await w.omid.service.revokeSession(w.minaSession))
        let plotterRename = await thrownError(try await w.omid.service.renamePlotter(w.minaPlotter.id, to: "Mine now"))
        let plotterRemove = await thrownError(try await w.omid.service.removePlotter(w.minaPlotter.id))
        let unknown = await thrownError(try await w.omid.service.removeDevice("dev_does_not_exist"))

        for error in [rename, remove, revoke, session, plotterRename, plotterRemove] {
            XCTAssertEqual(error, unknown)
            XCTAssertEqual(error, .notFound)
        }
        // And nothing of Mina's changed.
        let devices = try await w.mina.service.devices()
        XCTAssertEqual(devices.map(\.name), [w.minaDevice.name])
        XCTAssertEqual(devices.first?.sessionStatus, .active)
        let plotters = try await w.mina.service.plotters()
        XCTAssertEqual(plotters.map(\.nickname), ["Studio plotter"])
        let stillIn = try await w.mina.service.refreshCustomer()
        XCTAssertEqual(stillIn.profile.firstName, "Mina")
    }

    func testACopyOfTheAppCanRegisterOnlyItself() async throws {
        let w = try await world()
        let api = AccountTests.client(w.server)

        // Omid's session tries to register Mina's installation under his account.
        let endpoint = AccountAPI.registerDevice(installationId: w.mina.installation.installationId(), w.omid.descriptor)
        let error = await thrownError(try await api.call(endpoint, token: w.omidToken, as: RegisteredDevice.self))

        XCTAssertEqual(error, .forbidden)
        let devices = try await w.omid.service.devices()
        XCTAssertTrue(devices.isEmpty)
    }

    func testEveryCustomerCallNeedsAWorkingToken() async throws {
        let w = try await world()
        let api = AccountTests.client(w.server)
        let calls: [AccountEndpoint] = [
            AccountAPI.me, AccountAPI.devices, AccountAPI.sessions, AccountAPI.plotters, AccountAPI.entitlements,
            AccountAPI.consents, AccountAPI.securityEvents, AccountAPI.exportData, AccountAPI.deleteAccount,
            AccountAPI.updateProfile(ProfilePatch(firstName: "X")), AccountAPI.removeDevice(w.minaDevice.id),
            AccountAPI.revokeOtherSessions, AccountAPI.profileImage, AccountAPI.signOut,
        ]
        for call in calls {
            // No token: the client will not even build the request.
            XCTAssertThrowsError(try api.request(call, token: nil))
            // A made-up token, and no token at all on the wire: the service refuses both.
            let forged = await thrownError(try await api.data(call, token: "at_forged"))
            XCTAssertEqual(forged, .signedOut, "\(call.method) \(call.path) answered a forged token")
            var bare = try api.request(call, token: "x")
            bare.headers["Authorization"] = nil
            let response = try await w.server.send(bare)
            XCTAssertEqual(response.status, 401, "\(call.method) \(call.path) answered without a token")
        }
        XCTAssertEqual(w.server.customerCount, 2)
    }

    func testAccountDataIsOnlyEverSentOverHTTPS() async throws {
        let server = ReferenceAccountServer()
        XCTAssertNil(AccountAPIClient(baseURL: URL(string: "http://accounts.example.test")!, transport: server, clientName: "t"))
        XCTAssertNil(AccountAPIClient(baseURL: URL(string: "ftp://accounts.example.test")!, transport: server, clientName: "t"))
        XCTAssertNil(AccountAPIClient(baseURL: URL(string: "https://")!, transport: server, clientName: "t"))
        XCTAssertNotNil(AccountAPIClient(baseURL: URL(string: "https://accounts.example.test/api/")!, transport: server, clientName: "t"))

        let plain = AccountHTTPRequest(method: "GET", url: URL(string: "http://accounts.example.test/v1/me")!)
        let response = try await server.send(plain)
        XCTAssertEqual(response.status, 400)
    }

    func testTheTokenGoesOnlyWithCallsThatNeedIt() throws {
        let api = AccountTests.client(ReferenceAccountServer())
        let client = ClientInfo(appVersion: "1.3", platform: .mac, installationId: "i")

        let start = try api.request(AccountAPI.startEmail("a@b.co", purpose: .signIn, client: client), token: "at_secret")
        let me = try api.request(AccountAPI.me, token: "at_secret")

        XCTAssertNil(start.headers["Authorization"])
        XCTAssertEqual(me.headers["Authorization"], "Bearer at_secret")
        XCTAssertEqual(me.url.absoluteString, "https://accounts.example.test/v1/me")
        XCTAssertFalse(me.url.absoluteString.contains("at_secret"))
    }
}
