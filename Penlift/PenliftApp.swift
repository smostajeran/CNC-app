import SwiftUI

@main
struct PenliftApp: App {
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
