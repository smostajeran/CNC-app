import CNCCore
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import PhotosUI
import UIKit
#endif

// MARK: Profile

struct ProfilePane: View {
    @ObservedObject var account: AccountModel

    var body: some View {
        if !account.isAvailable {
            WorkspaceCard {
                VStack(alignment: .leading, spacing: 12) {
                    InspectorHeader(eyebrow: "ACCOUNTS", title: "Not available in this version")
                    SettingsNote(SettingsText.unavailable)
                }
            }
        } else if let customer = account.customer {
            ProfileSummary(account: account, customer: customer)
            if account.capabilities.editsProfile {
                ProfileForm(account: account, profile: customer.profile)
            }
            if account.capabilities.changesPassword {
                PasswordCard(account: account)
            }
            AccountFacts(customer: customer, usesPassword: account.capabilities.signInMethod == .password)
        } else {
            SignInCard(account: account)
        }
    }
}

/// The customer's picture, name and address.
private struct ProfileSummary: View {
    @ObservedObject var account: AccountModel
    let customer: Customer
    #if !os(macOS)
    @State private var picked: PhotosPickerItem?
    #endif

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    ProfilePicture(picture: account.picture, initials: customer.profile.initials)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(customer.profile.shownName)
                            .font(WS.font(18, .semibold))
                            .foregroundColor(WS.ink)
                            .lineLimit(2)
                        if let email = customer.profile.email {
                            WrappingRow(spacing: 8) {
                                Text(email)
                                    .font(WS.font(12))
                                    .foregroundColor(WS.steel)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                BadgeView(badge: customer.profile.emailVerified
                                    ? Badge("Verified", .ok) : Badge("Not verified", .warning))
                            }
                        } else {
                            Text("Signed in with Apple")
                                .font(WS.font(12))
                                .foregroundColor(WS.steel)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                if account.capabilities.profilePicture {
                    WrappingRow(spacing: 9) {
                        choosePicture
                        if account.picture != nil {
                            Button("Remove Picture") {
                                Task { await account.removePicture() }
                            }
                            .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 32))
                            .disabled(account.busy != nil)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var choosePicture: some View {
        #if os(macOS)
        Button("Choose Picture…") {
            FileDialogs.open(types: [.image], message: "Choose a picture for your profile") { url in
                guard let data = try? Data(contentsOf: url) else {
                    account.failure = "That file could not be opened."
                    return
                }
                use(data)
            }
        }
        .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 32))
        .disabled(account.busy != nil)
        #else
        PhotosPicker(selection: $picked, matching: .images) {
            Text("Choose Picture…")
        }
        .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 32))
        .disabled(account.busy != nil)
        .onChange(of: picked) { item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                picked = nil
                if let data {
                    use(data)
                } else {
                    account.failure = "That picture could not be opened."
                }
            }
        }
        #endif
    }

    private func use(_ original: Data) {
        guard let jpeg = PictureCodec.prepared(original) else {
            account.failure = "That file could not be read as a picture."
            return
        }
        Task { await account.setPicture(jpeg) }
    }
}

/// The parts of a profile its owner can change.
private struct ProfileForm: View {
    @ObservedObject var account: AccountModel
    let profile: CustomerProfile
    @Environment(\.workspaceCompact) private var compact

    @State private var first: String
    @State private var last: String
    @State private var display: String
    @State private var country: String
    @State private var language: String

