import CNCCore
import Foundation
import UniformTypeIdentifiers

/// What a tap on the form does.
enum FormTool: String, CaseIterable, Identifiable {
    case write, tick, cross, select

    var id: String { rawValue }

    var title: String {
        switch self {
        case .write: return "Write"
        case .tick: return "Tick"
        case .cross: return "Cross"
        case .select: return "Move"
        }
    }
}

/// Filling in a printed form: the form is shown behind the page, and what is written
/// on it is ordinary page content, so it is checked, framed and plotted like any design.
extension AppModel {
    /// A tap on bare paper writes, ticks or crosses there.
    var formTapWrites: Bool {
        studioPanel == .form && page.form != nil && formTool != .select
    }

    // MARK: - Opening

    func formChoosePDF() {
        FileDialogs.open(types: [.pdf], message: "Choose the form as a PDF") { [weak self] url in
            guard let data = try? Data(contentsOf: url) else {
                self?.formNotice = "That file could not be opened."
                return
            }
            self?.formOpen(pdf: data, name: url.deletingPathExtension().lastPathComponent)
        }
    }

    func formChoosePicture() {
        FileDialogs.open(types: [.image], message: "Choose a photo or scan of the form") { [weak self] url in
            self?.formOpen(picture: try? Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
        }
    }

    func formOpen(pdf data: Data, name: String, page number: Int = 1) {
        do {
            let form = try FormReader.form(pdf: data, name: name, page: number)
            formSource = data
            formUse(form)
        } catch FormReader.Failure.locked {
            formNotice = "This PDF is locked with a password. Save an unlocked copy and choose that."
        } catch {
            formNotice = "This PDF could not be opened as a form."
        }
    }

    func formOpen(picture data: Data?, name: String, paper: FormPaper? = nil) {
        guard let data, let form = try? FormReader.form(picture: data, name: name, paper: paper) else {
            formNotice = "That picture could not be opened."
            return
        }
        formSource = nil
        formUse(form)
    }

    /// Puts the form behind the page as one step to undo. The paper becomes the form's
    /// sheet, which has to be laid on the bed and its corner checked again.
    private func formUse(_ form: PageForm) {
        guard studioEditable else { return }
        studioFlush()
        checkpointDocument()
        studioReplaceFileArtwork()
        let sheetChanged = form.sheet(travelXMm: machine.travelX, travelYMm: machine.travelY) != page.format
        var next = page
        // Writing made for another form, or another page of this one, belongs to that page.
        if let old = page.form, old.name != form.name || old.pageNumber != form.pageNumber || old.turned != form.turned {
            next.elements.removeAll()
        }
        next.use(form: form, travelXMm: machine.travelX, travelYMm: machine.travelY)
        page = next
        selectElement(nil)
        formNotice = nil
        if sheetChanged { paperOriginConfirmed = false }
        studioRecompose()
    }

    /// Shows another page of the form's PDF. What was written on this page goes with it.
    func formShow(page number: Int) {
        guard let source = formSource, let form = page.form, number != form.pageNumber,
              (1...form.pageCount).contains(number) else { return }
        formOpen(pdf: source, name: form.name, page: number)
    }

    /// Changes the paper a picture is taken to show.
    func formSet(paper: FormPaper) {
        guard let form = page.form, formSource == nil, FormPaper.matching(form) != paper else { return }
        let portrait = form.heightMm >= form.widthMm
        formUse(PageForm(
            name: form.name, image: form.image,
            widthMm: portrait ? paper.shortMm : paper.longMm, heightMm: portrait ? paper.longMm : paper.shortMm
        ))
    }

    /// Takes the form away. What was written stays on the page.
    func formRemove() {
        guard studioEditable, page.form != nil else { return }
        studioFlush()
        checkpointDocument()
        page.use(form: nil, travelXMm: machine.travelX, travelYMm: machine.travelY)
        formSource = nil
        formNotice = nil
        studioRecompose()
    }

    // MARK: - Writing

    /// A tap on bare paper, given as a point on the sheet as it lies.
    func formTap(at paper: PlotPoint) {
        guard studioEditable, let form = page.form else { return }
        let upright = form.upright(paper)
        guard upright.x >= 0, upright.y >= 0, upright.x <= form.widthMm, upright.y <= form.heightMm else {
            studioSelect(nil)
            return
        }
        switch formTool {
        case .select:
            studioSelect(nil)
        case .write:
            guard let element = FormFill.text(formWords, at: upright, on: page, layerID: studioLayerID) else {
                formNotice = "Type the words first, then tap the form where they start."
                studioSelect(nil)
                return
            }
            formNotice = nil
            formWords = ""
            studioInsert(element)
        case .tick, .cross:
            guard let element = FormFill.mark(
                formTool == .tick ? .tick : .cross, at: upright, on: page, layerID: studioLayerID
            ) else { return }
            formNotice = nil
            studioInsert(element)
        }
    }

    // MARK: - Fields

    /// What is written in a field now.
    func formText(in field: FormField) -> String {
        guard let element = FormFill.element(for: field, on: page), case .textBox(let words, _) = element.kind else {
            return ""
        }
        return words
    }

    func formIsMarked(_ field: FormField) -> Bool {
        FormFill.element(for: field, on: page) != nil
    }

    /// Writes words in a field, in place of what was there. No words clears it.
    func formFill(_ field: FormField, with words: String) {
        guard studioEditable, field.kind == .text, words != formText(in: field) else { return }
        formReplace(field, with: FormFill.text(words, in: field, on: page, layerID: studioLayerID))
    }

    /// Ticks a checkbox, or clears it.
    func formMark(_ field: FormField, _ marked: Bool) {
        guard studioEditable, field.kind == .checkbox, marked != formIsMarked(field) else { return }
        formReplace(field, with: marked ? FormFill.mark(.tick, in: field, on: page, layerID: studioLayerID) : nil)
    }

    private func formReplace(_ field: FormField, with element: PageElement?) {
        let name = FormFill.name(of: field)
        studioFlush()
        checkpointDocument()
        page.elements.removeAll { $0.name == name }
        if let element { page.elements.append(element) }
        selectElement(element?.id)
        studioRecompose()
    }

    // MARK: - A filled copy

    /// The form with what was written on it, as a PDF.
    func formFilledPDF() -> Data? {
        FormExport.pdf(page: page, source: formSource, profile: machine)
    }

    func formSaveFilledPDF() {
        guard let form = page.form else { return }
        FileDialogs.save(
            name: "\(form.name), filled.pdf",
            types: [.pdf],
            contents: { [weak self] in
                guard let data = self?.formFilledPDF() else { throw CocoaError(.fileWriteUnknown) }
                return data
            },
            failed: { [weak self] _ in self?.formNotice = "The filled PDF could not be saved." },
            saved: { _ in }
        )
    }

    /// The parts of the form the pen cannot reach, in words, or nil when it reaches all of it.
    var formReachNote: String? {
        guard let form = page.form else { return nil }
        let lost = form.beyond(page.format)
        guard !lost.isEmpty else { return nil }
        var parts: [String] = []
        func part(_ mm: Double, _ edge: String) {
            if mm >= 0.05 { parts.append("the last \(Int(mm.rounded(.up))) mm at its \(edge)") }
        }
        part(lost.rightMm, "right edge")
        part(lost.bottomMm, "bottom")
        part(lost.topMm, "top")
        part(lost.leftMm, "left edge")
        return "The pen cannot reach " + parts.joined(separator: " or ") + ", shaded on the form."
    }
}
