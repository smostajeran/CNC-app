#if os(macOS)
import AppKit
import SwiftUI

@main
struct PenliftApp: App {
    @NSApplicationDelegateAdaptor(PenliftAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Penlift") {
            WorkspaceRootView()
                .environmentObject(model)
                // The reference layout is 1100 × 720 under the toolbar. Smaller windows
                // stack the inspector under the preview and scroll; the action bar,
                // the sidebar and Emergency Stop stay in place.
                .frame(minWidth: 820, idealWidth: 1100, minHeight: 560, idealHeight: 720)
        }
        .defaultSize(width: 1100, height: 720)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(after: .pasteboard) {
                Button("Paste Artwork") { model.pasteArtwork() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                Button("Export Inkscape Template…") { model.exportInkscapeTemplate() }
            }
        }
        .handlesExternalEvents(matching: ["penlift", "ta4host"])
    }
}

final class PenliftAppDelegate: NSObject, NSApplicationDelegate {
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
