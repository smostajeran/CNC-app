import XCTest
@testable import CNCCore

/// Registering, naming, removing and remotely signing out devices.
final class AccountDeviceTests: XCTestCase {
    func testNoDeviceIsListedUntilItsOwnerRegistersIt() async throws {
        let server = ReferenceAccountServer()
        let mac = AccountTests.app(on: server)
        try await AccountTests.signIn(mac, as: "mina@example.com", on: server)

        let before = try await mac.service.devices()
        XCTAssertTrue(before.isEmpty, "Signing in registered a device by itself")

        let device = try await mac.service.registerThisDevice(mac.descriptor)
        XCTAssertTrue(device.id.hasPrefix("dev_"))
        XCTAssertEqual(device.name, "Mac of the test")
        XCTAssertEqual(device.platform, .mac)
        XCTAssertEqual(device.model, "Model1,1")
        XCTAssertEqual(device.osVersion, "27.2")
        XCTAssertEqual(device.appVersion, "1.3 (13)")
        XCTAssertEqual(device.registeredAt, server.now)
        XCTAssertEqual(device.lastAuthenticatedAt, server.now)
        XCTAssertEqual(device.sessionStatus, .active)
        XCTAssertTrue(device.isCurrent)
        XCTAssertEqual(device.installationId, mac.installation.installationId())
    }

