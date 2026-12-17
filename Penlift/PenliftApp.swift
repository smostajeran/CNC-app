#if os(macOS)
import AppKit
import CNCCore
import SwiftUI

@main
struct PenliftApp: App {
    @NSApplicationDelegateAdaptor(PenliftAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel(workStore: .atLaunch)

    var body: some Scene {
        WindowGroup("Penlift") {
            WorkspaceRootView()
                .environmentObject(model)
                // The reference layout is 1100 × 720 under the toolbar. Smaller windows
                // stack the inspector under the preview and scroll; the action bar,
                // the sidebar and Emergency Stop stay in place.
                .frame(minWidth: 820, idealWidth: 1100, minHeight: 560, idealHeight: 720)
                // The window is the project: its name, and "Edited" while it has unsaved work.
                .navigationTitle(model.projectTitle)
                .navigationSubtitle(model.hasUnsavedChanges ? "Edited" : "")
                .background(WindowDocumentState(url: model.projectURL, edited: model.hasUnsavedChanges))
                .onAppear { appDelegate.model = model }
                .task {
                    // Picks up a kept sign-in from the keychain. Sends nothing, and the
                    // snapshot run, which draws fixtures, skips it.
                    if !CommandLine.arguments.contains("--render-snapshots") { await model.startAccount() }
                }
        }
        .defaultSize(width: 1100, height: 720)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            SettingsCommands()
            // One window shows the one open project, so New starts a project, not a window.
            CommandGroup(replacing: .newItem) {
                Button("New Project") { model.newProject() }
                    .keyboardShortcut("n", modifiers: .command)
                Button("Open…") { model.openProject() }
                    .keyboardShortcut("o", modifiers: .command)
                Menu("Open Recent") {
                    ForEach(model.recentProjects) { entry in
                        Button(entry.label) { model.openProject(at: URL(fileURLWithPath: entry.path)) }
                    }
                    if !model.recentProjects.isEmpty { Divider() }
                    Button("Clear Menu") { model.clearRecentProjects() }
                        .disabled(model.recentProjects.isEmpty)
                }
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.saveProject() }
                    .keyboardShortcut("s", modifiers: .command)
                Button("Save As…") { model.saveProjectAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            }
            CommandGroup(after: .pasteboard) {
                Button("Paste Artwork") { model.pasteArtwork() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                Button("Export Inkscape Template…") { model.exportInkscapeTemplate() }
            }
            // Undo and Redo, where every Mac app keeps them. In the studio and on the Compose
            // page they step through changes to the page; anywhere else they go to the text
            // field being edited, as the system's own do.
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.menuUndo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!model.menuCanUndo)
                Button("Redo") { model.menuRedo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.menuCanRedo)
            }
            WorkspaceCommands(model: model)
        }
        // Every file and link handed to Penlift belongs to the workspace window: a drawing
        // or project opened from Finder, dropped on the Dock icon, or sent with `open`.
        .handlesExternalEvents(matching: ["*"])

        // Settings has a window of its own, opened from the app menu, ⌘, or the sidebar.
        Window("Settings", id: SettingsWindow.id) {
            SettingsWindow()
                .environmentObject(model)
        }
        .defaultSize(width: 820, height: 620)
        .windowResizability(.contentMinSize)
        // Settings opens only when asked for. Left to itself it would answer for any file
        // the workspace did not claim, and a drawing opened from Finder would show Settings.
        .handlesExternalEvents(matching: [])
    }
}

/// The View, Plot and Help menus. Each command does what the matching button on screen
/// does, and is live exactly when that button is.
private struct WorkspaceCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        // View: the four steps and the tools beside them.
        CommandGroup(before: .sidebar) {
            ForEach(Workspace.stageMenu(chrome)) { step in
                Toggle(step.title, isOn: Binding(
                    get: { step.selected },
                    set: { _ in model.select(stage: step.stage) }
                ))
                .keyboardShortcut(KeyEquivalent(step.shortcut), modifiers: .command)
                .disabled(!step.enabled)
            }
            Divider()
            Button("Design Studio") { model.openTool(.design) }
                .disabled(!chrome.deviceToolsEnabled)
            Button("Move & Calibrate") { model.openTool(.moveCalibrate) }
                .disabled(!chrome.deviceToolsEnabled)
            Button("Advanced") { model.openTool(.advanced) }
                .disabled(!chrome.deviceToolsEnabled)
            Divider()
        }
        CommandMenu("Plot") {
            let groups = Workspace.plotMenu(model.workspaceScreen)
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                ForEach(group) { command in
                    // A tool that covers the workspace hides its buttons, so their commands rest too.
                    Button(command.title) { model.perform(command.action) }
                        .disabled(!command.enabled || model.deviceTool != nil)
                }
                Divider()
            }
            // The same shortcut as the red button, listed where shortcuts are looked up.
            Button("Emergency Stop") { model.halt() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!chrome.emergencyStopEnabled)
        }
        CommandGroup(replacing: .help) {
            Button("Penlift Help") {
                if let url = URL(string: "https://github.com/smostajeran/CNC-app#readme") {
                    NSWorkspace.shared.open(url)
                }
            }
            Divider()
            Button("Set Up Plotter…") { model.openSetup() }
                .disabled(!chrome.deviceToolsEnabled)
        }
    }

    private var chrome: WorkspaceChrome {
        Workspace.chrome(model.workspaceInputs, selected: model.sidebarStage)
    }
}

/// Settings… in the app menu, where every Mac app keeps it.
private struct SettingsCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openWindow(id: SettingsWindow.id) }
                .keyboardShortcut(",", modifiers: .command)
        }
    }
}

/// The Settings window: the account and what belongs to it.
struct SettingsWindow: View {
    static let id = "settings"
    @EnvironmentObject private var model: AppModel

    var body: some View {
        PenliftSettingsView(account: model.account, machine: model.machine, compact: false)
            .frame(minWidth: 720, idealWidth: 820, minHeight: 500, idealHeight: 620)
            .background(SettingsWindowButtons())
    }
}

/// A settings window is quick to reopen and sizes to its pane, so it is neither
/// minimised to the Dock nor zoomed.
private struct SettingsWindowButtons: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            view.window?.standardWindowButton(.miniaturizeButton)?.isEnabled = false
            view.window?.standardWindowButton(.zoomButton)?.isEnabled = false
        }
    }
}

/// Gives the window what a document window has: the file behind the title, and the dot in
/// the close button while there are unsaved changes.
private struct WindowDocumentState: NSViewRepresentable {
    let url: URL?
    let edited: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        // The view joins its window after this first runs.
        DispatchQueue.main.async {
            view.window?.representedURL = url
            view.window?.isDocumentEdited = edited
        }
    }
}

@MainActor
final class PenliftAppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    /// Quitting with unsaved work asks first. Cancelling the question, or the save dialog
    /// it leads to, keeps the app open.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.hasUnsavedChanges else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes made to “\(model.projectTitle)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: model.projectURL == nil ? "Save…" : "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            model.saveProject()
            return model.hasUnsavedChanges ? .terminateCancel : .terminateNow
        case .alertThirdButtonReturn:
            model.discardUnsavedWork()
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Developer aid: `Penlift --render-snapshots <directory>` draws the workspace
        // screens from fixture state to PNG files and exits. It never opens a port.
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--render-snapshots"),
              arguments.indices.contains(flag + 1) else { return }
        let directory = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        Task { @MainActor in
            let ok = await WorkspaceSnapshots.render(into: directory)
            exit(ok ? 0 : 1)
        }
    }
}
#endif
