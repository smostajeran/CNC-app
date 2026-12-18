import AuthenticationServices
import CNCCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Signing in, making an account, and getting back into one. All three are the same two
/// steps: say who you are, then prove it with a code or with Apple.
struct SignInCard: View {
    @ObservedObject var account: AccountModel
    /// Set where the card sits in a narrow column, whatever the window's size.
    var narrow = false
    @Environment(\.workspaceCompact) private var wide
    private var compact: Bool { wide || narrow }

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 14) {
                InspectorHeader(
                    eyebrow: account.isRecovering ? "ACCOUNT RECOVERY" : "OPTIONAL",
                    title: title
                )
                if let callout = signedOutCallout {
                    CalloutView(callout: callout)
                }
                if account.capabilities.signInMethod == .password {
                    PasswordSignIn(account: account, compact: compact)
                } else {
                    switch account.signInStep {
                    case .code(_, let email):
                        codeStep(email)
                    default:
                        start
                    }
                }
            }
        }
    }

    private var title: String {
        if account.isRecovering { return "Get back into your account" }
        switch account.signInStep {
        case .create: return "Create your Penlift account"
        case .confirmEmail: return "Confirm your email"
        case .forgot, .reset: return "Reset your password"
        case .start, .code: return "Sign in to Penlift"
        }
    }

    private var signedOutCallout: Callout? {
        let device = account.device.platform.title
        switch account.signOutReason {
        case .revokedElsewhere:
            return Callout(
                .warning, "This \(device) was signed out",
                "Its sign-in was ended from another device, or by the account service. Your projects, plotter settings and purchase are untouched. Sign in again whenever you like."
            )
        case .expired:
            return Callout(
                .info, "Your sign-in ran out",
                "It had not been used for a while. Sign in again to see your account. Nothing on this \(device) changed."
            )
        default:
            return nil
        }
    }

    // MARK: Who you are

    private var start: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsNote(
                account.isRecovering
                    ? "We’ll email a code to the address on your account. Enter it here to get back in."
                    : "One account keeps your profile, your devices and your plotters together on your Mac, iPad and iPhone. New here? The same steps make your account. Your drawings and projects stay on your devices."
            )

            if account.canSignInWithApple, !account.isRecovering {
                AppleIDButton(enabled: account.busy == nil) {
                    Task { await account.signInWithApple() }
                }
                HStack(spacing: 10) {
                    SettingsDivider()
                    Text("or")
                        .font(WS.font(11, .medium))
                        .foregroundColor(WS.steel)
                    SettingsDivider()
                }
                .accessibilityHidden(true)
            }

            emailRow

            if account.isRecovering {
                Toggle(isOn: $account.recoverySignsOutOthers) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sign out every other device")
                            .font(WS.font(13, .medium))
                            .foregroundColor(WS.ink)
                        Text("Do this if someone else may be able to get into your account.")
                            .font(WS.font(11))
                            .foregroundColor(WS.steel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(WS.accent)
                Text("No longer have that address? [Get help](\(AccountConfiguration.supportURL.absoluteString))")
                    .font(WS.font(12))
                    .foregroundColor(WS.steel)
                    .tint(WS.accent)
            }

            Button(account.isRecovering ? "Back to Sign In" : "Can’t get into your account?") {
                account.isRecovering.toggle()
                account.failure = nil
            }
            .buttonStyle(SettingsLinkStyle())

            Text("By continuing you agree to Penlift’s [Terms](\(AccountConfiguration.termsURL.absoluteString)) and [Privacy Policy](\(AccountConfiguration.privacyURL.absoluteString)).")
                .font(WS.font(11))
                .foregroundColor(WS.steel)
                .tint(WS.accent)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var emailRow: some View {
        let field = VStack(alignment: .leading, spacing: 4) {
            Text("Email")
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            TextField("you@example.com", text: $account.email)
                .textFieldStyle(.roundedBorder)
                .font(WS.font(13))
                .emailEntry()
                .onSubmit(send)
                .accessibilityLabel("Email")
        }
        let button = Button(account.isRecovering ? "Email Me a Recovery Code" : "Email Me a Code", action: send)
            .buttonStyle(WorkspaceButtonStyle(kind: .primary, expands: compact))
            .disabled(!canSend)

        if compact {
            VStack(alignment: .leading, spacing: 10) {
                field
                button
            }
        } else {
            HStack(alignment: .bottom, spacing: 10) {
                field
                button.fixedSize()
            }
        }
    }

    private var canSend: Bool {
        account.busy == nil && AccountService.looksLikeEmail(account.email.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func send() {
        guard canSend else { return }
        Task { await account.sendCode() }
    }

    // MARK: Proving it

    private func codeStep(_ email: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsNote("We sent a 6-digit code to \(email). It works for 10 minutes, and for this sign-in only.")
            if let demo = account.demoCode {
                CalloutView(callout: Callout(
                    .info, "Demonstration service",
                    "No email is sent and nothing leaves this device. The code is \(demo)."
                ))
            }
            let field = VStack(alignment: .leading, spacing: 4) {
                Text("Code")
                    .font(WS.font(11, .medium))
                    .foregroundColor(WS.steel)
                TextField("000000", text: $account.code)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: WS.textSize(15), weight: .medium, design: .monospaced))
                    .codeEntry()
                    .onSubmit(confirm)
                    .accessibilityLabel("Sign-in code")
            }
            let button = Button(account.isRecovering ? "Recover Account" : "Sign In", action: confirm)
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, expands: compact))
                .disabled(!canConfirm)
            if compact {
                VStack(alignment: .leading, spacing: 10) {
                    field
                    button
                }
            } else {
                HStack(alignment: .bottom, spacing: 10) {
                    field.frame(maxWidth: 180)
                    button.fixedSize()
                    Spacer(minLength: 0)
                }
            }
            WrappingRow(spacing: 16) {
                Button("Send a New Code") {
                    Task { await account.sendCode() }
                }
                .buttonStyle(SettingsLinkStyle())
                .disabled(account.busy != nil)
                Button("Use Another Address") {
                    account.useAnotherAddress()
                }
                .buttonStyle(SettingsLinkStyle())
            }
        }
    }

    private var canConfirm: Bool {
        let digits = account.code.filter(\.isNumber)
        return account.busy == nil && digits.count == 6
    }

    private func confirm() {
        guard canConfirm else { return }
        Task { await account.confirmCode() }
    }
}

