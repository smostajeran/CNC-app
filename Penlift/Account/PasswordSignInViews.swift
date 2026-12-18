import CNCCore
import SwiftUI

/// Signing in to an account that has an email address and a password: sign in, make an
/// account, confirm the address, and get back in after forgetting the password.
struct PasswordSignIn: View {
    @ObservedObject var account: AccountModel
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if account.availability?.signIn == false {
                CalloutView(callout: Callout(
                    .info, "Not open yet",
                    "Penlift accounts are being set up and cannot be used yet. Nothing in Penlift needs one."
                ))
            } else {
                switch account.signInStep {
                case .start, .code:
                    signIn
                case .create:
                    create
                case .confirmEmail(let email):
                    confirm(email)
                case .forgot:
                    forgot
                case .reset(let email):
                    reset(email)
                }
            }
        }
        // Asks only what is switched on. Nothing about this device or person is sent.
        .task { await account.loadAvailability() }
    }

    // MARK: Signing in

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsNote("Sign in with the email address and password of your Penlift account.")
            emailField(submit: startSignIn)
            passwordField("Password", new: false, submit: startSignIn)
            Button("Sign In", action: startSignIn)
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, expands: compact))
                .disabled(!canSignIn)
            WrappingRow(spacing: 16) {
                if account.availability?.signUp != false {
                    Button("Create an Account") { account.show(.create) }
                        .buttonStyle(SettingsLinkStyle())
                }
                if account.availability?.passwordRecovery != false {
                    Button("Forgot Password?") { account.show(.forgot) }
                        .buttonStyle(SettingsLinkStyle())
                }
            }
            .disabled(account.busy != nil)
        }
    }

    private var address: String { account.email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSignIn: Bool {
        account.busy == nil && AccountService.looksLikeEmail(address) && !account.password.isEmpty
    }

    private func startSignIn() {
        guard canSignIn else { return }
        Task { await account.signInWithPassword() }
    }

    // MARK: Making an account

    private var create: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsNote("One account for your Mac, iPad and iPhone. Your drawings and projects stay on your devices.")
            SettingsField(label: "Name", text: $account.name)
                .nameEntry()
            emailField(submit: startCreating)
            passwordField("Password", new: true, submit: startCreating)
            if let problem = passwordProblem {
                Text(problem)
                    .font(WS.font(11))
                    .foregroundColor(WS.steel)
            }
            Button("Create Account", action: startCreating)
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, expands: compact))
                .disabled(!canCreate)
            Button("I Already Have an Account") { account.show(.start) }
                .buttonStyle(SettingsLinkStyle())
                .disabled(account.busy != nil)
            terms
        }
    }

    /// Said while the password is still too short or too long, not once it is fine.
    private var passwordProblem: String? {
        account.password.isEmpty
            ? "Use at least \(PlatformAccountService.shortestPassword) characters."
            : PlatformAccountService.passwordProblem(account.password)
    }

    private var canCreate: Bool {
        account.busy == nil && AccountService.looksLikeEmail(address)
            && !account.name.trimmingCharacters(in: .whitespaces).isEmpty
            && PlatformAccountService.passwordProblem(account.password) == nil
    }

    private func startCreating() {
        guard canCreate else { return }
        Task { await account.createAccount() }
    }

    private var terms: some View {
        Text("By continuing you agree to Penlift’s [Terms](\(AccountConfiguration.termsURL.absoluteString)) and [Privacy Policy](\(AccountConfiguration.privacyURL.absoluteString)).")
            .font(WS.font(11))
            .foregroundColor(WS.steel)
            .tint(WS.accent)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Confirming the address

    private func confirm(_ email: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CalloutView(callout: Callout(
                .info, "Check your email",
                "We sent a link to \(email). Open it to confirm the address, then come back here and sign in. The link works for an hour."
            ))
            if account.isDemonstration {
                CalloutView(callout: Callout(
                    .info, "Demonstration service",
                    "No email is sent and nothing leaves this device. The address is confirmed when you continue."
                ))
            }
            Button("I’ve Confirmed, Sign In") { account.confirmedEmail() }
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, expands: compact))
                .disabled(account.busy != nil)
            WrappingRow(spacing: 16) {
                Button("Send the Link Again") {
                    Task { await account.resendConfirmation() }
                }
                .buttonStyle(SettingsLinkStyle())
                Button("Use Another Address") { account.show(.create) }
                    .buttonStyle(SettingsLinkStyle())
            }
            .disabled(account.busy != nil)
        }
    }

    // MARK: A forgotten password

    private var forgot: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsNote("We’ll email a one-time code to the address on your account. Enter it here with a new password.")
            emailField(submit: askForCode)
            Button("Email Me a Reset Code", action: askForCode)
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, expands: compact))
                .disabled(account.busy != nil || !AccountService.looksLikeEmail(address))
            Button("Back to Sign In") { account.show(.start) }
                .buttonStyle(SettingsLinkStyle())
                .disabled(account.busy != nil)
        }
    }

    private func askForCode() {
        guard account.busy == nil, AccountService.looksLikeEmail(address) else { return }
        Task { await account.askForPasswordReset() }
    }

    private func reset(_ email: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsNote("If \(email) has a Penlift account, a reset code is on its way. It works for 30 minutes. Paste it here and choose a new password.")
            if let demo = account.demoCode {
                CalloutView(callout: Callout(
                    .info, "Demonstration service",
                    "No email is sent and nothing leaves this device. The code is \(demo)."
                ))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Reset code")
                    .font(WS.font(11, .medium))
                    .foregroundColor(WS.steel)
                TextField("", text: $account.code)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: WS.textSize(13), design: .monospaced))
                    .codePaste()
                    .accessibilityLabel("Reset code")
            }
            passwordField("New password", new: true, submit: finishReset)
            if let problem = passwordProblem {
                Text(problem)
                    .font(WS.font(11))
                    .foregroundColor(WS.steel)
            }
            Button("Set New Password", action: finishReset)
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, expands: compact))
                .disabled(!canReset)
            SettingsNote("Setting a new password signs every device out of your account.")
            WrappingRow(spacing: 16) {
                Button("Send a New Code") {
                    Task { await account.askForPasswordReset() }
                }
                .buttonStyle(SettingsLinkStyle())
                Button("Back to Sign In") { account.show(.start) }
                    .buttonStyle(SettingsLinkStyle())
            }
            .disabled(account.busy != nil)
        }
    }

    private var canReset: Bool {
        account.busy == nil && !account.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && PlatformAccountService.passwordProblem(account.password) == nil
    }

    private func finishReset() {
        guard canReset else { return }
        Task { await account.resetPassword() }
    }

    // MARK: Fields

    private func emailField(submit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Email")
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            TextField("you@example.com", text: $account.email)
                .textFieldStyle(.roundedBorder)
                .font(WS.font(13))
                .accountEmailEntry()
                .onSubmit(submit)
                .accessibilityLabel("Email")
        }
    }

    private func passwordField(_ label: String, new: Bool, submit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            SecureField("", text: $account.password)
                .textFieldStyle(.roundedBorder)
                .font(WS.font(13))
                .passwordEntry(new: new)
                .onSubmit(submit)
                .accessibilityLabel(label)
        }
    }
}

