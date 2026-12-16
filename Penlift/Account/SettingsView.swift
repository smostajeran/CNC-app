import CNCCore
import SwiftUI

/// The panes of Settings, in the order they are listed.
enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case profile
    case devices
    case plotters
    case purchase
    case privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .profile: return "Profile"
        case .devices: return "My Devices"
        case .plotters: return "My Plotters"
        case .purchase: return "Purchase Information"
        case .privacy: return "Privacy & Security"
        }
    }

    var symbol: String {
        switch self {
        case .profile: return "person.crop.circle"
        case .devices: return "laptopcomputer.and.iphone"
        case .plotters: return "scribble.variable"
        case .purchase: return "bag"
        case .privacy: return "hand.raised"
        }
    }

    var subtitle: String {
        switch self {
        case .profile: return "An account is optional. Penlift plots without one, and without the internet."
        case .devices: return "The Macs, iPads and iPhones you have chosen to list on your account."
        case .plotters: return "The plotters you use with Penlift. They are kept apart from your Apple devices."
        case .purchase: return "What the App Store says about this copy of Penlift."
        case .privacy: return "What Penlift sends, what you have agreed to, and your data."
        }
    }

    /// The line under a section's name in the list.
    @MainActor
    func summary(_ account: AccountModel, machine: MachineProfile) -> String {
        switch self {
        case .profile:
            if !account.isAvailable { return "Not available" }
            return account.customer?.profile.shownName ?? "Not signed in"
        case .devices:
            guard account.isSignedIn, account.hasLoaded else { return account.device.platform.thisDevice.capitalizedFirst }
            return account.devices.count == 1 ? "1 device" : "\(account.devices.count) devices"
        case .plotters:
            guard account.isSignedIn, account.hasLoaded, !account.plotters.isEmpty else { return machine.name }
            return account.plotters.count == 1 ? "1 plotter" : "\(account.plotters.count) plotters"
        case .purchase:
            return account.purchase.title
        case .privacy:
            return "Your data and choices"
        }
    }

    private static let remembered = "settings.lastSection"

    /// The pane that was open last time.
    static var last: SettingsSection {
        UserDefaults.standard.string(forKey: remembered).flatMap(SettingsSection.init(rawValue:)) ?? .profile
    }

    func remember() {
        UserDefaults.standard.set(rawValue, forKey: Self.remembered)
    }
}

private struct OpenPenliftSettingsKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    /// Opens Settings: a window on the Mac, a sheet on iPhone and iPad.
    var openPenliftSettings: @MainActor () -> Void {
        get { self[OpenPenliftSettingsKey.self] }
        set { self[OpenPenliftSettingsKey.self] = newValue }
    }
}

extension String {
    var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}

/// Settings: the account and what belongs to it. Nothing here is needed to plot.
///
/// A wide space gets the list of sections beside the open pane; a narrow one gets the
/// list first and each pane on its own screen.
struct PenliftSettingsView: View {
    @ObservedObject var account: AccountModel
    let machine: MachineProfile
    let compact: Bool
    /// Fetches the account when the screen appears. The fixtures draw a state as it is.
    var loads = true
    /// Closes a sheet. Nil in a window, which has its own close button.
    var close: (() -> Void)?

    @State private var section: SettingsSection
    @State private var path: [SettingsSection]
    private let remembers: Bool

    init(
        account: AccountModel, machine: MachineProfile, compact: Bool,
        showing: SettingsSection? = nil, loads: Bool = true, close: (() -> Void)? = nil
    ) {
        self.account = account
        self.machine = machine
        self.compact = compact
        self.loads = loads
        self.close = close
        remembers = showing == nil
        _section = State(initialValue: showing ?? SettingsSection.last)
        _path = State(initialValue: showing.map { [$0] } ?? [])
    }

    var body: some View {
        Group {
            if compact {
                stacked
            } else {
                sideBySide
            }
        }
        .environment(\.workspaceCompact, compact)
        .background(WS.window)
        .preferredColorScheme(.light)
        .task {
            if loads { await account.refresh() }
        }
        .onChange(of: section) { opened in
            if remembers { opened.remember() }
        }
    }

    // MARK: Wide

