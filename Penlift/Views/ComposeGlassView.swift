import SwiftUI

/// Page & Batch Composer with its project toolbar.
struct ComposeGlassView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Lay out a true-size page on the bed — artwork, text, pens, and batch data.")
                    .font(Theme.bodyFont)
                    .foregroundStyle(Theme.inkMuted)
                Spacer()
                HStack(spacing: 8) {
                    Button("Open") { model.openProject() }
                    Button("Save") { model.saveProject() }
                    Button("Save As") {
                        model.projectURL = nil
                        model.saveProject()
                    }
                    Button("Undo") { model.undoDocument() }
                        .disabled(!model.canUndo)
                    Button("Redo") { model.redoDocument() }
                        .disabled(!model.canRedo)
                    Button("Export SVG") { model.exportComposedSVG() }
                        .disabled(model.composedPage == nil)
                }
                .font(.caption)
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 12)

            PageComposerView()
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .penliftGlass(tint: Theme.steel.opacity(0.08), shape: .rect(cornerRadius: 22))
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
        }
        .onAppear {
            _ = model.ensurePageFormatFitsBed()
            if model.composedPage == nil && !model.page.elements.isEmpty {
                model.recomposePage()
            }
        }
    }
}
