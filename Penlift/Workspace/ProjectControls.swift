import CNCCore
import SwiftUI

/// The open project in the top bar: a menu with New, Open and Save, and a Save button.
struct ProjectControls: View {
    @ObservedObject var model: AppModel
    /// iPhone: the menu alone, as an icon.
    var compact = false
    /// Off in the Mac window, whose title bar already shows the name.
    var showsName = true

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button("New Project") { model.newProject() }
                Button("Open…") { model.openProject() }
                if !model.recentProjects.isEmpty {
                    Menu("Open Recent") {
                        ForEach(model.recentProjects) { entry in
                            Button(entry.label) { model.openProject(at: URL(fileURLWithPath: entry.path)) }
                        }
                    }
                }
                Divider()
                Button(saveTitle) { model.saveProject() }
                #if os(macOS)
                Button("Save As…") { model.saveProjectAs() }
                #endif
            } label: {
                #if os(macOS)
                // A Mac menu draws its own button. A title, not an icon: in the window
                // toolbar an icon would be all that shows, and all a screen reader names.
                Text(showsName ? model.projectTitle : "Project")
                #else
                compact ? AnyView(icon) : AnyView(chip)
                #endif
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            .fixedSize()
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel("Project \(model.projectTitle)\(model.hasUnsavedChanges ? ", unsaved changes" : "")")
            .help("New, Open and Save for this project")

            if !compact {
                Button(saveTitle) { model.saveProject() }
                    .buttonStyle(WorkspaceButtonStyle(
                        kind: model.hasUnsavedChanges ? .primary : .secondary,
                        height: 30, horizontalPadding: 12, fontSize: 12
                    ))
                    .disabled(!model.hasUnsavedChanges)
                    .help(model.hasUnsavedChanges ? "Save this project (⌘S)" : "Nothing to save")
                    .accessibilityLabel("Save project")
            }
        }
    }

    /// On iPhone and iPad every save asks where to put the file.
    private var saveTitle: String {
        #if os(macOS)
        return "Save"
        #else
        return "Save…"
        #endif
    }

    #if !os(macOS)
    private var chip: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc")
                .font(.system(size: 12, weight: .medium))
            if showsName {
                Text(model.projectTitle)
                    .font(WS.font(12, .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 180)
                    .fixedSize()
            }
            if showsName, model.hasUnsavedChanges { unsavedDot }
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundColor(WS.ink)
        .padding(.horizontal, 11)
        .frame(height: WS.controlHeight(30))
        .background(Capsule().fill(Color.white))
        .overlay(Capsule().stroke(WS.mist, lineWidth: 1))
        .contentShape(Capsule())
    }

    private var icon: some View {
        Image(systemName: "doc")
            .font(.system(size: 17, weight: .medium))
            .foregroundColor(WS.ink)
            .frame(width: 44, height: 44)
            .overlay(alignment: .topTrailing) {
                if model.hasUnsavedChanges { unsavedDot.padding(10) }
            }
            .contentShape(Rectangle())
    }

    /// The mark for work that is not in the project's file yet.
    private var unsavedDot: some View {
        Circle()
            .fill(Color(hex: 0xA15F13))
            .frame(width: 7, height: 7)
    }
    #endif
}