    private var sideBySide: some View {
        HStack(spacing: 0) {
            SettingsSidebar(account: account, machine: machine, section: $section)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 12) {
                        SettingsHeading(section: section)
                        if let close {
                            Button("Done", action: close)
                                .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 32))
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                    AccountBanners(account: account)
                    SettingsPane(account: account, machine: machine, section: section) { section = .profile }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 24)
                .frame(maxWidth: 660, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(WS.window)
        }
        #if os(macOS)
        .navigationTitle(section.title)
        #endif
    }

    // MARK: Narrow

    private var stacked: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AccountSummaryCard(account: account)
                    AccountBanners(account: account)
                    WorkspaceCard(horizontalPadding: 6, verticalPadding: 6) {
                        VStack(spacing: 0) {
                            ForEach(SettingsSection.allCases) { item in
                                NavigationLink(value: item) {
                                    SettingsListRow(
                                        symbol: item.symbol, title: item.title,
                                        detail: item.summary(account, machine: machine)
                                    )
                                }
                                .buttonStyle(.plain)
                                if item != SettingsSection.allCases.last {
                                    Rectangle().fill(WS.mist).frame(height: 1).padding(.leading, 54)
                                }
                            }
                        }
                    }
                    if account.isSignedIn {
                        SignOutButton(account: account, expands: true)
                    }
                }
                .padding(16)
            }
            .background(WS.window)
            .navigationTitle("Settings")
            .settingsBarStyle()
            .toolbar {
                if let close {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: close)
                    }
                }
            }
            .navigationDestination(for: SettingsSection.self) { item in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(item.subtitle)
                            .font(WS.font(13))
                            .foregroundColor(WS.steel)
                            .fixedSize(horizontal: false, vertical: true)
                        AccountBanners(account: account)
                        SettingsPane(account: account, machine: machine, section: item) {
                            path = [.profile]
                        }
                    }
                    .padding(16)
                }
                .background(WS.window)
                .navigationTitle(item.title)
                .settingsBarStyle()
                .onAppear {
                    if remembers { item.remember() }
                }
            }
        }
        .tint(WS.accent)
    }
}

private extension View {
    @ViewBuilder
    func settingsBarStyle() -> some View {
        #if os(macOS)
        self
        #else
        navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.white, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        #endif
    }
}

/// One pane's cards.
private struct SettingsPane: View {
    @ObservedObject var account: AccountModel
    let machine: MachineProfile
    let section: SettingsSection
    let showProfile: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch section {
            case .profile: ProfilePane(account: account)
            case .devices: DevicesPane(account: account, showProfile: showProfile)
            case .plotters: PlottersPane(account: account, machine: machine, showProfile: showProfile)
            case .purchase: PurchasePane(account: account, showProfile: showProfile)
            case .privacy: PrivacyPane(account: account, showProfile: showProfile)
            }
        }
    }
}

