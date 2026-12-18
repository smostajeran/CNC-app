import CNCCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension AppModel {
    /// Called once when the app starts. Picks up a kept sign-in; contacts nobody.
    func startAccount() async {
        #if DEBUG
        // Developer aid: `--account-demo` runs the account screens against a service held
        // in memory. Debug builds only. It reaches nothing, keeps nothing, and unlocks
        // nothing, because nothing in Penlift is locked behind an account.
        if CommandLine.arguments.contains("--account-demo") {
            let server = ReferencePlatformServer()
            // The demonstration answers every AI request with one sample drawing.
            server.aiUpstream = PenliftAIDemo.upstream
            generate.use(store: MemoryKeyStore(), transport: PenliftServerTransport(server: server))
            var demo = AccountEnvironment.platform(server, device: DeviceFacts.descriptor)
            demo.demoPlatform = server
            await account.use(demo)
            return
        }
        #endif
        await account.start()
    }
}

/// Account states for the Settings screens to be drawn in, built by doing what a customer
/// would do against the reference service in memory. Nothing is sent and nothing is kept.
@MainActor
enum AccountFixtures {
    struct Scene {
        let name: String
        let account: AccountModel
        /// Nil is the list of sections, which only a narrow screen shows by itself.
        let section: SettingsSection?
        let machine: MachineProfile
    }

    static let email = "mina@example.com"

    static func descriptor(_ platform: DevicePlatform) -> DeviceDescriptor {
        switch platform {
        case .mac:
            return DeviceDescriptor(name: "Studio MacBook Pro", platform: .mac, model: "Mac15,6",
                                    osVersion: "macOS 27.2", appVersion: "1.3 (13)")
        case .ipad:
            return DeviceDescriptor(name: "Workshop iPad", platform: .ipad, model: "iPad14,3",
                                    osVersion: "iPadOS 27.2", appVersion: "1.3 (13)")
        case .iphone:
            return DeviceDescriptor(name: "Mina’s iPhone", platform: .iphone, model: "iPhone17,1",
                                    osVersion: "iOS 27.2", appVersion: "1.2 (12)")
        }
    }

    /// A second plotter, not one Penlift has been checked against.
    static var largePlotter: MachineProfile {
        var machine = MachineProfile.ta4
        machine.name = "A3 flatbed"
        machine.travelX = 430
        machine.travelY = 297
        machine.penHeadType = .servo
        machine.buildInfo = "[VER:1.1h.20190825:]"
        return machine
    }

    /// Signs in on a device the way its owner would: ask for a code, read it, enter it.
    static func signIn(
        on device: DeviceDescriptor, server: ReferenceAccountServer,
        purchase: PurchaseResult = PurchaseResult(status: .notFromAppStore)
    ) async -> AccountModel {
        let model = AccountModel()
        await model.use(.memory(server, device: device, purchase: purchase))
        model.email = email
        await model.sendCode()
        model.code = server.latestCode(for: email) ?? ""
        await model.confirmCode()
        model.notice = nil
        return model
    }

