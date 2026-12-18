import CNCCore
import SwiftUI
import UniformTypeIdentifiers

/// Words in, handwriting out: paste text, a link or a PDF, and the pen writes the
/// words or a summary of them.
struct StudioWritePanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        WritePanelBody(session: model.write)
    }
}

private struct WritePanelBody: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: WriteSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch session.stage {
            case .compose:
                compose
            case .reading:
                waiting(
                    title: "Opening it",
                    detail: session.source == .pdf ? "Reading the words of the PDF." : "Reading the words of the page.",
                    label: "Reading the source"
                )
            case .summarising(let characters):
                waiting(
                    title: characters == 0 ? "Reading it through" : "Writing the summary",
                    detail: characters == 0
                        ? "Claude is reading the words before it starts. A long source can take a minute or two."
                        : "\(characters.formatted()) characters of summary so far.",
                    label: "Summarising"
                )
            case .review:
                review
            }
        }
    }

    // MARK: - Compose

    @ViewBuilder
    private var compose: some View {
        PanelHeading(
            title: "Write by hand",
            detail: "Give it words, a link or a PDF. The pen writes them out, or a summary of them."
        )
        Picker("Source", selection: $session.source) {
            ForEach(WriteSession.Source.allCases) { source in
                Text(source.title).tag(source)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Where the words come from")

        switch session.source {
        case .text:
            field("Words") {
                TextEditor(text: $session.typed)
                    .font(.system(size: WS.touch ? 16 : 13))
                    .frame(height: 120)
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WS.mist, lineWidth: 1))
                    .accessibilityLabel("Words to write")
            }
        case .link:
            field("Link to a page or a PDF") {
                TextField("https://", text: $session.link)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: WS.touch ? 16 : 13))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .accessibilityLabel("Link")
            }
        case .pdf:
            VStack(alignment: .leading, spacing: 6) {
                Button(session.file == nil ? "Choose a PDF…" : "Choose another PDF…") { choosePDF() }
                    .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
                if let file = session.file {
                    small("\(file.name) · \(file.pages) \(file.pages == 1 ? "page" : "pages") · \(wordCount(file.text).formatted()) words")
                }
            }
        }

        Toggle("Summarise first", isOn: $session.summarise)
            .font(WS.font(12, .medium))
            .foregroundColor(WS.ink)
        if session.summarise {
            HStack(spacing: 8) {
                menu("Length", selection: $session.length, options: WriteLength.allCases, title: \.title)
                menu("As", selection: $session.form, options: WriteForm.allCases, title: \.title)
            }
        }
        look

        if let notice = session.notice {
            noticeView(notice)
        }
        Button(session.summarise ? "Summarise" : "Write it out") { model.studioStartWriting() }
            .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 36, expands: true))
            .disabled(!session.canStart)
        small(privacyLine)
    }

    /// Where the words go when the button is pressed, said plainly.
    private var privacyLine: String {
        if session.summarise {
            return "The words are sent to Anthropic to be summarised, and charged to your Claude key or sign-in."
        }
        return session.source == .link
            ? "The page is opened from this device. Nothing is sent to Claude."
            : "Nothing leaves this device."
    }

    @ViewBuilder
    private func noticeView(_ notice: WriteSession.Notice) -> some View {
        CalloutView(callout: Callout(notice.kind == .problem ? .danger : .info, notice.title, notice.text))
        switch notice.kind {
        case .needsClaude:
            Button("Open Generate") { model.studioPanel = .generate }
                .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
        case .video:
            Button("Paste the transcript") { session.pasteInstead() }
                .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
        case .problem:
            EmptyView()
        }
    }

    private func choosePDF() {
        FileDialogs.open(types: [.pdf], message: "Choose a PDF to write out or summarise") { url in
            session.choose(pdf: url)
        }
    }

    // MARK: - Waiting

    @ViewBuilder
    private func waiting(title: String, detail: String, label: String) -> some View {
        PanelHeading(title: title, detail: detail)
        ProgressView()
            .progressViewStyle(.linear)
            .accessibilityLabel(label)
        if let thought = session.thought {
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

    // MARK: - Review

    @ViewBuilder
    private var review: some View {
        let laid = session.laid(on: model.page.format)
        PanelHeading(
            title: session.draftIsSummary ? "The summary" : "The words",
            detail: "Change anything you like before it goes on the sheet."
        )
        TextEditor(text: $session.draft)
            .font(.system(size: WS.touch ? 16 : 13))
            .frame(height: 170)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WS.mist, lineWidth: 1))
            .accessibilityLabel(session.draftIsSummary ? "The summary" : "The words")
        small(
            "\(wordCount(session.draft).formatted()) words · \(laid.sheets.count) "
                + "\(laid.sheets.count == 1 ? "sheet" : "sheets") of \(model.page.format.name)"
        )
        look
        if session.sourceWasCut {
            CalloutView(callout: Callout(
                .info, "Only the first part was summarised",
                "The source was too long to send whole, so this covers its beginning."
            ))
        }
        if !laid.dropped.isEmpty {
            CalloutView(callout: Callout(
                .warning, "Some characters can’t be drawn",
                "This lettering has no shape for \(laid.dropped.prefix(12).map { String($0) }.joined(separator: " ")), "
                    + "so the pen leaves them out. Other alphabets are not included yet."
            ))
        }
        if let sheet = session.sheetToPlace(on: model.page.format) {
            Button(placeTitle(sheet.number, of: sheet.of)) { model.studioPlaceWriting() }
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 36, expands: true))
            if sheet.of > 1 {
                small(
                    sheet.number == 1
                        ? "It takes \(sheet.of) sheets. Plot this one, then come back here for the next."
                        : "This replaces sheet \(sheet.number - 1) on the page. Load fresh paper before plotting it."
                )
            }
        } else if laid.sheets.isEmpty {
            small("There are no words to place.")
        } else {
            small(laid.sheets.count == 1 ? "It is on the sheet." : "All \(laid.sheets.count) sheets have been placed.")
        }
        Button("Start over") { session.startOver() }
            .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
    }

    private func placeTitle(_ number: Int, of count: Int) -> String {
        count == 1 ? "Place on the sheet" : "Place sheet \(number) of \(count)"
    }

    // MARK: - Lettering

    /// The handwriting it is written in, and how large.
    @ViewBuilder
    private var look: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                label("Handwriting")
                Menu {
                    ForEach([StrokeFont.Category.handwriting, .script, .print], id: \.self) { category in
                        Section(category.title) {
                            ForEach(StrokeFontLibrary.fonts(in: category)) { font in
                                Button(font.displayName) { session.style.fontName = font.id }
                            }
                        }
                    }
                } label: {
                    menuLabel(session.style.font.displayName)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("Handwriting")
                .accessibilityValue(session.style.font.displayName)
            }
            menu("Size", selection: $session.style.size, options: WriteStyle.Size.allCases, title: \.title)
        }
    }

    // MARK: - Pieces

    private func menu<Option: Hashable>(
        _ name: String, selection: Binding<Option>, options: [Option], title: KeyPath<Option, String>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label(name)
            Menu {
                ForEach(options, id: \.self) { option in
                    Button(option[keyPath: title]) { selection.wrappedValue = option }
                }
            } label: {
                menuLabel(selection.wrappedValue[keyPath: title])
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel(name)
            .accessibilityValue(selection.wrappedValue[keyPath: title])
        }
    }

    private func menuLabel(_ text: String) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .font(WS.font(12))
                .foregroundColor(WS.ink)
                .lineLimit(1)
            Spacer(minLength: 2)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(WS.steel)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: WS.touch ? 44 : 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WS.mist, lineWidth: 1))
        .contentShape(Rectangle())
    }

    private func field<Content: View>(_ name: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label(name)
            content()
        }
    }

    private func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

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