    init(account: AccountModel, profile: CustomerProfile) {
        self.account = account
        self.profile = profile
        _first = State(initialValue: profile.firstName)
        _last = State(initialValue: profile.lastName)
        _display = State(initialValue: profile.displayName)
        _country = State(initialValue: profile.country ?? "")
        _language = State(initialValue: profile.language ?? "")
    }

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 14) {
                InspectorHeader(eyebrow: "YOUR DETAILS", title: "Name and region")
                if compact {
                    SettingsField(label: "First name", text: $first)
                    SettingsField(label: "Last name", text: $last)
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        SettingsField(label: "First name", text: $first)
                        SettingsField(label: "Last name", text: $last)
                    }
                }
                SettingsField(label: "Display name", text: $display, prompt: "How Penlift shows your name")
                if compact {
                    countryPicker
                    languagePicker
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        countryPicker
                        languagePicker
                    }
                }
                HStack(spacing: 9) {
                    Button("Save Changes") {
                        Task { await account.saveProfile(patch) }
                    }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                    .disabled(!changed || account.busy != nil)
                    if changed {
                        Button("Revert", action: sync)
                            .buttonStyle(WorkspaceButtonStyle(kind: .secondary))
                    }
                }
            }
        }
        .onChange(of: profile) { _ in sync() }
    }

    private var countryPicker: some View {
        chooser("Country or region", selection: $country, choices: Regions.countries(including: country))
    }

    private var languagePicker: some View {
        chooser("Preferred language", selection: $language, choices: Regions.languages(including: language))
    }

    private func chooser(_ label: String, selection: Binding<String>, choices: [Regions.Choice]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            Picker(label, selection: selection) {
                Text("Not set").tag("")
                ForEach(choices) { choice in
                    Text(choice.name).tag(choice.code)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(WS.ink)
            .accessibilityLabel(label)
            #if os(iOS)
            // A menu picker has no outline of its own on iPhone and iPad; give it the
            // text fields' one so the form reads as one set of fields.
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(WS.mist, lineWidth: 1))
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var patch: ProfilePatch {
        func cleaned(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return ProfilePatch(
            firstName: cleaned(first) == profile.firstName ? nil : cleaned(first),
            lastName: cleaned(last) == profile.lastName ? nil : cleaned(last),
            displayName: cleaned(display) == profile.displayName ? nil : cleaned(display),
            country: country == (profile.country ?? "") ? nil : country,
            language: language == (profile.language ?? "") ? nil : language
        )
    }

    private var changed: Bool { patch != ProfilePatch() }

    private func sync() {
        first = profile.firstName
        last = profile.lastName
        display = profile.displayName
        country = profile.country ?? ""
        language = profile.language ?? ""
    }
}

/// Countries and languages to choose from, named in the device's language.
enum Regions {
    struct Choice: Identifiable, Equatable {
        let code: String
        let name: String
        var id: String { code }
    }

    private static let countryList: [Choice] = Locale.Region.isoRegions
        .map(\.identifier)
        // Two letters is a country or territory; three digits is a continent or the world.
        .filter { $0.count == 2 }
        .compactMap { code in Locale.current.localizedString(forRegionCode: code).map { Choice(code: code, name: $0) } }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    private static let languageList: [Choice] = [
        "ar", "de", "en", "es", "fa", "fr", "hi", "it", "ja", "ko", "nl", "pl", "pt", "ru", "tr", "zh",
    ]
        .compactMap { code in Locale.current.localizedString(forLanguageCode: code).map { Choice(code: code, name: $0.capitalizedFirst) } }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    /// The list, with the value already on the profile added if the list lacks it.
    static func countries(including code: String) -> [Choice] {
        with(code, in: countryList, name: Locale.current.localizedString(forRegionCode: code))
    }

    static func languages(including code: String) -> [Choice] {
        with(code, in: languageList, name: Locale.current.localizedString(forIdentifier: code))
    }

    private static func with(_ code: String, in list: [Choice], name: String?) -> [Choice] {
        guard !code.isEmpty, !list.contains(where: { $0.code == code }) else { return list }
        return list + [Choice(code: code, name: name ?? code)]
    }
}

/// What the account is, apart from what its owner types: its number, age, ways in and products.
private struct AccountFacts: View {
    let customer: Customer
    var usesPassword = false

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 11) {
                InspectorHeader(eyebrow: "ACCOUNT", title: "Your Penlift account")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Customer ID")
                        .font(WS.font(12))
                        .foregroundColor(WS.steel)
                    Spacer(minLength: 8)
                    Text(customer.id)
                        .font(.system(size: WS.textSize(12), weight: .medium, design: .monospaced))
                        .foregroundColor(WS.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Copy") { Clipboard.copy(customer.id) }
                        .buttonStyle(SettingsLinkStyle())
                        .accessibilityLabel("Copy customer ID")
                }
                InfoRowView(label: "Member since", value: SettingsText.day(customer.createdAt))
                ForEach(customer.identities) { identity in
                    InfoRowView(
                        label: identity.provider == .apple
                            ? "Signs in with Apple"
                            : usesPassword ? "Signs in with email and a password" : "Signs in with an email code",
                        value: identity.label
                    )
                }
                if !customer.products.isEmpty {
                    SettingsDivider()
                    WS.eyebrow("PRODUCTS")
                    ForEach(customer.products) { product in
                        InfoRowView(label: product.productName, value: "Since \(SettingsText.day(product.firstUsedAt))")
                    }
                }
            }
        }
    }
}

@MainActor
enum Clipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

// MARK: My Devices

