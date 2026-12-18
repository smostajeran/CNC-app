#if os(macOS)
import AppKit
#endif
import CNCCore
import Foundation

/// The design studio's panels.
enum StudioPanel: String, CaseIterable, Identifiable {
    case templates, generate, write, form, text, graphics, draw, picture, page

    var id: String { rawValue }

    var title: String {
        switch self {
        case .templates: return "Templates"
        case .generate: return "Generate"
        case .write: return "Write"
        case .form: return "Form"
        case .text: return "Text"
        case .graphics: return "Graphics"
        case .draw: return "Draw"
        case .picture: return "Picture"
        case .page: return "Paper"
        }
    }

    var symbol: String {
        switch self {
        case .templates: return "rectangle.3.group"
        case .generate: return "sparkles"
        case .write: return "pencil.line"
        case .form: return "doc.text"
        case .text: return "textformat"
        case .graphics: return "star"
        case .draw: return "scribble"
        case .picture: return "photo"
        case .page: return "doc"
        }
    }
}

/// The design studio edits the same page as the rest of the app. What it makes is
/// placed, checked, framed and plotted by the existing workspace; nothing here talks
/// to the plotter.
extension AppModel {
    /// The pen layer new studio content goes on.
    var studioLayerID: UUID {
        if let id = selectedLayerID, page.layers.contains(where: { $0.id == id && $0.visible }) {
            return id
        }
        return page.layers.filter(\.visible).sorted { $0.order < $1.order }.first?.id ?? page.defaultLayerID
    }

    var studioSelection: PageElement? {
        guard let id = selectedElementID else { return nil }
        return page.elements.first { $0.id == id }
    }

    /// Elements in the order they are drawn: by pen layer, then front to back.
    var studioElements: [PageElement] {
        let order = Dictionary(uniqueKeysWithValues: page.layers.map { ($0.id, $0.order) })
        let visible = Set(page.layers.filter(\.visible).map(\.id))
        return page.elements
            .filter { $0.visible && visible.contains($0.layerID) }
            .sorted {
                let a = order[$0.layerID] ?? 0
                let b = order[$1.layerID] ?? 0
                return a == b ? $0.zOrder < $1.zOrder : a < b
            }
    }

    var studioEditable: Bool {
        Workspace.lockedStage(workspaceInputs) == nil
    }

    // MARK: - Opening and leaving

    func openStudio(_ panel: StudioPanel? = nil) {
        guard studioEditable else { return }
        if let panel {
            studioPanel = panel
        } else if !pageHasVisiblePlotContent || studioPanel == .draw {
            studioPanel = .templates
        }
        studioDrawingID = nil
        studioDrawingActive = studioPanel == .draw
        if studioDrawingActive { selectElement(nil) }
        // The studio is part of preparing artwork, whichever stage it was opened from.
        stage = .prepare
        prepareTool = .overview
        deviceTool = .design
    }

    func studioShow(_ panel: StudioPanel) {
        guard panel != studioPanel else { return }
        studioFlush()
        studioPanel = panel
        studioDrawingActive = panel == .draw
        if studioDrawingActive { selectElement(nil) }
    }

    /// Stops drawing and selects what was drawn, so it can be moved and resized.
    func studioFinishDrawing() {
        studioDrawingActive = false
        if let id = studioDrawingID, page.elements.contains(where: { $0.id == id }) {
            selectElement(id)
        }
    }

    /// Draws again. With `separately`, the next strokes start a drawing of their own.
    func studioResumeDrawing(separately: Bool) {
        guard studioEditable else { return }
        studioFlush()
        if separately { studioDrawingID = nil }
        selectElement(nil)
        studioDrawingActive = true
    }

    /// Leaves the studio for Prepare, where the design is placed on the paper, checked
    /// and plotted like any other artwork.
    func useStudioDesign() {
        guard studioEditable else { return }
        studioFlush()
        guard pageHasVisiblePlotContent else {
            deviceTool = nil
            return
        }
        // A finished run belongs to the previous sheet.
        if run?.isActive != true {
            run = nil
            runParse = nil
            runPreviewJob = nil
        }
        openPrepare(.overview)
    }