private struct SettingsHeading: View {
    let section: SettingsSection

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WS.eyebrow("SETTINGS", color: WS.accent)
            Text(section.title)
                .font(WS.font(26, .bold))
                .foregroundColor(WS.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(section.subtitle)
                .font(WS.font(13))
                .foregroundColor(WS.steel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The list of sections on a wide screen, in the workspace sidebar's colours.
private struct SettingsSidebar: View {
    @ObservedObject var account: AccountModel
    let machine: MachineProfile
    @Binding var section: SettingsSection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    WS.eyebrow("PENLIFT", color: WS.sidebarCaption)
                    Text("Settings")
                        .font(WS.font(17, .semibold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)

                VStack(spacing: 6) {
                    ForEach(SettingsSection.allCases) { item in
                        row(item)
                    }
                }
            }

            Spacer(minLength: 16)

            if let customer = account.customer {
                VStack(alignment: .leading, spacing: 10) {
                    Rectangle().fill(WS.sidebarDivider).frame(height: 1)
                    VStack(alignment: .leading, spacing: 2) {
                        WS.eyebrow("SIGNED IN", color: WS.sidebarCaption)
                        Text(customer.profile.shownName)
                            .font(WS.font(12, .medium))
                            .foregroundColor(WS.sidebarTool)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .accessibilityElement(children: .combine)
                    SignOutButton(account: account, onDark: true)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 20)
        .frame(width: WS.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(WS.sidebar)
    }

    private func row(_ item: SettingsSection) -> some View {
        let selected = item == section
        let detail = item.summary(account, machine: machine)
        return Button {
            section = item
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 25, height: 25)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(selected ? WS.sidebarSelectedMarker : WS.sidebarMarker)
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(WS.font(13, .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(detail)
                        .font(WS.font(10, .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundColor(selected ? WS.sidebarSelectedSublabel : WS.sidebarSublabel)
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? WS.sidebarSelected : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title), \(detail)")
        .accessibilityValue(selected ? "Selected" : "")
    }
}

/// A section in the narrow screen's list.
private struct SettingsListRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(WS.accent)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8).fill(Tone.info.background))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(WS.font(14, .semibold))
                    .foregroundColor(WS.ink)
                Text(detail)
                    .font(WS.font(11))
                    .foregroundColor(WS.steel)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(WS.steel)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Who is signed in, at the top of the narrow screen's list.
private struct AccountSummaryCard: View {
    @ObservedObject var account: AccountModel

    var body: some View {
        WorkspaceCard {
            HStack(spacing: 14) {
                ProfilePicture(picture: account.picture, initials: account.customer?.profile.initials, side: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(WS.font(16, .semibold))
                        .foregroundColor(WS.ink)
                        .lineLimit(1)
                    Text(detail)
                        .font(WS.font(12))
                        .foregroundColor(WS.steel)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var title: String {
        if let customer = account.customer { return customer.profile.shownName }
        return account.isAvailable ? "Not signed in" : "Penlift accounts"
    }

    private var detail: String {
        if let customer = account.customer { return customer.profile.email ?? "Signed in with Apple" }
        return account.isAvailable
            ? "An account is optional. Penlift plots without one."
            : "Not available in this version. Penlift works without one."
    }
}

/// Signs this device out. Nothing stored on it is touched.
struct SignOutButton: View {
    @ObservedObject var account: AccountModel
    var onDark = false
    var expands = false

    var body: some View {
        Button {
            Task { await account.signOut() }
        } label: {
            if onDark {
                Text("Sign Out")
                    .font(WS.font(12, .medium))
                    .foregroundColor(WS.sidebarTool)
                    .frame(maxWidth: .infinity, minHeight: WS.touch ? 36 : nil, alignment: .leading)
                    .contentShape(Rectangle())
            } else {
                Text("Sign Out").frame(maxWidth: expands ? .infinity : nil)
            }
        }
        .buttonStyle(SignOutStyle(plain: onDark))
        .disabled(account.busy != nil)
        .help("Sign this \(account.device.platform.title) out. Projects, plotter settings and your purchase stay as they are.")
    }

    /// Plain on the dark sidebar, a bordered button elsewhere.
    private struct SignOutStyle: ButtonStyle {
        let plain: Bool

        func makeBody(configuration: Configuration) -> some View {
            if plain {
                configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
            } else {
                WorkspaceButtonStyle(kind: .secondary).makeBody(configuration: configuration)
            }
        }
    }
}

/// What is happening to the account right now: unreachable, a failure, good news, work under way.
struct AccountBanners: View {
    @ObservedObject var account: AccountModel

    var body: some View {
        let showsLoading = account.isLoading && !account.hasLoaded && account.isSignedIn
        if account.isOffline || account.failure != nil || account.notice != nil || account.busy != nil || showsLoading {
            VStack(alignment: .leading, spacing: 10) {
                if account.isOffline {
                    SettingsBanner(
                        tone: .warning,
                        title: "The account service can’t be reached",
                        message: account.hasLoaded
                            ? "This is your account as it was last seen. Plotting is not affected."
                            : "Your account will show when the service answers. Plotting is not affected.",
                        actionTitle: "Try Again",
                        action: { Task { await account.refresh() } }
                    )
                }
                if let failure = account.failure {
                    SettingsBanner(tone: .danger, title: "That didn’t work", message: failure, dismiss: {
                        account.failure = nil
                    })
                }
                if let notice = account.notice {
                    SettingsBanner(tone: .ok, title: "Done", message: notice, dismiss: {
                        account.notice = nil
                    })
                }
                if let busy = account.busy {
                    progress("\(busy)…")
                } else if showsLoading {
                    progress("Loading your account…")
                }
            }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 9) {
            ProgressView()
                .controlSize(.small)
            Text(text)
                .font(WS.font(12, .medium))
                .foregroundColor(WS.steel)
        }
        .accessibilityElement(children: .combine)
    }
}

struct SettingsBanner: View {
    let tone: Tone
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?
    var dismiss: (() -> Void)?

    init(
        tone: Tone, title: String, message: String,
        actionTitle: String? = nil, action: (() -> Void)? = nil, dismiss: (() -> Void)? = nil
    ) {
        self.tone = tone
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
        self.dismiss = dismiss
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(WS.font(12, .semibold))
                    .foregroundColor(tone.foreground)
                Text(message)
                    .font(WS.font(12))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(WorkspaceButtonStyle(height: 26, horizontalPadding: 10, cornerRadius: 6, fontSize: 11))
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(WS.steel)
                        .frame(width: WS.touch ? 44 : 22, height: WS.touch ? 44 : 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(tone.calloutBackground))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tone.foreground.opacity(0.18), lineWidth: 1))
    }
}

// MARK: Pieces the panes share

/// Supporting text in a card.
struct SettingsNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(WS.font(12))
            .foregroundColor(WS.steel)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle().fill(WS.mist).frame(height: 1)
    }
}

/// A text field under its label.
struct SettingsField: View {
    let label: String
    @Binding var text: String
    var prompt = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            TextField(prompt, text: $text)
                .textFieldStyle(.roundedBorder)
                .font(WS.font(13))
                .autocorrectionDisabled()
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shown in a pane that needs an account, to someone who has none open.
struct SignInPrompt: View {
    @ObservedObject var account: AccountModel
    let reason: String
    let showProfile: () -> Void

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                if account.isAvailable {
                    InspectorHeader(eyebrow: "OPTIONAL", title: "Sign in to see this on your account")
                    SettingsNote(reason)
                    Button("Sign In…", action: showProfile)
                        .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                } else {
                    InspectorHeader(eyebrow: "ACCOUNTS", title: "Not available in this version")
                    SettingsNote(SettingsText.unavailable)
                }
            }
        }
    }
}

/// A list that has nothing in it yet.
struct SettingsEmpty: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .regular))
                .foregroundColor(WS.steel)
                .accessibilityHidden(true)
            Text(title)
                .font(WS.font(13, .semibold))
                .foregroundColor(WS.ink)
            Text(detail)
                .font(WS.font(12))
                .foregroundColor(WS.steel)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }
}

enum SettingsText {
    static let unavailable = "Penlift accounts are not switched on in this copy of the app. Nothing is missing: every part of Penlift works without an account, and nothing is sent anywhere."

    static func day(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    static func moment(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
