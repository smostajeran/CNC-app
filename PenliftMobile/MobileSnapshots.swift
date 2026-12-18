import CNCCore
import SwiftUI
import UIKit

/// Draws the workspace screens to PNG files at iPhone and iPad sizes, from the same
/// fixture state as the Mac snapshots, for checking the layouts without each device.
///
/// Started with `--render-snapshots`. The files go to `Documents/snapshots` in the
/// app's container; a `RESULT` file is written last. The fixtures never open a
/// connection, send a command, or save anything.
@MainActor
enum MobileSnapshots {
    struct Screen {
        let name: String
        let size: CGSize
        /// The safe-area insets of a device of this size, drawn as padding.
        let insets: EdgeInsets
        let host: HostDevice
    }

    static let screens: [Screen] = [
        Screen(
            name: "iphone-portrait-393x852",
            size: CGSize(width: 393, height: 852),
            insets: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0),
            host: .iPhone
        ),
        // Tall enough to show a whole stage, which on a phone scrolls.
        Screen(
            name: "iphone-whole-stage-393x1700",
            size: CGSize(width: 393, height: 1700),
            insets: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0),
            host: .iPhone
        ),
        Screen(
            name: "iphone-landscape-852x393",
            size: CGSize(width: 852, height: 393),
            insets: EdgeInsets(top: 0, leading: 59, bottom: 21, trailing: 59),
            host: .iPhone
        ),
        Screen(
            name: "ipad-portrait-820x1180",
            size: CGSize(width: 820, height: 1180),
            insets: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
            host: .iPad
        ),
        Screen(
            name: "ipad-landscape-1180x820",
            size: CGSize(width: 1180, height: 820),
            insets: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
            host: .iPad
        ),
    ]

    static var requested: Bool {
        CommandLine.arguments.contains("--render-snapshots")
    }

    static func render() async -> Bool {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("snapshots", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            print("Cannot create \(directory.path): \(error)")
            return false
        }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else {
            print("No window scene to draw in")
            return false
        }

        var ok = true
        var models = (WorkspaceFixtures.all + WorkspaceFixtures.tools + WorkspaceFixtures.studio).map {
            (name: $0.name, model: $0.build())
        }
        let rehearsal = WorkspaceFixtures.studioEditedByHand()
        for failure in rehearsal.failures {
            print("Design studio rehearsal failed: \(failure)")
            ok = false
        }
        if rehearsal.failures.isEmpty { print("design studio rehearsal passed") }
        let removal = WorkspaceFixtures.artworkRemovalRehearsal()
        for failure in removal {
            print("Artwork removal rehearsal failed: \(failure)")
            ok = false
        }
        if removal.isEmpty { print("artwork removal rehearsal passed") }
        models.append((name: rehearsal.name, model: rehearsal.model))

        for (name, model) in models {
            for screen in screens {
                model.hostDevice = screen.host
                let safe = CGSize(
                    width: screen.size.width - screen.insets.leading - screen.insets.trailing,
                    height: screen.size.height - screen.insets.top - screen.insets.bottom
                )
                let view = SnapshotScreen(insets: screen.insets) {
                    MobileWorkspace(model: model, compact: WS.isCompact(safe), short: WS.isShort(safe))
                }
                ok = await write(view, "\(name)-\(screen.name)", screen.size, scene, directory) && ok
            }
        }

        // The plotter setup opens in a sheet; draw its two layouts directly.
        let setupModel = WorkspaceFixtures.tools[0].build()
        for (screen, sizeClass) in [(screens[0], UserInterfaceSizeClass.compact), (screens[3], .regular)] {
            let view = SnapshotScreen(insets: screen.insets) {
                PlotterSetupView()
                    .environmentObject(setupModel)
                    .environment(\.horizontalSizeClass, sizeClass)
            }
            ok = await write(view, "t04-plotter-setup-\(screen.name)", screen.size, scene, directory) && ok
        }

        // The setup again, at moments of its rehearsal against the simulated plotter.
        var setupDrawn = true
        let calibration = await CalibrationRehearsal.run { moment, model in
            for (screen, sizeClass) in [(screens[0], UserInterfaceSizeClass.compact), (screens[3], .regular)] {
                let view = SnapshotScreen(insets: screen.insets) {
                    PlotterSetupView()
                        .environmentObject(model)
                        .environment(\.horizontalSizeClass, sizeClass)
                }
                setupDrawn = await write(
                    view, "t05-setup-\(moment)-\(screen.name)", screen.size, scene, directory
                ) && setupDrawn
            }
        }
        ok = ok && setupDrawn
        for failure in calibration {
            print("Calibration rehearsal failed: \(failure)")
            ok = false
        }
        if calibration.isEmpty { print("calibration rehearsal passed") }

        // The optional account: its rehearsal, then Settings in each of its states, as the
        // sheet an iPhone shows and as the wider one an iPad shows. Both run against the
        // reference service in memory; no keychain item is read.
        let account = await AccountRehearsal.run()
        for failure in account {
            print("Account rehearsal failed: \(failure)")
            ok = false
        }
        if account.isEmpty { print("account rehearsal passed") }
        let platformAccount = await PlatformAccountRehearsal.run()
        for failure in platformAccount {
            print("Platform account rehearsal failed: \(failure)")
            ok = false
        }
        if platformAccount.isEmpty { print("platform account rehearsal passed") }
        let none = EdgeInsets()
        let sheets: [(platform: DevicePlatform, name: String, size: CGSize, compact: Bool)] = [
            (.iphone, "iphone-393x852", CGSize(width: 393, height: 852), true),
            (.iphone, "iphone-whole-393x1900", CGSize(width: 393, height: 1900), true),
            (.ipad, "ipad-sheet-712x1000", CGSize(width: 712, height: 1000), false),
        ]
        for sheet in sheets {
            for state in await AccountFixtures.scenes(for: sheet.platform) {
                // A wide sheet always has the list of sections beside the pane.
                if state.section == nil, !sheet.compact { continue }
                let view = SnapshotScreen(insets: none) {
                    PenliftSettingsView(
                        account: state.account, machine: state.machine, compact: sheet.compact,
                        showing: state.section, loads: false, close: {}
                    )
                }
                ok = await write(view, "\(state.name)-\(sheet.name)", sheet.size, scene, directory) && ok
            }
        }

        let result = directory.appendingPathComponent("RESULT")
        try? Data((ok ? "ok" : "failed").utf8).write(to: result)
        return ok
    }

    private static func write<Content: View>(
        _ view: Content,
        _ name: String,
        _ size: CGSize,
        _ scene: UIWindowScene,
        _ directory: URL
    ) async -> Bool {
        let host = UIHostingController(rootView: view)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        // Let SwiftUI finish its first layout and draw pass.
        try? await Task.sleep(nanoseconds: 300_000_000)
        host.view.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let bounds = CGRect(origin: .zero, size: size)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            if !host.view.drawHierarchy(in: bounds, afterScreenUpdates: true) {
                host.view.layer.render(in: context.cgContext)
            }
        }
        window.isHidden = true
        window.rootViewController = nil

        guard let png = image.pngData() else {
            print("Cannot encode \(name).png")
            return false
        }
        do {
            try png.write(to: directory.appendingPathComponent("\(name).png"))
            print("snapshot \(name).png")
            return true
        } catch {
            print("Cannot write \(name).png: \(error)")
            return false
        }
    }
}

/// A screen with the safe-area insets of the device it stands in for.
private struct SnapshotScreen<Content: View>: View {
    let insets: EdgeInsets
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(insets)
            // The top bar's white runs up behind the status bar on a device.
            .background(alignment: .top) {
                Color.white.frame(height: insets.top)
            }
            .background(WS.window)
            .environment(\.colorScheme, .light)
            .ignoresSafeArea()
    }
}

/// What the window shows while the snapshots are drawn.
struct MobileSnapshotRunner: View {
    var body: some View {
        Text("Drawing snapshots…")
            .task {
                let ok = await MobileSnapshots.render()
                exit(ok ? 0 : 1)
            }
    }
}