    // MARK: - Keeping the plot job in step

    /// Rebuilds the plot job from the page now.
    func studioRecompose() {
        studioRecomposeTask?.cancel()
        studioRecomposeTask = nil
        studioFitText()
        recomposePage()
    }

    /// Rebuilds the plot job shortly, so typing does not rebuild it on every key.
    func studioRecomposeSoon() {
        studioRecomposeTask?.cancel()
        studioRecomposeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self else { return }
            self.studioRecomposeTask = nil
            self.studioRecompose()
        }
    }

    /// Settles anything still pending: a delayed rebuild and an open run of typing.
    func studioFlush() {
        let pending = studioRecomposeTask != nil
        studioRecomposeTask?.cancel()
        studioRecomposeTask = nil
        studioFitText()
        endTextEditing()
        if pending { recomposePage() }
    }

    /// Text that does not fit its box blocks the plot, so the studio never leaves any.
    private func studioFitText() {
        var next = page
        if DesignStudio.fitTextBoxes(in: &next) { page = next }
    }

    // MARK: - Adding

    func studioInsert(_ element: PageElement) {
        guard studioEditable else { return }
        studioFlush()
        checkpointDocument()
        studioReplaceFileArtwork()
        page.elements.append(element)
        selectElement(element.id)
        studioRecompose()
    }

    /// A G-code file plots at its own coordinates and cannot share a page with a design.
    func studioReplaceFileArtwork() {
        guard fileArtwork != nil else { return }
        fileArtwork = nil
        jobURL = nil
        stopFileWatch()
    }

    func studioAddText(_ preset: DesignStudio.TextPreset) {
        studioInsert(DesignStudio.textElement(preset, on: page, layerID: studioLayerID))
        studioPanel = .text
    }

    func studioAddGraphic(_ graphic: DesignGraphic) {
        studioInsert(DesignStudio.graphicElement(graphic, on: page, layerID: studioLayerID))
    }

    func studioAddArtwork(_ artwork: PathArtwork, name: String) {
        studioInsert(DesignStudio.artworkElement(artwork, name: name, on: page, layerID: studioLayerID))
    }

    /// Puts the generated drawing on the page, one item for each pen on that pen's
    /// layer, as a single step to undo.
    func studioPlaceGenerated() {
        guard studioEditable, let design = generate.design else { return }
        let elements = DesignStudio.generatedElements(
            design, name: generate.placedName, on: page, layerIDs: generate.layerIDs
        )
        guard !elements.isEmpty else { return }
        studioFlush()
        checkpointDocument()
        studioReplaceFileArtwork()
        page.elements.append(contentsOf: elements)
        selectElement(elements[0].id)
        studioRecompose()
        generate.placed()
    }

    /// Reads the Write panel's source and shows its words, or asks for a summary of them.
    func studioStartWriting() {
        write.start(on: page.format, paying: generate)
    }

    /// Puts the next sheet of writing on the page as a text box inside the margins. A
    /// later sheet takes the place of the one before it, as one step to undo.
    func studioPlaceWriting() {
        guard studioEditable, let sheet = write.sheetToPlace(on: page.format) else { return }
        let name = sheet.of == 1 ? "Writing" : "Writing, sheet \(sheet.number) of \(sheet.of)"
        studioFlush()
        checkpointDocument()
        studioReplaceFileArtwork()
        if let earlier = write.placedElementID {
            page.elements.removeAll { $0.id == earlier }
        }
        let element = WriteLayout.element(sheet.text, name: name, on: page, layerID: studioLayerID, style: write.style)
        page.elements.append(element)
        _ = page.applyTextBoxSizing()
        selectElement(element.id)
        studioRecompose()
        write.placed(element.id)
    }

    /// Adds a freehand stroke, given in paper millimetres. Strokes drawn one after
    /// another join one drawing, so it moves and resizes as a whole.
    func studioAddStroke(_ points: [PlotPoint]) {
        guard studioEditable else { return }
        let stroke = DesignStudio.cleanedStroke(points)
        guard stroke.count > 1 else { return }
        let existing = studioDrawingID.flatMap { id in page.elements.first { $0.id == id } }
        guard let drawing = DesignStudio.drawingElement(
            adding: [stroke], to: existing, on: page, layerID: studioLayerID, profile: machine
        ) else { return }
        studioFlush()
        checkpointDocument()
        studioReplaceFileArtwork()
        if let index = page.elements.firstIndex(where: { $0.id == drawing.id }) {
            page.elements[index] = drawing
        } else {
            page.elements.append(drawing)
        }
        studioDrawingID = drawing.id
        selectElement(nil)
        studioRecompose()
    }

    /// Replaces the page's paper size and content with a template's. Undo brings the
    /// previous design back.
    func studioApplyTemplate(_ template: DesignTemplate) {
        guard studioEditable else { return }
        guard template.format.fits(on: machine) else {
            lastError = String(
                format: "“%@” needs a %.0f × %.0f mm sheet, which does not fit this plotter’s bed.",
                template.name, template.format.widthMm, template.format.heightMm
            )
            return
        }
        studioFlush()
        checkpointDocument()
        studioReplaceFileArtwork()
        let sheetChanged = template.format != page.format
        page = template.applied(to: page, profile: machine)
        selectElement(nil)
        studioDrawingID = nil
        // A different sheet has to be laid on the bed and its corner checked again.
        if sheetChanged { paperOriginConfirmed = false }
        studioRecompose()
    }

    func studioClearDesign() {
        guard studioEditable, !page.elements.isEmpty else { return }
        studioFlush()
        checkpointDocument()
        page.elements = []
        selectElement(nil)
        studioDrawingID = nil
        studioRecompose()
    }

    func studioSetPaper(_ format: PageFormat) {
        guard studioEditable, format != page.format else { return }
        studioFlush()
        setPageFormat(format)
        paperOriginConfirmed = false
        studioRecompose()
    }

    // MARK: - Selection

    func studioSelect(_ id: UUID?) {
        guard id != selectedElementID else { return }
        studioFlush()
        selectElement(id)
    }

    private func studioChangeSelection(_ change: (inout PageElement) -> Void) {
        guard studioEditable,
              let id = selectedElementID,
              let index = page.elements.firstIndex(where: { $0.id == id }),
              !page.elements[index].locked else { return }
        studioFlush()
        var element = page.elements[index]
        change(&element)
        guard element != page.elements[index] else { return }
        checkpointDocument()
        page.elements[index] = element
        studioRecompose()
    }

    /// Draws the selected item with another pen.
    func studioMoveSelection(toLayer layerID: UUID) {
        guard page.layers.contains(where: { $0.id == layerID }) else { return }
        studioChangeSelection { $0.layerID = layerID }
        selectedLayerID = layerID
    }

    /// Adds a pen and draws the selected item with it.
    func studioMoveSelectionToNewPen() {
        guard studioEditable, studioSelection != nil else { return }
        studioFlush()
        addPenLayer()
        if let id = selectedLayerID { studioMoveSelection(toLayer: id) }
    }

    func studioDuplicateSelection() {
        guard studioEditable, selectedElementID != nil else { return }
        studioFlush()
        let before = Set(page.elements.map(\.id))
        duplicateSelectedElement()
        if let copy = page.elements.first(where: { !before.contains($0.id) }) {
            selectElement(copy.id)
        }
    }

    func studioDeleteSelection() {
        guard studioEditable, let id = selectedElementID else { return }
        studioFlush()
        if id == studioDrawingID { studioDrawingID = nil }
        deleteSelectedElement()
    }

    func studioBringSelectionForward() {
        guard studioEditable else { return }
        studioFlush()
        reorderSelected(action: LayoutTools.bringForward)
    }

    func studioSendSelectionBackward() {
        guard studioEditable else { return }
        studioFlush()
        reorderSelected(action: LayoutTools.sendBackward)
    }

    func studioCentreSelection() {
        let format = page.format
        let profile = machine
        studioChangeSelection { element in
            guard let box = ElementGeometry.localBox(of: element, profile: profile) else { return }
            element = ElementGeometry.centered(element, box: box, atX: format.widthMm / 2, y: format.heightMm / 2)
        }
    }

    func studioRotateSelection(by degrees: Double) {
        let profile = machine
        studioChangeSelection { element in
            guard let box = ElementGeometry.localBox(of: element, profile: profile) else { return }
            element = ElementGeometry.rotated(element, box: box, to: element.rotationDegrees + degrees)
        }
    }

    // MARK: - Dragging on the canvas

    /// Starts a drag. The whole drag is one step to undo.
    func studioBeginDrag() {
        studioFlush()
        beginGeometryEdit()
    }

    /// Shows the element as dragged so far. The plot job is rebuilt when the drag ends.
    func studioDrag(_ element: PageElement) {
        guard studioEditable,
              let index = page.elements.firstIndex(where: { $0.id == element.id }),
              page.elements[index] != element else { return }
        var next = page
        next.elements[index] = element
        // A text box grows and shrinks with its text as its width or letters change.
        if case .textBox = element.kind { next.applyTextBoxSizing() }
        page = next
    }

    func studioEndDrag() {
        endGeometryEdit()
        studioRecompose()
    }

    // MARK: - Text

    private func studioEditText(_ change: (PageElement) -> PageElement) {
        guard studioEditable,
              let id = selectedElementID,
              let index = page.elements.firstIndex(where: { $0.id == id }),
              case .textBox = page.elements[index].kind else { return }
        let changed = change(page.elements[index])
        guard changed != page.elements[index] else { return }
        // A run of typing is one step to undo.
        beginTextEditing()
        var next = page
        next.elements[index] = changed
        next.applyTextBoxSizing()
        DesignStudio.fitTextBoxes(in: &next)
        page = next
        studioRecomposeSoon()
    }

    func studioSetText(_ text: String) {
        studioEditText { element in
            guard case .textBox(_, let style) = element.kind else { return element }
            var changed = element
            changed.kind = .textBox(text: text, style: style)
            changed.name = String(text.prefix(40).replacingOccurrences(of: "\n", with: " "))
            return changed
        }
    }

    func studioSetFont(_ font: StrokeFont) {
        studioEditText { DesignStudio.settingFont($0, to: font) }
    }

    func studioSetLetterHeight(_ size: Double) {
        studioEditText { DesignStudio.settingLetterHeight($0, to: size) }
    }

    func studioSetAlignment(_ alignment: TextAlignment) {
        studioEditText { element in
            guard case .textBox(let text, var style) = element.kind else { return element }
            style.alignment = alignment
            var changed = element
            changed.kind = .textBox(text: text, style: style)
            return changed
        }
    }

    // MARK: - Undo

    // MARK: Edit menu

    /// Whether Undo and Redo step through the page: in the studio and on the Compose page.
    private var pageOwnsUndo: Bool { deviceTool == .design || deviceTool == .compose }

    /// Elsewhere Undo belongs to the text field being edited, which answers for itself.
    var menuCanUndo: Bool { pageOwnsUndo ? canUndo : true }
    var menuCanRedo: Bool { pageOwnsUndo ? canRedo : true }

    func menuUndo() { menuStep(#selector(UndoManager.undo), studio: studioUndo, compose: undoDocument) }
    func menuRedo() { menuStep(#selector(UndoManager.redo), studio: studioRedo, compose: redoDocument) }

    private func menuStep(_ fallback: Selector, studio: () -> Void, compose: () -> Void) {
        switch deviceTool {
        case .design: studio()
        case .compose: compose()
        default:
            #if os(macOS)
            // The same message the system's Undo sends: `undo:` to whatever has the keyboard.
            NSApp.sendAction(Selector(fallback == #selector(UndoManager.undo) ? "undo:" : "redo:"), to: nil, from: nil)
            #endif
        }
    }

    func studioUndo() {
        studioFlush()
        undoDocument()
        studioAfterHistoryChange()
    }

    func studioRedo() {
        studioFlush()
        redoDocument()
        studioAfterHistoryChange()
    }

    private func studioAfterHistoryChange() {
        if let id = studioDrawingID, !page.elements.contains(where: { $0.id == id }) {
            studioDrawingID = nil
        }
        // Undo restores the page as it was saved, and that page must still be plottable.
        studioRecompose()
    }
}
