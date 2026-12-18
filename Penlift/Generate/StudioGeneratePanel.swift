import CNCCore
import SwiftUI

/// Describe a drawing and Claude draws it in pen lines for this paper and these pens.
struct StudioGeneratePanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        GeneratePanelBody(session: model.generate, account: model.account)
    }
}

private struct GeneratePanelBody: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: GenerateSession
    @ObservedObject var account: AccountModel
    @State private var keyText = ""
    /// The key field is hidden until someone asks to pay with a key of their own.
    @State private var showsOwnKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch session.state {
            case .needsKey:
                keyForm
            case .idle:
                ideaForm(failure: nil)
            case .failed(let message):
                ideaForm(failure: message)
            case .working(let characters):
                working(characters)
            case .result(let design):
                result(design)
            }
        }
        .onAppear { session.checkKey() }
        // Signing in to Penlift, or out of it, changes whether a key is needed.
        .onChange(of: account.isSignedIn) { _ in session.checkKey() }
        .task(id: account.isSignedIn) { await account.refreshAIAllowance() }
    }

    // MARK: - Key

    @ViewBuilder
    private var keyForm: some View {
        PanelHeading(
            title: "Draw with Claude",
            detail: "Describe a drawing and Claude draws it in pen lines, for the paper and pens set up here."
        )
        if let notice = session.notice {
            CalloutView(callout: Callout(.warning, "Not connected yet", notice))
        }
        if account.isAvailable, account.capabilities.penliftAI {
            // The way in that needs nothing from Anthropic: Penlift pays for the drawing.
            small("Sign in to your Penlift account to draw. There is no key to make, and each account gets a few drawings a day.")
            SignInCard(account: account, narrow: true)
            AccountBanners(account: account)
        } else {
            CalloutView(callout: Callout(
                .info, "Sign-in is on its way",
                "Drawing will work by signing in to a Penlift account. That is not switched on in this copy of Penlift yet."
            ))
        }
        // Paying with a key of one's own is for those who ask for it.
        Button {
            showsOwnKey.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: ownKeyShown ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Use my own Anthropic API key")
            }
        }
        .buttonStyle(SettingsLinkStyle())
        .accessibilityValue(ownKeyShown ? "Shown" : "Hidden")
        if ownKeyShown {
            ownKey
        }
    }

    /// Open when asked for, and whenever there is something to say about a key in use.
    private var ownKeyShown: Bool {
        showsOwnKey || session.notice != nil || session.isSigningIn
    }

    @ViewBuilder
    private var ownKey: some View {
        if session.canSignIn {
            signInChoice
            HStack(spacing: 8) {
                Rectangle().fill(WS.mist).frame(height: 1)
                Text("or")
                    .font(WS.font(10, .medium))
                    .foregroundColor(WS.steel)
                Rectangle().fill(WS.mist).frame(height: 1)
            }
            .accessibilityHidden(true)
        }
        VStack(alignment: .leading, spacing: 4) {
            label(session.canSignIn ? "Use an API key" : "Anthropic API key")
            SecureField("sk-ant-…", text: $keyText)
                .textFieldStyle(.roundedBorder)
                .font(WS.font(12))
                .onSubmit(saveKey)
                .accessibilityLabel("Anthropic API key")
                .disabled(session.isSigningIn)
        }
        Button("Save key", action: saveKey)
            .buttonStyle(WorkspaceButtonStyle(kind: signInLeads ? .secondary : .primary, height: 34, expands: true))
            .disabled(keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.isSigningIn)
        small("The key is kept in this device’s keychain and sent only to Anthropic.")
        if let keys = URL(string: "https://platform.claude.com/keys/api-keys") {
            Link("Get a key in the Claude Console", destination: keys)
                .font(WS.font(11, .medium))
        }
        small(
            "With your own key, each drawing is charged to your Claude Console account’s API credit. "
                + "A claude.ai chat plan does not pay for it by itself; some plans include API credit you can claim."
        )
        if let credit = URL(string: "https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers") {
            Link("API credit for Claude plans", destination: credit)
                .font(WS.font(11, .medium))
        }
    }

    /// The sign-in is the first choice wherever its tool is installed.
    private var signInLeads: Bool {
        session.canSignIn && session.hasSignInTool != false
    }

    @ViewBuilder
    private var signInChoice: some View {
        if session.isSigningIn {
            ProgressView()
                .progressViewStyle(.linear)
                .accessibilityLabel("Waiting for the sign-in")
            small("Approve the sign-in in the browser tab that opened. This waits up to five minutes.")
            Button("Cancel sign-in") { session.cancelSignIn() }
                .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
        } else if session.hasSignInTool == false {
            label("Sign in with Claude")
            small("Signing in uses Anthropic’s ant tool, which is not on this Mac yet. Install it in Terminal:")
            // No accessibilityLabel here. On macOS 27.2 a selectable Text with its own
            // label, inside a ScrollView, answers an assistive app by asking itself for
            // that label without end, and the app dies of a stack overflow. VoiceOver
            // reads the command itself, straight after the sentence above.
            Text(ClaudeAccounts.installCommand)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(WS.ink)
                .textSelection(.enabled)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(WS.mist, lineWidth: 1))
            Button("Check again") { session.lookForSignInTool() }
                .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
        } else {
            Button("Sign in with Claude") { session.signIn() }
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 36, expands: true))
                .help("Opens your browser to sign in to the Claude Console")
            small("Opens your browser to sign in to the Claude Console. There is no key to copy.")
        }
    }

    private func saveKey() {
        session.saveKey(keyText)
        if session.state != .needsKey { keyText = "" }
    }

    // MARK: - Idea

    @ViewBuilder
    private func ideaForm(failure: String?) -> some View {
        PanelHeading(
            title: "Draw with Claude",
            detail: "Say what to draw. It comes back as pen lines for this paper and these pens."
        )
        if session.usesPenlift, let line = account.aiAllowanceLine {
            small(line)
        }
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(GenerateStyle.allCases) { style in
                styleButton(style)
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            label("What to draw")
            TextEditor(text: $session.idea)
                .font(.system(size: WS.touch ? 16 : 13))
                .frame(height: 64)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WS.mist, lineWidth: 1))
                .overlay(alignment: .topLeading) {
                    if session.idea.isEmpty {
                        Text(session.style.exampleIdea)
                            .font(.system(size: WS.touch ? 16 : 13))
                            .foregroundColor(WS.steel.opacity(0.7))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("What to draw")
        }
        drawnFor
        if let failure {
            CalloutView(callout: Callout(.danger, "No drawing this time", failure))
        }
        Button("Generate") { session.generate(on: model.page) }
            .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 36, expands: true))
            .disabled(!session.canGenerate)
            .help("Sends the idea, the paper size and the pen list to Anthropic")
        HStack(spacing: 6) {
            if session.usesAccount {
                small("Signed in with Claude. Charged to that account.")
                Spacer(minLength: 4)
                Button("Use a key instead") { session.leaveAccount() }
                    .buttonStyle(.plain)
                    .font(WS.font(11, .medium))
                    .foregroundColor(WS.accent)
                    .help("Stops using the sign-in here. It stays signed in on this Mac.")
            } else {
                small("Charged to your Anthropic key.")
                Spacer(minLength: 4)
                Button("Remove key") { session.removeKey() }
                    .buttonStyle(.plain)
                    .font(WS.font(11, .medium))
                    .foregroundColor(WS.accent)
                    .help("Deletes the key from the keychain")
            }
        }
    }

    private func styleButton(_ style: GenerateStyle) -> some View {
        let selected = style == session.style
        return Button {
            session.style = style
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(style.title)
                    .font(WS.font(12, .semibold))
                    .foregroundColor(selected ? WS.accent : WS.ink)
                Text(style.summary)
                    .font(WS.font(10))
                    .foregroundColor(WS.steel)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: WS.touch ? 58 : 52, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color(hex: 0xEBEFFF) : Color.white))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? WS.accent : WS.mist, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The paper and pens the drawing will be made for, with what each pen is given to do.
    private var drawnFor: some View {
        let made = DesignStudio.generateRequest(idea: "", style: session.style, on: model.page)
        let layers = model.page.penLayers
        return VStack(alignment: .leading, spacing: 6) {
            label("Drawn for")
            Text(String(
                format: "%@ · %.0f × %.0f mm inside the margin",
                model.page.format.name, made.request.widthMm, made.request.heightMm
            ))
            .font(WS.font(11))
            .foregroundColor(WS.ink)
            ForEach(Array(zip(layers, made.request.pens)), id: \.0.id) { layer, pen in
                HStack(alignment: .top, spacing: 8) {
                    PenSample(pen: layer.pen)
                        .padding(.top, 5)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(layer.pen.summary)
                            .font(WS.font(11, .medium))
                            .foregroundColor(WS.ink)
                        Text(GeneratePrompt.role(of: pen, among: made.request.pens))
                            .font(WS.font(10))
                            .foregroundColor(WS.steel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            small("Pens are added and changed in Prepare, under Pen settings.")
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(hex: 0xEEF1F8)))
    }

    // MARK: - Working

    @ViewBuilder
    private func working(_ characters: Int) -> some View {
        PanelHeading(
            title: characters == 0 ? "Thinking it through" : "Drawing",
            detail: characters == 0
                ? "Claude is working out the drawing before it starts. This can take a few minutes."
                : "The lines appear on the paper as they arrive."
        )
        ProgressView()
            .progressViewStyle(.linear)
            .accessibilityLabel("Generating the drawing")
        if characters > 0 {
            small("\(characters.formatted()) characters of drawing so far")
        } else if let thought = session.thought {
            // What Claude is thinking about, so a long wait is plainly not a stall.
            Text(thought)
                .font(WS.font(11))
                .italic()
                .foregroundColor(WS.ink)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let since = session.workingSince {
            TimelineView(.periodic(from: since, by: 1)) { moment in
                small("Waiting \(GenerateWait.elapsed(Int(moment.date.timeIntervalSince(since))))")
            }
        }
        Button("Cancel") { session.cancel() }
            .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
    }

    // MARK: - Result

    @ViewBuilder
    private func result(_ design: GeneratedDesign) -> some View {
        PanelHeading(
            title: "Your drawing",
            detail: "Shown on the paper in each pen’s colour. Place it to move, resize and plot it."
        )
        if let notice = session.notice {
            CalloutView(callout: Callout(.warning, "The drawing was not changed", notice))
        }
        if !design.isComplete {
            CalloutView(callout: Callout(
                .warning,
                "The drawing was cut short",
                "It ran out of room before it was finished. What was drawn is shown. Ask for less detail to get all of it."
            ))
        }
        facts(design)
        Button("Place on page") { model.studioPlaceGenerated() }
            .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 36, expands: true))
            .help("Adds the drawing to the page, one item for each pen")
        VStack(alignment: .leading, spacing: 4) {
            label("Change it")
            TextField("Add dimension lines", text: $session.change)
                .textFieldStyle(.roundedBorder)
                .font(WS.font(12))
                .onSubmit { session.refine() }
                .accessibilityLabel("Change to make")
            Button("Redraw with this change") { session.refine() }
                .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
                .disabled(!session.canRefine)
        }
        HStack(spacing: 6) {
            Button("Try again") { session.regenerate() }
                .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, horizontalPadding: 8, expands: true))
                .help("Draws the same idea again from the start")
            Button("New idea") { session.startOver() }
                .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, horizontalPadding: 8, expands: true))
        }
        small("Each redraw is charged to your Claude Console account.")
    }

    private func facts(_ design: GeneratedDesign) -> some View {
        let scale = DesignStudio.generatedFit(design, on: model.page).scale
        let layers = model.page.penLayers
        let labels = design.layers.indices.map { index -> String in
            let id = index < session.layerIDs.count ? session.layerIDs[index] : nil
            return (layers.first { $0.id == id } ?? layers.first)?.pen.summary ?? "Pen \(index + 1)"
        }
        let metrics = PathOptimizer.metrics(
            for: design.plotJob(penLabels: labels),
            drawFeed: layers.map(\.pen.drawFeed).min() ?? model.machine.drawFeed,
            travelFeed: model.machine.jogFeed
        )
        let changes = design.pensUsed - 1
        return VStack(spacing: 0) {
            InfoRowView(label: "Line length", value: String(format: "%.1f m", design.drawnLengthMm * scale / 1000))
            InfoRowView(label: "Plot time", value: metrics.etaLabel)
            InfoRowView(
                label: "Pens",
                value: changes <= 0 ? "1" : "\(design.pensUsed), \(changes) pen change\(changes == 1 ? "" : "s")"
            )
            InfoRowView(label: "Pen strokes", value: design.strokeCount.formatted())
        }
    }

    // MARK: - Pieces

    private func label(_ text: String) -> some View {
        Text(text)
            .font(WS.font(11, .medium))
            .foregroundColor(WS.steel)
    }

    private func small(_ text: String) -> some View {
        Text(text)
            .font(WS.font(10))
            .foregroundColor(WS.steel)
            .fixedSize(horizontal: false, vertical: true)
    }
}