struct DevicesPane: View {
    @ObservedObject var account: AccountModel
    let showProfile: () -> Void

    @State private var name = ""
    @State private var renaming: RegisteredDevice?
    @State private var newName = ""
    @State private var removing: RegisteredDevice?

    private var unregisteredSessions: [AuthSession] {
        account.sessions.filter { !$0.isCurrent && $0.deviceId == nil && $0.status == .active }
    }

    var body: some View {
        Group {
            if !account.isSignedIn {
                thisDeviceSignedOut
                SignInPrompt(
                    account: account,
                    reason: "Sign in to list this \(account.device.platform.title) on your account and to see your other devices. Registering a device is always your choice.",
                    showProfile: showProfile
                )
            } else if !account.hasLoaded {
                WorkspaceCard {
                    SettingsEmpty(
                        symbol: "laptopcomputer.and.iphone", title: "Your devices will show here",
                        detail: account.isOffline
                            ? "They appear when the account service can be reached."
                            : "Fetching them from your account."
                    )
                }
            } else {
                thisDevice
                otherDevices
                if !unregisteredSessions.isEmpty { otherSignIns }
            }
        }
        .onAppear {
            if name.isEmpty { name = account.device.name }
        }
        .alert("Rename Device", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let device = renaming {
                    Task { await account.rename(device, to: newName) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The name is only used in your list of devices.")
        }
        .confirmationDialog(
            "Remove \(removing?.name ?? "this device") from your account?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { device in
            Button("Remove Device", role: .destructive) {
                Task { await account.remove(device) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { device in
            Text(device.isCurrent
                ? "This \(device.platform.title) is signed out and taken off your list. Its projects and plotter settings stay as they are, and so does your purchase. You can register it again."
                : "It is signed out and taken off your list. Nothing stored on it is deleted, and your purchase is not affected.")
        }
    }

    /// What registering would say about this device, on show before anyone signs in.
    private var thisDeviceSignedOut: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 11) {
                InspectorHeader(eyebrow: "THIS \(account.device.platform.title.uppercased())", title: account.device.name)
                facts(of: account.device)
                SettingsNote("Nothing here has been sent. Penlift does not read serial numbers or hardware addresses.")
            }
        }
    }

    @ViewBuilder
    private var thisDevice: some View {
        let platform = account.device.platform.title
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                if let device = account.thisDevice {
                    InspectorHeader(eyebrow: "THIS \(platform.uppercased())", title: device.name)
                    DeviceRow(device: device, showsName: false)
                    WrappingRow(spacing: 9) {
                        if account.capabilities.renamesDevices {
                            Button("Rename…") { startRenaming(device) }
                                .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 32))
                        }
                        Button("Remove from Account…") { removing = device }
                            .buttonStyle(WorkspaceButtonStyle(kind: .destructive, height: 32))
                    }
                    .disabled(account.busy != nil)
                } else if !account.capabilities.registersDevicesByHand {
                    InspectorHeader(eyebrow: "THIS \(platform.uppercased())", title: account.device.name)
                    SettingsNote("This \(platform) is listed on your account when it signs in. Sign out and in again if it is missing here.")
                } else {
                    InspectorHeader(eyebrow: "THIS \(platform.uppercased())", title: "Not on your account")
                    SettingsNote("Register this \(platform) to list it here under a name you choose. Penlift sends the name and what is shown below, with an identifier the app made for itself. It does not read serial numbers or hardware addresses.")
                    facts(of: account.device)
                    SettingsField(label: "Name", text: $name)
                    Button("Register This \(platform)") {
                        Task { await account.registerThisDevice(named: name) }
                    }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || account.busy != nil)
                }
            }
        }
    }

    private var otherDevices: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                InspectorHeader(eyebrow: "OTHER DEVICES", title: "Registered to your account")
                if account.otherDevices.isEmpty {
                    SettingsEmpty(
                        symbol: "laptopcomputer.and.iphone", title: "No other devices",
                        detail: account.capabilities.registersDevicesByHand
                            ? "Sign in to Penlift on another Mac, iPad or iPhone and register it there to see it here."
                            : "Sign in to Penlift on another Mac, iPad or iPhone to see it here."
                    )
                } else {
                    ForEach(account.otherDevices) { device in
                        VStack(alignment: .leading, spacing: 10) {
                            DeviceRow(device: device, showsName: true)
                            WrappingRow(spacing: 9) {
                                if account.capabilities.renamesDevices {
                                    Button("Rename…") { startRenaming(device) }
                                        .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 30, fontSize: 12))
                                }
                                if account.capabilities.signsDevicesOut, device.sessionStatus == .active {
                                    Button("Sign Out") {
                                        Task { await account.signOutRemotely(device) }
                                    }
                                    .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 30, fontSize: 12))
                                    .help("End \(device.name)’s sign-in from here. Nothing stored on it is deleted.")
                                    .accessibilityLabel("Sign out \(device.name)")
                                }
                                Button("Remove…") { removing = device }
                                    .buttonStyle(WorkspaceButtonStyle(kind: .destructive, height: 30, fontSize: 12))
                                    .accessibilityLabel("Remove \(device.name)")
                            }
                            .disabled(account.busy != nil)
                        }
                        if device.id != account.otherDevices.last?.id { SettingsDivider() }
                    }
                }
                if account.hasOtherSessions {
                    SettingsDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        Button("Sign Out of Other Devices") {
                            Task { await account.signOutOtherDevices() }
                        }
                        .buttonStyle(WorkspaceButtonStyle(kind: .secondary))
                        .disabled(account.busy != nil)
                        SettingsNote("Ends every sign-in except this one. Devices stay on your list, and nothing stored on them is deleted.")
                    }
                }
            }
        }
    }

    /// Copies of the app that are signed in without having been registered.
    private var otherSignIns: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                InspectorHeader(eyebrow: "SIGNED IN, NOT REGISTERED", title: "Other sign-ins")
                SettingsNote("These copies of Penlift are signed in to your account but were not put on your device list.")
                ForEach(unregisteredSessions) { session in
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text([session.platform?.title ?? "A device", session.appVersion.map { "Penlift \($0)" }]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(WS.font(13, .semibold))
                                .foregroundColor(WS.ink)
                            Text("Signed in \(SettingsText.day(session.createdAt)) · last active \(SettingsText.moment(session.lastUsedAt))")
                                .font(WS.font(11))
                                .foregroundColor(WS.steel)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        Spacer(minLength: 8)
                        Button("Sign Out") {
                            Task { await account.end(session) }
                        }
                        .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 30, fontSize: 12))
                        .disabled(account.busy != nil)
                    }
                }
            }
        }
    }

    private func facts(of device: DeviceDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            InfoRowView(label: "Kind", value: [device.platform.title, device.model].compactMap { $0 }.joined(separator: " · "))
            InfoRowView(label: "System", value: device.osVersion)
            InfoRowView(label: "Penlift", value: device.appVersion)
        }
    }

    private func startRenaming(_ device: RegisteredDevice) {
        newName = device.name
        renaming = device
    }
}