/// A button that reads as a link: accent text, a full-height target on touch screens.
struct SettingsLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(WS.font(12, .medium))
                .foregroundColor(isEnabled ? WS.accent : WS.steel)
                .frame(minHeight: WS.touch ? 44 : 22)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}

private extension View {
    @ViewBuilder
    func emailEntry() -> some View {
        #if os(macOS)
        textContentType(.username)
        #else
        keyboardType(.emailAddress)
            .textContentType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.continue)
        #endif
    }

    @ViewBuilder
    func codeEntry() -> some View {
        #if os(macOS)
        textContentType(.oneTimeCode)
        #else
        keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            .autocorrectionDisabled()
        #endif
    }
}

/// Apple's own Sign in with Apple button, as tall and as round as Penlift's buttons.
struct AppleIDButton: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        AppleIDButtonHost(enabled: enabled, action: action)
            .frame(maxWidth: .infinity)
            .frame(height: WS.controlHeight(36))
            .opacity(enabled ? 1 : 0.5)
    }
}

@MainActor
final class AppleIDButtonTarget: NSObject {
    var action: () -> Void = {}

    @objc func pressed() {
        action()
    }
}

#if os(macOS)
private struct AppleIDButtonHost: NSViewRepresentable {
    let enabled: Bool
    let action: () -> Void

    func makeCoordinator() -> AppleIDButtonTarget { AppleIDButtonTarget() }

    func makeNSView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(authorizationButtonType: .signIn, authorizationButtonStyle: .black)
        button.cornerRadius = 7
        button.target = context.coordinator
        button.action = #selector(AppleIDButtonTarget.pressed)
        return button
    }

    func updateNSView(_ button: ASAuthorizationAppleIDButton, context: Context) {
        context.coordinator.action = action
        button.isEnabled = enabled
    }
}
#else
private struct AppleIDButtonHost: UIViewRepresentable {
    let enabled: Bool
    let action: () -> Void

    func makeCoordinator() -> AppleIDButtonTarget { AppleIDButtonTarget() }

    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(authorizationButtonType: .signIn, authorizationButtonStyle: .black)
        button.cornerRadius = 7
        button.addTarget(context.coordinator, action: #selector(AppleIDButtonTarget.pressed), for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
        context.coordinator.action = action
        button.isEnabled = enabled
    }
}
#endif

/// The customer's picture in a circle, or their initials when they have none.
struct ProfilePicture: View {
    let picture: Data?
    let initials: String?
    var side: CGFloat = 64

    var body: some View {
        Group {
            if let image = picture.flatMap(PictureCodec.image) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else if let initials {
                Text(initials)
                    .font(.system(size: side * 0.36, weight: .semibold))
                    .foregroundColor(WS.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Tone.info.background)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: side * 0.42))
                    .foregroundColor(WS.steel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(WS.mist)
            }
        }
        .frame(width: side, height: side)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(WS.mist, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// Turns a chosen image into the small square JPEG the account keeps, and back into
/// something to draw.
enum PictureCodec {
    static let side = 512

    static func image(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// A centred square no larger than `side`, as a JPEG under the service's size limit.
    /// Location and camera details in the original are not carried over.
    static func prepared(_ original: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(original as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side * 2,
        ]
        guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let edge = min(scaled.width, scaled.height)
        let crop = CGRect(x: (scaled.width - edge) / 2, y: (scaled.height - edge) / 2, width: edge, height: edge)
        guard let square = scaled.cropping(to: crop) else { return nil }

        let target = min(edge, side)
        guard let context = CGContext(
            data: nil, width: target, height: target, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: target, height: target))
        context.draw(square, in: CGRect(x: 0, y: 0, width: target, height: target))
        guard let drawn = context.makeImage() else { return nil }

        for quality in [0.85, 0.7, 0.5] {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output, UTType.jpeg.identifier as CFString, 1, nil
            ) else { return nil }
            CGImageDestinationAddImage(
                destination, drawn, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
            )
            guard CGImageDestinationFinalize(destination) else { return nil }
            if output.length <= AccountAPI.maxProfileImageBytes { return output as Data }
        }
        return nil
    }
}
