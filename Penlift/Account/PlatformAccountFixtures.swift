import CNCCore
import Foundation

/// The account screens as they are with the Sasan Platform behind them: what this app
/// really signs in to. Built by doing what a customer would do against the platform's
/// stand-in, held in memory. Nothing is sent and nothing is kept.
@MainActor
enum PlatformAccountFixtures {
    static let email = "mina@example.com"
    static let password = "a long passphrase"

    /// Makes an account and signs in on a device, the way its owner would.
    static func signedIn(on device: DeviceDescriptor, server: ReferencePlatformServer, as name: String = "Mina Okafor") async -> AccountModel {
        let model = AccountModel()
        await model.use(.platform(server, device: device))
        await model.loadAvailability()
        if server.latestMail(to: email) == nil {
            model.show(.create)
            model.name = name
            model.email = email
            model.password = password
            await model.createAccount()
            try? server.openConfirmationLink(for: email)
            model.confirmedEmail()
        }
        model.email = email
        model.password = password
        await model.signInWithPassword()
        model.notice = nil
        return model
    }

    static func scenes(for platform: DevicePlatform) async -> [AccountFixtures.Scene] {
        let here = AccountFixtures.descriptor(platform)
        let machine = MachineProfile.ta4
        var scenes: [AccountFixtures.Scene] = []
        func add(_ name: String, _ account: AccountModel, _ section: SettingsSection?) {
            scenes.append(AccountFixtures.Scene(name: name, account: account, section: section, machine: machine))
        }
        func fresh(_ server: ReferencePlatformServer = ReferencePlatformServer()) async -> AccountModel {
            let model = AccountModel()
            await model.use(.platform(server, device: here))
            await model.loadAvailability()
            return model
        }

        // Nobody signed in.
        let signedOut = await fresh()
        add("b00-platform-settings-list-signed-out", signedOut, nil)
        add("b01-platform-sign-in", signedOut, .profile)

        let creating = await fresh()
        creating.show(.create)
        creating.name = "Mina Okafor"
        creating.email = email
        creating.password = "too short"
        add("b02-platform-create-account", creating, .profile)

        let confirming = await fresh()
        confirming.show(.create)
        confirming.name = "Mina Okafor"
        confirming.email = email
        confirming.password = password
        await confirming.createAccount()
        add("b03-platform-confirm-email", confirming, .profile)

        let resetServer = ReferencePlatformServer()
        _ = await signedIn(on: here, server: resetServer)
        let resetting = await fresh(resetServer)
        resetting.show(.forgot)
        resetting.email = email
        await resetting.askForPasswordReset()
        add("b04-platform-reset-password", resetting, .profile)

        // The platform as it answers today: customers are not switched on.
        let closedServer = ReferencePlatformServer()
        closedServer.settings.signInEnabled = false
        add("b05-platform-not-open-yet", await fresh(closedServer), .profile)

        // Signed in, with a second device on the account.
        let server = ReferencePlatformServer()
        let other = AccountFixtures.descriptor(platform == .iphone ? .mac : .iphone)
        _ = await signedIn(on: other, server: server)
        server.advance(by: 3 * 24 * 60 * 60)
        let account = await signedIn(on: here, server: server)
        await account.refresh()
        add("b06-platform-settings-list", account, nil)
        add("b07-platform-profile", account, .profile)
        add("b08-platform-devices", account, .devices)
        add("b09-platform-purchase", account, .purchase)
        add("b10-platform-privacy", account, .privacy)

        // Deleting: the password asked for, then the account gone.
        let leaving = await signedIn(on: here, server: ReferencePlatformServer())
        leaving.isConfirmingDeletion = true
        add("b11-platform-delete-account", leaving, .privacy)
        let leftServer = ReferencePlatformServer()
        let left = await signedIn(on: here, server: leftServer)
        await left.deleteAccount(password: password)
        add("b12-platform-account-deleted", left, .profile)
        return scenes
    }
}

/// Uses the account screens' model the way a customer would, against the platform's
/// stand-in: make an account, confirm it, sign in on two devices, remove one, change and
/// reset the password, delete the account, and meet a platform that has customers switched off.
@MainActor
enum PlatformAccountRehearsal {
    static func run() async -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        let email = PlatformAccountFixtures.email
        let password = PlatformAccountFixtures.password
        let server = ReferencePlatformServer()

        // A new copy: nothing is sent until the sign-in form asks what is switched on.
        let mac = AccountModel()
        await mac.use(.platform(server, device: AccountFixtures.descriptor(.mac)))
        check(mac.isAvailable && !mac.isSignedIn, "a new copy does not start signed out")
        check(mac.capabilities.signInMethod == .password, "the platform does not sign in with a password")
        check(!mac.sections.contains(.plotters), "a section the platform has nothing for is listed")
        check(server.requests.isEmpty, "the platform was contacted before the sign-in form was shown")
        await mac.loadAvailability()
        check(mac.availability == .everything, "what the platform offers was not read")
        check(server.requests.count == 1 && server.requests.first?.headers["Authorization"] == nil, "asking what is offered sent more than the question")

        // Making an account does not sign in; the address is confirmed first.
        mac.show(.create)
        mac.name = "Mina Okafor"
        mac.email = email
        mac.password = "too short"
        await mac.createAccount()
        check(mac.signInStep == .create && mac.failure != nil, "a short password was accepted")
        mac.password = password
        await mac.createAccount()
        check(mac.signInStep == .confirmEmail(email), "making an account did not lead to confirming the address: \(mac.signInStep)")
        check(!mac.isSignedIn && mac.password.isEmpty, "making an account signed in, or kept the password on screen")
        mac.confirmedEmail()
        mac.password = password
        await mac.signInWithPassword()
        check(mac.signInStep == .confirmEmail(email) && !mac.isSignedIn, "an unconfirmed address signed in")
        await mac.resendConfirmation()
        check(server.mail.filter { $0.kind == .confirmation }.count == 2, "the link was not sent again")
        try? server.openConfirmationLink(for: email)
        mac.confirmedEmail()

