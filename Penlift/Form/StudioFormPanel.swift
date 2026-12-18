import CNCCore
#if os(iOS)
import PhotosUI
#endif
import SwiftUI

/// Fill in a printed form: its PDF or a picture of it shows behind the page, and the
/// pen writes only what is added on top.
struct StudioFormPanel: View {
    @EnvironmentObject private var model: AppModel
    #if os(iOS)
    @State private var photo: PhotosPickerItem?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let form = model.page.form {
                filling(form)
            } else {
                choosing
            }
        }
    }

    // MARK: - Choosing

    @ViewBuilder
    private var choosing: some View {
        PanelHeading(
            title: "Fill in a form",
            detail: "Open the form as a PDF, or a photo or scan of it. It shows on the sheet and is never plotted: "
                + "the pen writes only what you add."
        )
        Button("Choose a PDF…") { model.formChoosePDF() }
            .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 36, expands: true))
        pictureChoosers
        if let notice = model.formNotice {
            CalloutView(callout: Callout(.danger, "The form was not opened", notice))
        }
        small("A photo is taken to show the whole sheet, edge to edge, so crop it to the paper first. A PDF is more exact.")
    }

    @ViewBuilder
    private var pictureChoosers: some View {
        #if os(iOS)
        PhotosPicker(selection: $photo, matching: .images) {
            Text("Choose a photo of it")
                .font(WS.font(13, .medium))
                .foregroundColor(WS.ink)
                .frame(maxWidth: .infinity)
                .frame(height: WS.controlHeight(34))
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WS.mist, lineWidth: 1))
        }
        .onChange(of: photo) { item in
            guard let item else { return }
            Task { @MainActor in
                model.formOpen(picture: try? await item.loadTransferable(type: Data.self), name: "Form")
                photo = nil
            }
        }
        Button("Choose a picture file…") { model.formChoosePicture() }
            .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
        #else
        Button("Choose a picture…") { model.formChoosePicture() }
            .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
        #endif
    }

    // MARK: - Filling

    @ViewBuilder
    private func filling(_ form: PageForm) -> some View {
        PanelHeading(title: form.name, detail: detail(form))
        if form.pageCount > 1, model.formSource != nil {
            HStack(spacing: 8) {
                Button("Previous page") { model.formShow(page: form.pageNumber - 1) }
                    .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 30, expands: true))
                    .disabled(form.pageNumber <= 1)
                Button("Next page") { model.formShow(page: form.pageNumber + 1) }
                    .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 30, expands: true))
                    .disabled(form.pageNumber >= form.pageCount)
            }
            small("Each page is its own sheet. Changing page clears what is written on this one.")
        }
        if model.formSource == nil, form.fields.isEmpty {
            HStack(spacing: 8) {
                label("The picture shows")
                Picker("Paper", selection: Binding(
                    get: { FormPaper.matching(form) ?? .a4 },
                    set: { model.formSet(paper: $0) }
                )) {
                    ForEach(FormPaper.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("The paper the picture shows")
            }
        }
        if form.turned {
            CalloutView(callout: Callout(
                .info, "Lay it turned on the bed",
                "A portrait form lies a quarter turn anticlockwise, its top edge at the left of the sheet. "
                    + "It is shown here the way you read it."
            ))
        }
        if let reach = model.formReachNote {
            CalloutView(callout: Callout(.warning, "Part of the form is out of reach", reach))
        }

        Picker("Tap to", selection: $model.formTool) {
            ForEach(FormTool.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("What a tap on the form does")
        switch model.formTool {
        case .write:
            VStack(alignment: .leading, spacing: 4) {
                label("Words")
                TextField("What to write", text: $model.formWords)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: WS.touch ? 16 : 13))
                    .accessibilityLabel("Words to write")
                small("Type the words, then tap the form where they start.")
            }
        case .tick:
            small("Tap a box to tick it.")
        case .cross:
            small("Tap a box to cross it.")
        case .select:
            small("Tap what you wrote to select it, then drag it, resize it or delete it. To sign, use Draw.")
        }
        if let notice = model.formNotice {
            CalloutView(callout: Callout(.info, "Nothing was written", notice))
        }

        if !form.fields.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                label("This form’s own fields")
                ForEach(form.fields) { field in
                    FormFieldRow(field: field)
                }
            }
        }

        Button("Save a filled PDF…") { model.formSaveFilledPDF() }
            .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
            .disabled(model.studioElements.isEmpty)
        Button("Remove the form") { model.formRemove() }
            .buttonStyle(WorkspaceButtonStyle(kind: .secondary, height: 34, expands: true))
        small("The form is only shown. When you plot, load the printed form and the pen writes on it.")
    }

    private func detail(_ form: PageForm) -> String {
        func whole(_ value: Double) -> String { String(Int(value.rounded())) }
        var text = "\(whole(form.widthMm)) × \(whole(form.heightMm)) mm"
        if form.pageCount > 1 { text += " · page \(form.pageNumber) of \(form.pageCount)" }
        if !form.fields.isEmpty { text += " · \(form.fields.count) \(form.fields.count == 1 ? "field" : "fields")" }
        return text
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

/// One field of a fillable form: words to write in it, or a box to tick.
private struct FormFieldRow: View {
    @EnvironmentObject private var model: AppModel
    let field: FormField
    @State private var words = ""
    @FocusState private var typing: Bool

    var body: some View {
        switch field.kind {
        case .text:
            VStack(alignment: .leading, spacing: 3) {
                Text(field.name)
                    .font(WS.font(11))
                    .foregroundColor(WS.ink)
                    .lineLimit(1)
                TextField(field.name, text: $words)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: WS.touch ? 16 : 13))
                    .focused($typing)
                    .onSubmit { model.formFill(field, with: words) }
                    .onChange(of: typing) { now in
                        if !now { model.formFill(field, with: words) }
                    }
                    .accessibilityLabel(field.name)
            }
            .onAppear { words = model.formText(in: field) }
            .onChange(of: model.formText(in: field)) { written in
                if !typing { words = written }
            }
        case .checkbox:
            Toggle(field.name, isOn: Binding(
                get: { model.formIsMarked(field) },
                set: { model.formMark(field, $0) }
            ))
            .font(WS.font(12))
            .foregroundColor(WS.ink)
        }
    }
}