/// One registered device: what it is, when it joined, and whether it is signed in.
private struct DeviceRow: View {
    let device: RegisteredDevice
    let showsName: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: device.platform.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(WS.accent)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 8).fill(Tone.info.background))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                WrappingRow(spacing: 8) {
                    if showsName {
                        Text(device.name)
                            .font(WS.font(14, .semibold))
                            .foregroundColor(WS.ink)
                            .lineLimit(1)
                    }
                    if device.isCurrent {
                        BadgeView(badge: Badge("This device", .info))
                    }
                    BadgeView(badge: device.sessionStatus.badge)
                }
                InfoRowView(label: "Kind", value: [device.platform.title, device.model].compactMap { $0 }.joined(separator: " · "))
                if !device.osVersion.isEmpty {
                    InfoRowView(label: "System", value: device.osVersion)
                }
                InfoRowView(label: "Penlift", value: device.appVersion)
                InfoRowView(label: "Registered", value: SettingsText.day(device.registeredAt))
                InfoRowView(
                    label: "Last signed in",
                    value: device.lastAuthenticatedAt.map(SettingsText.moment) ?? "Not since it was registered"
                )
            }
        }
    }
}

extension DeviceSessionStatus {
    var badge: Badge {
        switch self {
        case .active: return Badge("Signed in", .ok)
        case .signedOut: return Badge("Signed out", .neutral)
        case .revoked: return Badge("Signed out remotely", .warning)
        case .expired: return Badge("Sign-in ran out", .neutral)
        }
    }
}

// MARK: My Plotters

struct PlottersPane: View {
    @ObservedObject var account: AccountModel
    let machine: MachineProfile
    let showProfile: () -> Void

    @State private var nickname = ""
    @State private var renaming: PlotterProfileRecord?
    @State private var newName = ""
    @State private var removing: PlotterProfileRecord?

