#if os(macOS)
import AppKit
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
        }
        .handlesExternalEvents(matching: ["penlift", "ta4host"])

        // Settings has a window of its own, opened from the app menu, ⌘, or the sidebar.
        Window("Settings", id: SettingsWindow.id) {
            SettingsWindow()
                .environmentObject(model)
        }
        .defaultSize(width: 820, height: 620)
        .windowResizability(.contentMinSize)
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