/// Changing the password while signed in.
struct PasswordCard: View {
    @ObservedObject var account: AccountModel
    @Environment(\.workspaceCompact) private var compact

    @State private var current = ""
    @State private var new = ""
    @State private var signsOutOthers = true

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                InspectorHeader(eyebrow: "PASSWORD", title: "Change your password")
                field("Current password", $current, new: false)
                field("New password", $new, new: true)
                if !new.isEmpty, let problem = PlatformAccountService.passwordProblem(new) {
                    Text(problem)
                        .font(WS.font(11))
                        .foregroundColor(WS.steel)
                }
                Toggle(isOn: $signsOutOthers) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sign out every other device")
                            .font(WS.font(13, .medium))
                            .foregroundColor(WS.ink)
                        Text("Do this if someone else may know the old password.")
                            .font(WS.font(11))
                            .foregroundColor(WS.steel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(WS.accent)
                Button("Change Password") {
                    Task {
                        if await account.changePassword(current: current, new: new, signOutOthers: signsOutOthers) {
                            current = ""
                            new = ""
                        }
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, expands: compact))
                .disabled(account.busy != nil || current.isEmpty || PlatformAccountService.passwordProblem(new) != nil)
            }
        }
    }

    private func field(_ label: String, _ text: Binding<String>, new: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            SecureField("", text: text)
                .textFieldStyle(.roundedBorder)
                .font(WS.font(13))
                .passwordEntry(new: new)
                .accessibilityLabel(label)
        }
    }
}

private extension View {
    @ViewBuilder
    func accountEmailEntry() -> some View {
        #if os(macOS)
        textContentType(.username)
        #else
        keyboardType(.emailAddress)
            .textContentType(.username)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #endif
    }

    @ViewBuilder
    func nameEntry() -> some View {
        #if os(macOS)
        self
        #else
        textContentType(.name)
            .textInputAutocapitalization(.words)
        #endif
    }

    @ViewBuilder
    func codePaste() -> some View {
        #if os(macOS)
        self
        #else
        textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #endif
    }
}

extension View {
    /// Lets the system's password manager offer a saved password, or a strong new one.
    @ViewBuilder
    func passwordEntry(new: Bool) -> some View {
        #if os(macOS)
        if #available(macOS 14.0, *) {
            textContentType(new ? .newPassword : .password)
        } else {
            textContentType(.password)
        }
        #else
        textContentType(new ? .newPassword : .password)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #endif
    }
}