    /// Every state Settings is drawn in, for someone using `platform`.
    static func scenes(for platform: DevicePlatform) async -> [Scene] {
        let here = descriptor(platform)
        let others = DevicePlatform.allCases.filter { $0 != platform }.map(descriptor)
        let machine = MachineProfile.ta4
        var scenes: [Scene] = []

        // Nobody signed in. Sign in with Apple is offered, as in a copy signed for it.
        let signedOut = AccountModel()
        await signedOut.use(.memory(
            ReferenceAccountServer(), device: here,
            apple: ScriptedAppleSignIn(.failure(AppleSignInError.cancelled))
        ))
        scenes.append(Scene(name: "a00-settings-list-signed-out", account: signedOut, section: nil, machine: machine))
        scenes.append(Scene(name: "a01-settings-sign-in", account: signedOut, section: .profile, machine: machine))
        scenes.append(Scene(name: "a02-settings-devices-signed-out", account: signedOut, section: .devices, machine: machine))

        // A code has been asked for.
        let codeSent = AccountModel()
        await codeSent.use(.memory(ReferenceAccountServer(), device: here, showsCodes: true))
        codeSent.email = email
        await codeSent.sendCode()
        codeSent.code = "4"
        scenes.append(Scene(name: "a03-settings-code", account: codeSent, section: .profile, machine: machine))

        // A new account, with nothing on it yet.
        let fresh = await signIn(on: here, server: ReferenceAccountServer())
        scenes.append(Scene(name: "a04-settings-devices-empty", account: fresh, section: .devices, machine: machine))
        scenes.append(Scene(name: "a05-settings-plotters-empty", account: fresh, section: .plotters, machine: machine))

        // An account in use: three devices, two plotters, a linked purchase.
        let server = ReferenceAccountServer()
        let bought = server.now.addingTimeInterval(-64 * 86_400)
        server.appStoreVerifier = { _ in
            .init(originalPurchaseDate: bought, originalAppVersion: "1.0", environment: "Production")
        }
        let main = await signIn(
            on: here, server: server,
            purchase: PurchaseResult(
                status: .verified(purchased: bought, firstVersion: "1.0", environment: "Production"),
                signedTransaction: "fixture-signed-transaction"
            )
        )
        await main.saveProfile(ProfilePatch(
            firstName: "Mina", lastName: "Rahimi", displayName: "Mina Rahimi", country: "AE", language: "en"
        ))
        if let picture = picture() { await main.setPicture(picture) }
        await main.registerThisDevice(named: here.name)
        server.advance(by: 2 * 86_400 + 3_600)
        let second = await signIn(on: others[0], server: server)
        await second.registerThisDevice(named: others[0].name)
        server.advance(by: 5 * 86_400 + 7_200)
        let third = await signIn(on: others[1], server: server)
        await third.registerThisDevice(named: others[1].name)
        server.advance(by: 86_400)
        // A copy that signed in and never registered.
        _ = await signIn(on: DeviceDescriptor(
            name: "Spare", platform: others[0].platform, osVersion: others[0].osVersion, appVersion: "1.3 (13)"
        ), server: server)
        server.advance(by: 3 * 3_600)
        await main.refresh()
        if let lost = main.otherDevices.first(where: { $0.name == others[1].name }) {
            await main.signOutRemotely(lost)
        }
        await main.addPlotter(machine, nickname: "Studio TA-4")
        await main.addPlotter(largePlotter, nickname: "Print room flatbed")
        await main.linkPurchase()
        await main.setCommunication(CommunicationPreferences(productUpdates: true))
        await main.refresh()
        main.notice = nil
        scenes.append(Scene(name: "a06-settings-list", account: main, section: nil, machine: machine))
        scenes.append(Scene(name: "a07-settings-profile", account: main, section: .profile, machine: machine))
        scenes.append(Scene(name: "a08-settings-devices", account: main, section: .devices, machine: machine))
        scenes.append(Scene(name: "a09-settings-plotters", account: main, section: .plotters, machine: machine))
        scenes.append(Scene(name: "a10-settings-purchase", account: main, section: .purchase, machine: machine))
        scenes.append(Scene(name: "a11-settings-privacy", account: main, section: .privacy, machine: machine))

        // This device was signed out from another one, and finds out the next time it asks.
        let sharedServer = ReferenceAccountServer()
        let ended = await signIn(on: here, server: sharedServer)
        await ended.registerThisDevice(named: here.name)
        let elsewhere = await signIn(on: others[0], server: sharedServer)
        await elsewhere.refresh()
        if let this = elsewhere.otherDevices.first(where: { $0.name == here.name }) {
            await elsewhere.signOutRemotely(this)
        }
        await ended.refresh()
        scenes.append(Scene(name: "a12-settings-signed-out-remotely", account: ended, section: .profile, machine: machine))

        // The service cannot be reached: what was last seen stays on show.
        let quietServer = ReferenceAccountServer()
        let offline = await signIn(on: here, server: quietServer)
        await offline.registerThisDevice(named: here.name)
        await offline.refresh()
        quietServer.isReachable = false
        await offline.refresh()
        scenes.append(Scene(name: "a13-settings-offline", account: offline, section: .devices, machine: machine))

        // A request the service refused.
        let refused = await signIn(on: here, server: ReferenceAccountServer())
        await refused.saveProfile(ProfilePatch(country: "Atlantis"))
        scenes.append(Scene(name: "a14-settings-error", account: refused, section: .profile, machine: machine))

        // A copy of the app with no account service set up.
        let unavailable = AccountModel()
        await unavailable.use(.unavailable(device: here))
        scenes.append(Scene(name: "a15-settings-unavailable", account: unavailable, section: .profile, machine: machine))

        // The same screens with the Sasan Platform behind them, which is what ships.
        scenes += await PlatformAccountFixtures.scenes(for: platform)
        return scenes
    }