    private var draft: PlotterDraft {
        PlotterDraft.describing(machine, nickname: nickname)
    }

    private var alreadyAdded: Bool {
        account.plotters.contains { $0.model == draft.model && $0.nickname == draft.nickname }
    }

    var body: some View {
        Group {
            local
            if !account.isSignedIn {
                SignInPrompt(
                    account: account,
                    reason: "Sign in to keep a list of your plotters on your account. Plotting never needs it.",
                    showProfile: showProfile
                )
            } else if !account.hasLoaded {
                WorkspaceCard {
                    SettingsEmpty(
                        symbol: "scribble.variable", title: "Your plotters will show here",
                        detail: account.isOffline
                            ? "They appear when the account service can be reached."
                            : "Fetching them from your account."
                    )
                }
            } else {
                onAccount
            }
        }
        .onAppear {
            if nickname.isEmpty { nickname = machine.name }
        }
        .alert("Rename Plotter", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Nickname", text: $newName)
            Button("Rename") {
                if let plotter = renaming {
                    Task { await account.rename(plotter, to: newName) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Remove \(removing?.nickname ?? "this plotter") from your account?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { plotter in
            Button("Remove Plotter", role: .destructive) {
                Task { await account.remove(plotter) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It comes off your account’s list. The plotter set up on your devices, and its calibration, are not touched.")
        }
    }

    /// The plotter this device is set up for. It works the same signed in or out.
    private var local: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 11) {
                InspectorHeader(eyebrow: "SET UP ON THIS \(account.device.platform.title.uppercased())", title: machine.name)
                InfoRowView(label: "Drawing area", value: PlotterText.area(draft.travelXMm, draft.travelYMm))
                InfoRowView(label: "Pen lift", value: PlotterText.penLift(draft.penLift))
                InfoRowView(label: "Firmware", value: draft.controller ?? "Not read yet")
                SettingsNote("How Penlift reaches this plotter, and its calibration, are kept on this \(account.device.platform.title) and are never sent to your account.")
                if account.isSignedIn, account.hasLoaded {
                    SettingsDivider()
                    SettingsField(label: "Nickname", text: $nickname)
                    Button(alreadyAdded ? "On Your Account" : "Add to My Account") {
                        Task { await account.addPlotter(machine, nickname: nickname) }
                    }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                    .disabled(alreadyAdded || account.busy != nil)
                    SettingsNote("Adding it sends the nickname, the model’s name and the three lines above. Nothing else.")
                }
            }
        }
    }

    private var onAccount: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                InspectorHeader(eyebrow: "ON YOUR ACCOUNT", title: "Your plotters")
                if account.plotters.isEmpty {
                    SettingsEmpty(
                        symbol: "scribble.variable", title: "No plotters yet",
                        detail: "Add the plotter set up on this \(account.device.platform.title) to start your list."
                    )
                } else {
                    ForEach(account.plotters) { plotter in
                        VStack(alignment: .leading, spacing: 8) {
                            WrappingRow(spacing: 8) {
                                Text(plotter.nickname)
                                    .font(WS.font(14, .semibold))
                                    .foregroundColor(WS.ink)
                                    .lineLimit(1)
                                BadgeView(badge: plotter.compatibility.status.badge)
                            }
                            InfoRowView(label: "Model", value: plotter.model)
                            InfoRowView(label: "Drawing area", value: PlotterText.area(plotter.travelXMm, plotter.travelYMm))
                            InfoRowView(label: "Pen lift", value: PlotterText.penLift(plotter.penLift))
                            if let controller = plotter.controller {
                                InfoRowView(label: "Firmware", value: controller)
                            }
                            InfoRowView(label: "Added", value: SettingsText.day(plotter.addedAt))
                            if let note = plotter.compatibility.note {
                                SettingsNote(note)
                            }
                            WrappingRow(spacing: 9) {
                                Button("Rename…") {
                                    newName = plotter.nickname
                                    renaming = plotter
                                }
                                .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 30, fontSize: 12))
                                .accessibilityLabel("Rename \(plotter.nickname)")
                                Button("Remove…") { removing = plotter }
                                    .buttonStyle(WorkspaceButtonStyle(kind: .destructive, height: 30, fontSize: 12))
                                    .accessibilityLabel("Remove \(plotter.nickname)")
                            }
                            .disabled(account.busy != nil)
                        }
                        if plotter.id != account.plotters.last?.id { SettingsDivider() }
                    }
                }
            }
        }
    }
}

