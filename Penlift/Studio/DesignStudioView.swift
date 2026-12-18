import CNCCore
import SwiftUI

/// A place to make something to plot without a drawing file: templates, text in pen
/// lettering, ready-made graphics, freehand drawing and traced pictures, arranged on
/// the sheet of paper by hand.
struct DesignStudioView: View {
    @EnvironmentObject private var model: AppModel

    /// At this width the panel fits beside the paper; below it, under the paper.
    private static let sideBySideWidth: CGFloat = 620

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= Self.sideBySideWidth {
                sideBySide(proxy.size)
            } else {
                stacked(proxy.size)
            }
        }
    }

    private func sideBySide(_ size: CGSize) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                StudioTabStrip()
                rule
                ScrollView {
                    StudioPanelContent()
                        .padding(14)
                }
            }
            .frame(width: min(WS.touch ? 330 : 310, size.width * 0.44))
            .background(WS.window)
            Rectangle()
                .fill(WS.mist)
                .frame(width: 1)
            VStack(spacing: 0) {
                StudioCanvas()
                rule
                StudioSelectionBar()
            }
        }
    }

    private func stacked(_ size: CGSize) -> some View {
        VStack(spacing: 0) {
            StudioCanvas()
                .frame(minHeight: 90)
            rule
            StudioSelectionBar()
            rule
            ScrollView {
                StudioPanelContent()
                    .padding(12)
            }
            .frame(height: min(max(size.height * 0.36, 150), 320))
            .background(WS.window)
            rule
            StudioTabStrip()
        }
    }

    private var rule: some View {
        Rectangle()
            .fill(WS.mist)
            .frame(height: 1)
    }
}

/// Chooses the open panel.
private struct StudioTabStrip: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        // Two rows of four: eight names do not fit one row at a size that can be read.
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 4), spacing: 2) {
            ForEach(StudioPanel.allCases) { panel in
                tab(panel)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(Color.white)
    }

    private func tab(_ panel: StudioPanel) -> some View {
        let selected = panel == model.studioPanel
        return Button {
            model.studioShow(panel)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: panel.symbol)
                    .font(.system(size: 15, weight: .regular))
                Text(panel.title)
                    .font(WS.font(10, .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundColor(selected ? WS.accent : WS.steel)
            .frame(maxWidth: .infinity)
            .frame(height: WS.touch ? 48 : 42)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color(hex: 0xEBEFFF) : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(panel.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// What can be done to the selected item.
private struct StudioSelectionBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if model.studioDrawingActive {
                hint("Drawing. Finish in the Draw panel to move or resize it.")
            } else if let selection = model.studioSelection {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(selection.typeLabel)
                            .font(WS.font(11, .semibold))
                            .foregroundColor(WS.steel)
                            .padding(.trailing, 2)
                        penMenu(for: selection)
                        action("Duplicate", "plus.square.on.square") { model.studioDuplicateSelection() }
                        action("Centre", "scope") { model.studioCentreSelection() }
                        action("Turn left", "rotate.left") { model.studioRotateSelection(by: 15) }
                        action("Turn right", "rotate.right") { model.studioRotateSelection(by: -15) }
                        action("Forward", "arrow.up.square") { model.studioBringSelectionForward() }
                        action("Back", "arrow.down.square") { model.studioSendSelectionBackward() }
                        action("Delete", "trash", kind: .destructive) { model.studioDeleteSelection() }
                    }
                    .padding(.horizontal, 10)
                }
            } else if model.page.elements.isEmpty {
                hint("Nothing on the paper yet.")
            } else {
                HStack(spacing: 8) {
                    hint("Tap anything on the paper to change it.")
                    action("Clear all", "trash", kind: .destructive) { model.studioClearDesign() }
                        .help("Take everything off the paper. Undo brings it back.")
                        .padding(.trailing, 10)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: WS.controlHeight(28) + 12)
        .background(Color.white)
    }

    /// Which pen draws the selected item.
    private func penMenu(for selection: PageElement) -> some View {
        let current = model.page.layers.first { $0.id == selection.layerID }
        return Menu {
            ForEach(model.page.penLayers) { layer in
                Button {
                    model.studioMoveSelection(toLayer: layer.id)
                } label: {
                    if layer.id == selection.layerID {
                        Label("\(layer.name) · \(layer.pen.summary)", systemImage: "checkmark")
                    } else {
                        Text("\(layer.name) · \(layer.pen.summary)")
                    }
                }
            }
            Divider()
            Button("New pen") { model.studioMoveSelectionToNewPen() }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color(penHex: current?.pen.colorHex ?? "#242426"))
                    .frame(width: 10, height: 10)
                // The name alone keeps the bar short; the menu lists each pen in full.
                Text(current?.pen.name ?? "Pen")
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .font(WS.font(11, .medium))
        .foregroundColor(WS.ink)
        .padding(.horizontal, 8)
        .frame(height: WS.controlHeight(28))
        .help(current.map { "Drawn with \($0.pen.summary). Choose another pen." } ?? "Choose a pen")
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0xF4F5F8)))
        .help("The pen that draws this item")
        .accessibilityLabel("Pen for this item")
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(WS.font(12))
            .foregroundColor(WS.steel)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func action(
        _ title: String,
        _ symbol: String,
        kind: WorkspaceButtonStyle.Kind = .secondary,
        perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title)
            }
        }
        .buttonStyle(WorkspaceButtonStyle(kind: kind, height: 28, horizontalPadding: 9, cornerRadius: 6, fontSize: 11))
    }
}

/// Undo, Redo and the way out of the studio, for the tool header.
struct StudioHeaderButtons: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button {
            model.studioUndo()
        } label: {
            Image(systemName: "arrow.uturn.backward")
        }
        .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 11, fontSize: 12))
        .disabled(!model.canUndo)
        .keyboardShortcut("z", modifiers: .command)
        .accessibilityLabel("Undo")
        .help("Undo")

        Button {
            model.studioRedo()
        } label: {
            Image(systemName: "arrow.uturn.forward")
        }
        .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 11, fontSize: 12))
        .disabled(!model.canRedo)
        .keyboardShortcut("z", modifiers: [.command, .shift])
        .accessibilityLabel("Redo")
        .help("Redo")

        Button("Use design") { model.useStudioDesign() }
            .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 30, horizontalPadding: 12, fontSize: 12))
            .disabled(!model.pageHasVisiblePlotContent)
            .help("Go back to Prepare with this design as the artwork to plot")
    }
}