    func testADeviceAppearsOnceHoweverOftenItSignsInOrRegisters() async throws {
        let server = ReferenceAccountServer()
        let mac = AccountTests.app(on: server)
        try await AccountTests.signIn(mac, as: "mina@example.com", on: server)
        let first = try await mac.service.registerThisDevice(mac.descriptor)

        for round in 0..<3 {
            await mac.service.signOut()
            server.advance(by: 3600)
            try await AccountTests.signIn(mac, as: "mina@example.com", on: server)
            var descriptor = mac.descriptor
            descriptor.osVersion = "27.\(3 + round)"
            let again = try await mac.service.registerThisDevice(descriptor)
            XCTAssertEqual(again.id, first.id)
        }
        // A relaunch of the same install registers the same record too.
        let relaunched = AccountTests.app(on: server, store: mac.store, installation: mac.installation)
        await relaunched.service.restore()
        try await relaunched.service.registerThisDevice(mac.descriptor)

        let devices = try await mac.service.devices()
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices[0].id, first.id)
        XCTAssertEqual(devices[0].registeredAt, first.registeredAt, "Registering again reset the registration date")
        XCTAssertEqual(devices[0].lastAuthenticatedAt, server.now)
    }

    func testTheCurrentDeviceIsTheOneAsking() async throws {
        let server = ReferenceAccountServer()
        let mac = AccountTests.app(on: server, platform: .mac)
        let pad = AccountTests.app(on: server, platform: .ipad)
        let phone = AccountTests.app(on: server, platform: .iphone)
        for app in [mac, pad, phone] {
            try await AccountTests.signIn(app, as: "mina@example.com", on: server)
            try await app.service.registerThisDevice(app.descriptor)
            server.advance(by: 60)
        }

        for app in [mac, pad, phone] {
            let devices = try await app.service.devices()
            XCTAssertEqual(devices.count, 3)
            let current = devices.filter(\.isCurrent)
            XCTAssertEqual(current.map(\.platform), [app.platform])
            XCTAssertEqual(current.first?.installationId, app.installation.installationId())
            // The current device is listed first.
            XCTAssertEqual(devices.first?.platform, app.platform)
        }
    }

    func testRenamingADevice() async throws {
        let server = ReferenceAccountServer()
        let mac = AccountTests.app(on: server)
        try await AccountTests.signIn(mac, as: "mina@example.com", on: server)
        let device = try await mac.service.registerThisDevice(mac.descriptor)

        let renamed = try await mac.service.renameDevice(device.id, to: "  Studio Mac ")
        XCTAssertEqual(renamed.name, "Studio Mac")
        XCTAssertEqual(renamed.id, device.id)
        let empty = await thrownError(try await mac.service.renameDevice(device.id, to: "   "))
        guard case .invalid = empty else { return XCTFail("An empty name was accepted") }
        let long = await thrownError(try await mac.service.renameDevice(device.id, to: String(repeating: "x", count: 61)))
        guard case .invalid = long else { return XCTFail("A 61-character name was accepted") }
        let devices = try await mac.service.devices()
        XCTAssertEqual(devices.map(\.name), ["Studio Mac"])
    }

    func testRevokingADevicesSessionStopsItsAccessAndKeepsItsRecord() async throws {
        let server = ReferenceAccountServer()
        let mac = AccountTests.app(on: server, platform: .mac)
        let phone = AccountTests.app(on: server, platform: .iphone)
        try await AccountTests.signIn(mac, as: "mina@example.com", on: server)
        let phoneIn = try await AccountTests.signIn(phone, as: "mina@example.com", on: server)
        try await mac.service.registerThisDevice(mac.descriptor)
        let phoneDevice = try await phone.service.registerThisDevice(phone.descriptor)

        try await mac.service.revokeDeviceSessions(phoneDevice.id)

        // The phone's tokens stop working at once: the access token and the refresh token.
        let api = AccountTests.client(server)
        let access = await thrownError(try await api.call(AccountAPI.devices, token: phoneIn.tokens.accessToken, as: ItemList<RegisteredDevice>.self))
        XCTAssertEqual(access, .sessionRevoked)
        let refresh = await thrownError(try await api.call(AccountAPI.refresh(phoneIn.tokens.refreshToken), as: SessionTokens.self))
        XCTAssertEqual(refresh, .sessionRevoked)
        // The phone's app finds out at its next request and signs itself out.
        let onPhone = await thrownError(try await phone.service.refreshCustomer())
        XCTAssertEqual(onPhone, .sessionRevoked)
        let phoneState = await phone.service.state
        XCTAssertEqual(phoneState, .signedOut(.revokedElsewhere))
        XCTAssertNil(phone.store.load())
        // Its record is still on the account, marked as signed out from elsewhere.
        let devices = try await mac.service.devices()
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(devices.first { $0.id == phoneDevice.id }?.sessionStatus, .revoked)
        XCTAssertEqual(devices.first { $0.isCurrent }?.sessionStatus, .active)
        // The Mac that did it is still signed in.
        _ = try await mac.service.refreshCustomer()
    }

    func testADeviceRecordOutlivesItsSessions() async throws {
        let server = ReferenceAccountServer()
        let mac = AccountTests.app(on: server, platform: .mac)
        let phone = AccountTests.app(on: server, platform: .iphone)
        try await AccountTests.signIn(mac, as: "mina@example.com", on: server)
        try await AccountTests.signIn(phone, as: "mina@example.com", on: server)
        let phoneDevice = try await phone.service.registerThisDevice(phone.descriptor)
        let lastSeen = server.now

        server.advance(by: 86_400)
        await phone.service.signOut()
        let afterSignOut = try await mac.service.devices()
        XCTAssertEqual(afterSignOut.first { $0.id == phoneDevice.id }?.sessionStatus, .signedOut)
        XCTAssertEqual(afterSignOut.first { $0.id == phoneDevice.id }?.registeredAt, lastSeen)

        // Signing in again on the same install picks the record up: no second one.
        server.advance(by: 86_400)
        try await AccountTests.signIn(phone, as: "mina@example.com", on: server)
        let afterReturn = try await mac.service.devices()
        XCTAssertEqual(afterReturn.count, 1)
        XCTAssertEqual(afterReturn[0].id, phoneDevice.id)
        XCTAssertEqual(afterReturn[0].sessionStatus, .active)
        XCTAssertEqual(afterReturn[0].lastAuthenticatedAt, server.now)
    }

    func testRemovingADeviceEndsItsSessionAndLeavesThePurchaseAlone() async throws {
        let server = ReferenceAccountServer()
        server.appStoreVerifier = { _ in .init(originalPurchaseDate: server.now, originalAppVersion: "1.0", environment: "Production") }
        let mac = AccountTests.app(on: server, platform: .mac)
        let phone = AccountTests.app(on: server, platform: .iphone)
        try await AccountTests.signIn(mac, as: "mina@example.com", on: server)
        try await AccountTests.signIn(phone, as: "mina@example.com", on: server)
        try await mac.service.registerThisDevice(mac.descriptor)
        let phoneDevice = try await phone.service.registerThisDevice(phone.descriptor)
        // The purchase was linked from the phone that is about to be removed.
        let entitlement = try await phone.service.verifyAppStorePurchase(signedAppTransaction: "jws")
        let plotter = try await phone.service.addPlotter(
            PlotterDraft(nickname: "Desk plotter", model: "TA-4", travelXMm: 298, travelYMm: 199, penLift: "motor")
        )

        try await mac.service.removeDevice(phoneDevice.id)

        let devices = try await mac.service.devices()
        XCTAssertEqual(devices.map(\.platform), [.mac])
        let onPhone = await thrownError(try await phone.service.refreshCustomer())
        XCTAssertEqual(onPhone, .sessionRevoked)
        let entitlements = try await mac.service.entitlements()
        XCTAssertEqual(entitlements, [entitlement])
        XCTAssertEqual(entitlements.first?.status, .verified)
        let plotters = try await mac.service.plotters()
        XCTAssertEqual(plotters, [plotter])
        // The phone can sign in again and is simply unregistered, with the purchase intact.
        try await AccountTests.signIn(phone, as: "mina@example.com", on: server)
        let back = try await phone.service.entitlements()
        XCTAssertEqual(back, [entitlement])
        let list = try await phone.service.devices()
        XCTAssertFalse(list.contains { $0.isCurrent })
    }

    func testSigningOutOfOtherDevicesKeepsThisOne() async throws {
        let server = ReferenceAccountServer()
        let mac = AccountTests.app(on: server, platform: .mac)
        let pad = AccountTests.app(on: server, platform: .ipad)
        let phone = AccountTests.app(on: server, platform: .iphone)
        for app in [mac, pad, phone] {
            try await AccountTests.signIn(app, as: "mina@example.com", on: server)
            try await app.service.registerThisDevice(app.descriptor)
        }

        try await mac.service.signOutOtherDevices()

        let sessions = try await mac.service.sessions()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertTrue(sessions[0].isCurrent)
        XCTAssertEqual(sessions[0].deviceName, "Mac of the test")
        for app in [pad, phone] {
            let error = await thrownError(try await app.service.devices())
            XCTAssertEqual(error, .sessionRevoked)
        }
        let devices = try await mac.service.devices()
        XCTAssertEqual(devices.count, 3, "Signing out other devices removed their records")
        XCTAssertEqual(devices.filter { $0.sessionStatus == .revoked }.count, 2)
    }

    func testOneSessionCanBeEndedByItself() async throws {
        let server = ReferenceAccountServer()
        let mac = AccountTests.app(on: server, platform: .mac)
        let pad = AccountTests.app(on: server, platform: .ipad)
        try await AccountTests.signIn(mac, as: "mina@example.com", on: server)
        let padIn = try await AccountTests.signIn(pad, as: "mina@example.com", on: server)

        let listed = try await mac.service.sessions()
        XCTAssertEqual(listed.count, 2)
        XCTAssertEqual(listed.first?.isCurrent, true)
        try await mac.service.revokeSession(padIn.tokens.sessionId)

        let error = await thrownError(try await pad.service.refreshCustomer())
        XCTAssertEqual(error, .sessionRevoked)
        let left = try await mac.service.sessions()
        XCTAssertEqual(left.map(\.isCurrent), [true])
    }

    func testTwoPeopleOnOneInstallEachHaveTheirOwnRecord() async throws {
        let server = ReferenceAccountServer()
        let shared = AccountTests.app(on: server)
        try await AccountTests.signIn(shared, as: "mina@example.com", on: server)
        let minas = try await shared.service.registerThisDevice(shared.descriptor)
        await shared.service.signOut()
        try await AccountTests.signIn(shared, as: "omid@example.com", on: server)

        let before = try await shared.service.devices()
        XCTAssertTrue(before.isEmpty, "Omid sees the device Mina registered")
        let omids = try await shared.service.registerThisDevice(shared.descriptor)
        XCTAssertNotEqual(omids.id, minas.id)
    }
}