enum PlotterText {
    static func area(_ x: Double, _ y: Double) -> String {
        "\(NumberField.format(x, decimals: 0)) × \(NumberField.format(y, decimals: 0)) mm"
    }

    static func penLift(_ kind: String) -> String {
        kind == "servo" ? "Servo" : "Motor"
    }
}

extension PlotterCompatibilityStatus {
    var badge: Badge {
        switch self {
        case .supported: return Badge("Works with Penlift", .ok)
        case .unverified: return Badge("Not checked with Penlift", .neutral)
        case .unsupported: return Badge("Not supported", .warning)
        }
    }
}

// MARK: Purchase Information

struct PurchasePane: View {
    @ObservedObject var account: AccountModel
    let showProfile: () -> Void

    private var linked: Bool {
        account.entitlements.contains { $0.status == .verified }
    }

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 11) {
                InspectorHeader(eyebrow: "THIS COPY OF PENLIFT", title: account.purchase.title)
                SettingsNote(account.purchase.detail)
                if case .verified(let purchased, let firstVersion, let environment) = account.purchase {
                    InfoRowView(label: "First got", value: SettingsText.day(purchased))
                    InfoRowView(label: "First version", value: firstVersion)
                    if environment != "Production" {
                        InfoRowView(label: "Kind", value: environment)
                    }
                }
                InfoRowView(label: "Version on this \(account.device.platform.title)", value: account.device.appVersion)
                Button("Check Again") {
                    Task { await account.checkPurchase(asking: true) }
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .secondary))
                .disabled(account.purchase == .checking)
                SettingsNote("The App Store ties your purchase to your Apple ID, not to a Penlift account. Signing out, removing a device or deleting your account never takes it away.")
            }
        }

        if !account.isSignedIn {
            SignInPrompt(
                account: account,
                reason: "Sign in to link this purchase to your Penlift account. Penlift never needs that to run.",
                showProfile: showProfile
            )
        } else if account.hasLoaded {
            WorkspaceCard {
                VStack(alignment: .leading, spacing: 12) {
                    InspectorHeader(eyebrow: "ON YOUR ACCOUNT", title: "Linked purchases")
                    if account.entitlements.isEmpty {
                        SettingsEmpty(
                            symbol: "bag", title: "No purchase linked",
                            detail: "Linking shows on your account that you own Penlift. It changes nothing about how the app works."
                        )
                    } else {
                        ForEach(account.entitlements) { entitlement in
                            VStack(alignment: .leading, spacing: 8) {
                                WrappingRow(spacing: 8) {
                                    Text(productName(entitlement.productId))
                                        .font(WS.font(14, .semibold))
                                        .foregroundColor(WS.ink)
                                    BadgeView(badge: entitlement.status.badge)
                                }
                                InfoRowView(label: "Bought from", value: entitlement.source == "app_store" ? "App Store" : entitlement.source)
                                if let date = entitlement.originalPurchaseDate {
                                    InfoRowView(label: "First got", value: SettingsText.day(date))
                                }
                                if let date = entitlement.verifiedAt {
                                    InfoRowView(label: "Checked with Apple", value: SettingsText.day(date))
                                }
                            }
                        }
                    }
                    if account.capabilities.linksPurchase, account.canLinkPurchase, !linked {
                        Button("Link This Purchase to My Account") {
                            Task { await account.linkPurchase() }
                        }
                        .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                        .disabled(account.busy != nil)
                        SettingsNote("This sends Apple’s signed record of the purchase to the account service, which checks it with Apple. It holds no payment details.")
                    }
                }
            }
        }
    }

    private func productName(_ id: String) -> String {
        account.customer?.products.first { $0.productId == id }?.productName ?? id.capitalizedFirst
    }
}

extension EntitlementStatus {
    var badge: Badge {
        switch self {
        case .verified: return Badge("Verified", .ok)
        case .pending: return Badge("Being checked", .neutral)
        case .rejected: return Badge("Not confirmed", .warning)
        }
    }
}

// MARK: Privacy & Security

struct PrivacyPane: View {
    @ObservedObject var account: AccountModel
    let showProfile: () -> Void

    @State private var confirmsDeletion = false
    @State private var deletionPassword = ""