        // A wrong password says so and keeps the address.
        mac.password = "not the password!"
        await mac.signInWithPassword()
        check(!mac.isSignedIn && mac.failure == AccountError.wrongPassword.message, "a wrong password: \(mac.failure ?? "no message")")
        mac.password = password
        await mac.signInWithPassword()
        check(mac.isSignedIn && mac.customer?.profile.shownName == "Mina Okafor", "the right password did not sign in: \(mac.failure ?? "")")
        check(mac.password.isEmpty && mac.email.isEmpty, "the password stayed in the form after signing in")
        check(mac.devices.count == 1 && mac.thisDevice?.name == AccountFixtures.descriptor(.mac).name, "signing in did not list this Mac")

        // A second device, removed from the first.
        let phone = await PlatformAccountFixtures.signedIn(on: AccountFixtures.descriptor(.iphone), server: server)
        check(phone.isSignedIn, "the iPhone did not sign in")
        await mac.refresh()
        check(mac.devices.count == 2 && mac.otherDevices.first?.platform == .iphone, "the iPhone is not listed on the Mac")
        if let other = mac.otherDevices.first {
            await mac.remove(other)
            check(mac.devices.count == 1 && mac.isSignedIn, "removing the iPhone did not leave the Mac alone")
            await phone.refresh()
            check(!phone.isSignedIn && phone.signOutReason == .revokedElsewhere, "the removed iPhone is still signed in")
        }

        // Deleting asks for the password again; exporting is not offered.
        check(mac.capabilities.deletesAccount && mac.capabilities.deletionAsksForPassword, "deleting is not offered, or not with the password")
        check(!mac.capabilities.exportsData, "exporting is offered")

        // Changing the password keeps this Mac signed in and on the list.
        let wrong = await mac.changePassword(current: "not the password!", new: "another long passphrase", signOutOthers: true)
        check(!wrong && mac.failure == AccountError.wrongPassword.message, "the password changed without the old one")
        let changed = await mac.changePassword(current: password, new: "another long passphrase", signOutOthers: true)
        check(changed && mac.isSignedIn, "the password did not change: \(mac.failure ?? "")")
        await mac.refresh()
        check(mac.isSignedIn && mac.thisDevice != nil, "changing the password lost this Mac's place on the account")

        // Signing out, then getting back in after forgetting the password.
        await mac.signOut()
        check(!mac.isSignedIn && server.liveSessions(of: email) == 0, "signing out left a sign-in open on the platform")
        mac.show(.forgot)
        mac.email = email
        await mac.askForPasswordReset()
        check(mac.signInStep == .reset(email), "asking for a reset code did not lead to entering it")
        mac.code = "not-the-code"
        mac.password = "a third long passphrase"
        await mac.resetPassword()
        check(mac.signInStep == .reset(email) && mac.failure != nil, "a wrong reset code was accepted")
        mac.code = server.latestMail(to: email)?.code ?? ""
        mac.password = "a third long passphrase"
        await mac.resetPassword()
        check(mac.signInStep == .start && mac.password.isEmpty, "the reset did not return to signing in")
        mac.email = email
        mac.password = "a third long passphrase"
        await mac.signInWithPassword()
        check(mac.isSignedIn, "the new password does not sign in: \(mac.failure ?? "")")

        // Offline keeps the sign-in.
        server.reachable = false
        await mac.refresh()
        check(mac.isSignedIn && mac.isOffline, "being offline signed the Mac out")
        server.reachable = true

        // Deleting the account: no password and a wrong one delete nothing; the right one
        // deletes it, signs out, and the address can no longer sign in.
        mac.isConfirmingDeletion = true
        let beforeDeleting = server.requests.count
        let empty = await mac.deleteAccount(password: "")
        check(!empty && mac.isSignedIn && server.requests.count == beforeDeleting, "an empty password was sent, or deleted the account")
        let wrongDelete = await mac.deleteAccount(password: "not the password!")
        check(!wrongDelete && mac.isSignedIn && mac.isConfirmingDeletion, "a wrong password deleted the account, or closed the prompt")
        check(mac.failure == "That password is not right. Nothing was deleted.", "a wrong password when deleting: \(mac.failure ?? "no message")")
        let deleted = await mac.deleteAccount(password: "a third long passphrase")
        check(deleted && !mac.isSignedIn && mac.signOutReason == .accountDeleted, "the right password did not delete the account: \(mac.failure ?? "")")
        check(!mac.isConfirmingDeletion && mac.notice != nil && mac.devices.isEmpty, "after deleting, the prompt or the account's lists stayed")
        check(server.liveSessions(of: email) == 0, "a sign-in to the deleted account is still open")
        mac.email = email
        mac.password = "a third long passphrase"
        await mac.signInWithPassword()
        check(!mac.isSignedIn && mac.failure == AccountError.wrongPassword.message, "the deleted account signed in again")

        // The platform as it is today: customers switched off.
        let closedServer = ReferencePlatformServer()
        closedServer.settings.signInEnabled = false
        let closed = AccountModel()
        await closed.use(.platform(closedServer, device: AccountFixtures.descriptor(.mac)))
        await closed.loadAvailability()
        check(closed.availability?.signIn == false, "a platform with customers off reads as open")
        closed.email = email
        closed.password = password
        await closed.signInWithPassword()
        check(!closed.isSignedIn && closed.failure == AccountError.unavailable.message, "signing in to a closed platform: \(closed.failure ?? "no message")")
        return failures
    }
}