    /// A small drawn picture, so the profile shows one without using anybody's photo.
    static func picture() -> Data? {
        let side = 256
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 0.16, green: 0.27, blue: 0.71, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
        context.setLineWidth(7)
        context.setLineCap(.round)
        // A pen stroke: three loops, drawn the way a plotter would.
        context.move(to: CGPoint(x: 40, y: 128))
        for step in 1...120 {
            let t = Double(step) / 120
            let x = 40 + t * 176
            let y = 128 + sin(t * .pi * 6) * 58 * (1 - t * 0.5)
            context.addLine(to: CGPoint(x: x, y: y))
        }
        context.strokePath()
        guard let image = context.makeImage() else { return nil }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return PictureCodec.prepared(png as Data)
    }
}

/// The account, used the way its screens use it, from a first sign-in to deletion, with a
/// project open beside it. Run against the reference service in memory: no dialog is
/// shown, nothing is sent, and nothing of the user's is read or written.
@MainActor
enum AccountRehearsal {
    static func run() async -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        // A project open in a workspace that never hears about any of this.
        let workspace = AppModel(workStore: nil)
        workspace.page.elements.append(
            PageElement(name: "Bird", kind: .svg("<svg/>"), xMm: 20, yMm: 20, layerID: workspace.page.defaultLayerID)
        )
        let machineBefore = workspace.machine
        let pageBefore = workspace.page

        // Not signed in: the screens load and the service hears nothing.
        let server = ReferenceAccountServer()
        let mac = AccountModel()
        await mac.use(.memory(server, device: AccountFixtures.descriptor(.mac), showsCodes: true))
        await mac.refresh()
        check(mac.isAvailable && !mac.isSignedIn, "a new copy does not start signed out")
        check(server.requests.isEmpty, "the service was contacted before anyone signed in")

        // No service at all: the same, and nothing fails.
        let none = AccountModel()
        await none.use(.unavailable(device: AccountFixtures.descriptor(.mac)))
        await none.refresh()
        check(!none.isAvailable && none.failure == nil, "a copy with no account service shows a failure")

        // Making an account with a code.
        mac.email = AccountFixtures.email
        await mac.sendCode()
        guard case .code = mac.signInStep, let code = mac.demoCode else {
            return failures + ["asking for a code did not lead to the code step"]
        }
        mac.code = "000000" == code ? "111111" : "000000"
        await mac.confirmCode()
        check(!mac.isSignedIn && mac.failure != nil, "a wrong code signed in")
        mac.code = code
        await mac.confirmCode()
        check(mac.isSignedIn, "the right code did not sign in")
        check(mac.notice == "Your Penlift account is ready.", "a first sign-in did not say the account was made")
        check(mac.customer?.profile.emailVerified == true, "the address is not marked verified")
        let customerID = mac.customer?.id ?? ""
        check(customerID.hasPrefix("cus_"), "the account has no customer ID")

        // The profile.
        await mac.saveProfile(ProfilePatch(firstName: "Mina", lastName: "Rahimi", country: "AE"))
        check(mac.customer?.profile.shownName == "Mina Rahimi", "the profile did not take the name")
        check(mac.customer?.profile.country == "AE", "the profile did not take the country")
        await mac.saveProfile(ProfilePatch(country: "Atlantis"))
        check(mac.failure != nil && mac.customer?.profile.country == "AE", "a country that does not exist was accepted")
        mac.failure = nil

        // This device, registered once however often it is asked.
        check(mac.thisDevice == nil && mac.devices.isEmpty, "the device was registered without being asked")
        await mac.registerThisDevice(named: "Studio Mac")
        await mac.registerThisDevice(named: "Studio Mac")
        check(mac.devices.count == 1, "registering twice left \(mac.devices.count) devices")
        check(mac.thisDevice?.name == "Studio Mac" && mac.thisDevice?.sessionStatus == .active,
              "this device is not shown as the current, signed-in one")
        await mac.signOut()
        check(!mac.isSignedIn && mac.signOutReason == .chosen, "signing out did not sign out")
        mac.email = AccountFixtures.email
        await mac.sendCode()
        mac.code = mac.demoCode ?? ""
        await mac.confirmCode()
        check(mac.customer?.id == customerID, "signing in again reached a different account")
        check(mac.devices.count == 1 && mac.thisDevice != nil, "signing in again duplicated or lost the device")
        check(mac.notice == nil, "a returning customer was told their account was new")