    var body: some View {
        Group {
            whatIsSent
            if let customer = account.customer {
                if account.capabilities.consents {
                    communication(customer.profile.communication)
                }
                if !agreements.isEmpty { agreed }
                if !account.events.isEmpty { activity }
                if account.capabilities.exportsData || account.capabilities.deletesAccount {
                    yourData
                } else {
                    yourDataByAsking
                }
            } else {
                SignInPrompt(
                    account: account,
                    reason: "Sign in to choose what Penlift may write to you about, to see your account’s recent activity, and to export or delete your data.",
                    showProfile: showProfile
                )
            }
        }
        .alert("Delete your Penlift account?", isPresented: $confirmsDeletion) {
            Button("Delete Account", role: .destructive) {
                Task { await account.deleteAccount() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your profile, device list, plotter list, linked purchase record and every sign-in are deleted from the account service now, and cannot be brought back. Projects and plotter settings on your devices stay, and so does your App Store purchase.")
        }
    }

    private var whatIsSent: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                InspectorHeader(
                    eyebrow: "WHAT LEAVES THIS \(account.device.platform.title.uppercased())",
                    title: account.isSignedIn ? "Only your account details" : "Nothing, until you sign in"
                )
                fact("person.crop.circle", "When you sign in",
                     account.capabilities.signInMethod == .password
                        ? "Your email address and password, this device’s name and kind, and the app’s version."
                        : "Your email address or Apple sign-in, the kind of device, and the app’s version.")
                fact("hand.tap", "When you choose",
                     account.capabilities.penliftAI
                        ? "What you type for a drawing, or the words you ask to have summarised, when you use Penlift’s AI. They are passed to Anthropic and not kept."
                        : "Profile details you type, devices you register, plotters you add, and Apple’s purchase record if you link it.")
                fact("lock", "Never",
                     "Your artwork and projects, how Penlift reaches your plotter, its calibration, and your Claude API key.")
                fact("eye.slash", "No tracking",
                     "Penlift has no analytics and no advertising. It contacts the account service only while Settings is open or when you ask it to.")
                WrappingRow(spacing: 18) {
                    Link("Privacy Policy", destination: AccountConfiguration.privacyURL)
                        .buttonStyle(SettingsLinkStyle())
                    Link("Terms", destination: AccountConfiguration.termsURL)
                        .buttonStyle(SettingsLinkStyle())
                }
            }
        }
    }

    private func fact(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(WS.accent)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(Tone.info.background))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(WS.font(13, .semibold))
                    .foregroundColor(WS.ink)
                Text(detail)
                    .font(WS.font(12))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func communication(_ preferences: CommunicationPreferences) -> some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                InspectorHeader(eyebrow: "COMMUNICATION", title: "What Penlift may email you about")
                choice("Product updates", "New versions and what changed.", preferences.productUpdates) { value in
                    var changed = preferences
                    changed.productUpdates = value
                    return changed
                }
                choice("Tips and tutorials", "Ways to get more from your plotter.", preferences.tipsAndTutorials) { value in
                    var changed = preferences
                    changed.tipsAndTutorials = value
                    return changed
                }
                choice("Offers", "Occasional offers on Penlift products.", preferences.offers) { value in
                    var changed = preferences
                    changed.offers = value
                    return changed
                }
                SettingsNote("All three are off until you switch them on. Sign-in codes and messages about your account’s security are sent regardless.")
            }
        }
    }

    private func choice(
        _ title: String, _ detail: String, _ isOn: Bool,
        _ change: @escaping (Bool) -> CommunicationPreferences
    ) -> some View {
        Toggle(isOn: Binding(
            get: { isOn },
            set: { value in
                let changed = change(value)
                Task { await account.setCommunication(changed) }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(WS.font(13, .medium))
                    .foregroundColor(WS.ink)
                Text(detail)
                    .font(WS.font(11))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(WS.accent)
        .disabled(account.busy != nil)
    }

    /// The latest record of each text the customer accepted.
    private var agreements: [ConsentRecord] {
        ["terms_of_service", "privacy_policy"].compactMap { kind in
            account.consents.filter { $0.kind == kind && $0.granted }.max { $0.recordedAt < $1.recordedAt }
        }
    }

    private var agreed: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 11) {
                InspectorHeader(eyebrow: "AGREEMENTS", title: "What you have accepted")
                ForEach(agreements) { record in
                    InfoRowView(
                        label: record.kind == "terms_of_service" ? "Terms" : "Privacy Policy",
                        value: [record.policyVersion.map { "Version \($0)" }, SettingsText.day(record.recordedAt)]
                            .compactMap { $0 }.joined(separator: " · ")
                    )
                }
            }
        }
    }

    private var activity: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 11) {
                InspectorHeader(eyebrow: "SECURITY", title: "Recent activity")
                ForEach(account.events.prefix(8)) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.title)
                                .font(WS.font(12, .medium))
                                .foregroundColor(WS.ink)
                            if let detail = event.detail {
                                Text(detail)
                                    .font(WS.font(11))
                                    .foregroundColor(WS.steel)
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 8)
                        Text(SettingsText.moment(event.occurredAt))
                            .font(WS.font(11))
                            .foregroundColor(WS.steel)
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
                SettingsNote("If something here was not you, open My Devices and sign out of other devices.")
            }
        }
    }

    /// For a service that cannot yet export or delete from the app.
    private var yourDataByAsking: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                InspectorHeader(eyebrow: "YOUR DATA", title: "A copy, or deletion")
                SettingsNote("To get a copy of what your account holds, or to have the account deleted, write to us. Your projects and plotter settings are on your devices, not in the account.")
                Link("Contact Support", destination: AccountConfiguration.supportURL)
                    .buttonStyle(SettingsLinkStyle())
            }
        }
    }

    private var yourData: some View {
        let abilities = account.capabilities
        return WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                InspectorHeader(
                    eyebrow: "YOUR DATA",
                    title: abilities.exportsData && abilities.deletesAccount ? "Export or delete"
                        : abilities.exportsData ? "Export" : "Delete your account"
                )
                if abilities.exportsData {
                    SettingsNote(abilities.deletesAccount
                        ? "Export saves everything the account service holds about you as one file. Deleting removes it all, for good."
                        : "Export saves everything the account service holds about you as one file.")
                } else {
                    SettingsNote("Deleting removes your account and everything the account service holds about you, for good. For a copy of what it holds, write to us.")
                }
                if account.isConfirmingDeletion {
                    confirmDeletion
                } else {
                    WrappingRow(spacing: 9) {
                        if abilities.exportsData {
                            Button("Export My Data…", action: export)
                                .buttonStyle(WorkspaceButtonStyle(kind: .secondary))
                        } else {
                            Link("Contact Support", destination: AccountConfiguration.supportURL)
                                .buttonStyle(SettingsLinkStyle())
                        }
                        if abilities.deletesAccount {
                            Button("Delete Account…") {
                                if abilities.deletionAsksForPassword {
                                    deletionPassword = ""
                                    account.failure = nil
                                    account.isConfirmingDeletion = true
                                } else {
                                    confirmsDeletion = true
                                }
                            }
                            .buttonStyle(WorkspaceButtonStyle(kind: .destructive))
                        }
                    }
                    .disabled(account.busy != nil)
                }
            }
        }
    }

    /// For a service that asks for the password again: the password is the confirmation.
    private var confirmDeletion: some View {
        VStack(alignment: .leading, spacing: 12) {
            CalloutView(callout: Callout(
                .warning, "This cannot be undone",
                "Your account, every sign-in, your device list and your purchase record are deleted from the account service now. Projects and plotter settings on your devices stay, and so does your App Store purchase."
            ))
            VStack(alignment: .leading, spacing: 4) {
                Text("Password")
                    .font(WS.font(11, .medium))
                    .foregroundColor(WS.steel)
                SecureField("", text: $deletionPassword)
                    .textFieldStyle(.roundedBorder)
                    .font(WS.font(13))
                    .passwordEntry(new: false)
                    .accessibilityLabel("Password")
                    .onSubmit(delete)
            }
            WrappingRow(spacing: 9) {
                Button("Delete Account", action: delete)
                    .buttonStyle(WorkspaceButtonStyle(kind: .destructive))
                    .disabled(account.busy != nil || deletionPassword.isEmpty)
                Button("Cancel") {
                    deletionPassword = ""
                    account.failure = nil
                    account.isConfirmingDeletion = false
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .secondary))
                .disabled(account.busy != nil)
            }
        }
    }

    private func delete() {
        guard !deletionPassword.isEmpty, account.busy == nil else { return }
        let typed = deletionPassword
        Task {
            if await account.deleteAccount(password: typed) { deletionPassword = "" }
        }
    }

    private func export() {
        Task {
            guard let document = await account.exportData() else { return }
            FileDialogs.save(
                name: "Penlift account data.json",
                types: [.json],
                contents: { document },
                failed: { _ in account.failure = "The file could not be saved there." },
                saved: { url in account.notice = "Saved as \(url.lastPathComponent)." }
            )
        }
    }
}