        // The same profile on a second device.
        let ipad = await AccountFixtures.signIn(on: AccountFixtures.descriptor(.ipad), server: server)
        check(ipad.customer?.id == customerID, "the iPad reached a different account")
        check(ipad.customer?.profile.shownName == "Mina Rahimi", "the iPad does not show the same profile")
        check(ipad.thisDevice == nil, "the iPad was registered without being asked")
        await ipad.registerThisDevice(named: "Workshop iPad")
        check(ipad.devices.count == 2 && ipad.devices.filter(\.isCurrent).count == 1,
              "the iPad does not see two devices with itself as the current one")
        check(ipad.thisDevice?.platform == .ipad, "the iPad took the Mac for itself")
        await mac.refresh()
        check(mac.otherDevices.map(\.name) == ["Workshop iPad"], "the Mac does not list the iPad")
        check(mac.thisDevice?.platform == .mac, "the Mac took the iPad for itself")

        // A plotter: six facts, and nothing about how to reach it.
        var plotter = MachineProfile.ta4
        plotter.buildInfo = "[VER:1.3a.20211103:][OPT:MPHS,35,254][MSG:Using machine:TA4][MSG:SSID:WorkshopWiFi]"
        let before = server.requests.count
        await mac.addPlotter(plotter, nickname: "Studio TA-4")
        check(mac.plotters.count == 1, "the plotter was not added")
        let sent = server.requests.dropFirst(before).compactMap(\.body).map { String(decoding: $0, as: UTF8.self) }.joined()
        check(sent.contains("Studio TA-4"), "the plotter's nickname was not sent")
        for secret in ["WorkshopWiFi", "SSID", "115200", "baud", "usbserial", "192.168."] {
            check(!sent.contains(secret), "adding a plotter sent “\(secret)”")
        }

        // Signing the iPad out from the Mac ends its access, and only that.
        if let other = mac.otherDevices.first {
            await mac.signOutRemotely(other)
        }
        check(mac.otherDevices.first?.sessionStatus == .revoked, "the iPad is not shown as signed out remotely")
        await ipad.refresh()
        check(!ipad.isSignedIn && ipad.signOutReason == .revokedElsewhere,
              "the iPad still has access after its session was ended")
        await ipad.saveProfile(ProfilePatch(firstName: "Someone else"))
        await mac.refresh()
        check(mac.customer?.profile.firstName == "Mina", "a signed-out device changed the profile")
        check(mac.devices.count == 2, "ending a session removed the device record")

        // Removing a device takes away its record, and nothing else.
        if let other = mac.otherDevices.first {
            await mac.remove(other)
        }
        check(mac.devices.count == 1 && mac.isSignedIn, "removing the iPad did not leave just the Mac")
        check(mac.plotters.count == 1, "removing a device removed a plotter")

        // The service goes away: the account stays on show and the workspace is untouched.
        server.isReachable = false
        await mac.refresh()
        check(mac.isOffline && mac.isSignedIn && mac.devices.count == 1, "losing the service lost the account on show")
        check(mac.failure == nil, "opening Settings with no service showed a failure as well as the banner")
        await mac.saveProfile(ProfilePatch(firstName: "Mina B."))
        check(mac.failure != nil && mac.customer?.profile.firstName == "Mina", "a change made offline looked saved")
        mac.failure = nil
        server.isReachable = true
        await mac.refresh()
        check(!mac.isOffline, "the account did not come back with the service")

        // Export, then deletion.
        let export = await mac.exportData()
        let exported = export.map { String(decoding: $0, as: UTF8.self) } ?? ""
        check(exported.contains(customerID) && exported.contains("Studio TA-4"), "the export lacks the account's records")
        check(!exported.contains("refresh_token") && !exported.contains("access_token"), "the export holds tokens")
        await mac.deleteAccount()
        check(!mac.isSignedIn && mac.signOutReason == .accountDeleted, "deleting the account did not sign out")
        check(server.customerCount == 0 && server.recordCount(ofCustomer: customerID) == 0,
              "deleting the account left records behind")

        // None of it reached the project or the plotter's settings.
        check(workspace.page == pageBefore, "the open project changed")
        check(workspace.machine == machineBefore, "the plotter's settings changed")
        check(!workspace.account.isSignedIn, "a workspace started signed in")
        return failures
    }
}
