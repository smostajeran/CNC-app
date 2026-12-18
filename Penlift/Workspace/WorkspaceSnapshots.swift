#if os(macOS)
import AppKit
import CNCCore
import SwiftUI

/// Draws the workspace screens to PNG files from fixture state, for comparing the
/// layout with the design at the reference size and in a small window.
///
/// The fixtures set model state directly. They never open a port, send a command,
/// or save anything, and the drawing they load is a generated test pattern.
@MainActor
enum WorkspaceSnapshots {
    static let reference = CGSize(width: 1100, height: 772)
    static let small = CGSize(width: 820, height: 612)
    /// The Settings window as it opens, and tall enough to show a whole pane.
    static let settings = CGSize(width: 820, height: 620)
    static let settingsWhole = CGSize(width: 820, height: 1500)

    static func render(into directory: URL) async -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("Cannot create \(directory.path): \(error)\n".utf8))
            return false
        }
        var ok = true
        // Every screen drawn here is also read the way an assistive app reads it.
        ScreenReading.switchOn()
        for fixture in WorkspaceFixtures.all + WorkspaceFixtures.studio {
            let model = fixture.build()
            ok = await write(model, "\(fixture.name)-1100x772", reference, directory) && ok
            if fixture.small {
                ok = await write(model, "\(fixture.name)-820x612", small, directory) && ok
            }
        }
        let rehearsal = WorkspaceFixtures.studioEditedByHand()
        for failure in rehearsal.failures {
            FileHandle.standardError.write(Data("Design studio rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if rehearsal.failures.isEmpty { print("design studio rehearsal passed") }
        let removal = WorkspaceFixtures.artworkRemovalRehearsal()
        for failure in removal {
            FileHandle.standardError.write(Data("Artwork removal rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if removal.isEmpty { print("artwork removal rehearsal passed") }
        let project = ProjectRehearsal.run()
        for failure in project {
            FileHandle.standardError.write(Data("Project rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if project.isEmpty { print("project rehearsal passed") }
        let knife = KnifeRehearsal.run()
        for failure in knife {
            FileHandle.standardError.write(Data("Knife rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if knife.isEmpty { print("knife rehearsal passed") }
        ok = await write(rehearsal.model, "\(rehearsal.name)-1100x772", reference, directory) && ok

        // Generate, driven against scripted replies: no key is read and nothing is sent.
        let generated = WorkspaceFixtures.generateStudio(key: nil) { _, _ in }
        let generate = await GenerateRehearsal.run(on: generated)
        for failure in generate {
            FileHandle.standardError.write(Data("Generate rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if generate.isEmpty { print("generate rehearsal passed") }
        generated.openStudio(.generate)
        ok = await write(generated, "s14-generate-placed-1100x772", reference, directory) && ok

        // Write, driven against scripted links and replies: nothing is fetched or sent.
        let written = WorkspaceFixtures.writeStudio { _ in }
        let writeFailures = await WriteRehearsal.run(on: written)
        for failure in writeFailures {
            FileHandle.standardError.write(Data("Write rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if writeFailures.isEmpty { print("write rehearsal passed") }
        written.write.source = .text
        written.write.typed = WriteSample.note + "\n" + WriteSample.long(paragraphs: 2)
        written.studioStartWriting()
        written.studioPlaceWriting()
        ok = await write(written, "w6-write-placed-1100x772", reference, directory) && ok

        // Filling in a form made here: nothing is read from disk.
        let formFailures = FormRehearsal.run(on: WorkspaceFixtures.formStudio { _ in })
        for failure in formFailures {
            FileHandle.standardError.write(Data("Form rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if formFailures.isEmpty { print("form rehearsal passed") }

        // The plotter setup, drawn at moments of its rehearsal against the simulated plotter.
        var setupDrawn = true
        let calibration = await CalibrationRehearsal.run { moment, model in
            let setup = PlotterSetupView()
                .environmentObject(model)
            setupDrawn = await write(
                AnyView(setup), "t05-setup-\(moment)-860x720",
                CGSize(width: 860, height: 720), directory
            ) && setupDrawn
        }
        ok = ok && setupDrawn
        for failure in calibration {
            FileHandle.standardError.write(Data("Calibration rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if calibration.isEmpty { print("calibration rehearsal passed") }
        if !calibration.contains(where: { $0.hasPrefix("resume: ") }) { print("resume rehearsal passed") }
        if !calibration.contains(where: { $0.hasPrefix("stop: ") }) { print("stop rehearsal passed") }
        if !calibration.contains(where: { $0.hasPrefix("pen: ") }) { print("pen seating rehearsal passed") }

        // Penlift with no plotter: the app against its own simulated plotter.
        let simulator = await SimulatorRehearsal.run()
        for failure in simulator {
            FileHandle.standardError.write(Data("Simulator rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if simulator.isEmpty { print("simulator rehearsal passed") }

        // The optional account: its rehearsal, then Settings in each of its states. Both
        // run against the reference service in memory; no keychain item is read.
        let account = await AccountRehearsal.run()
        for failure in account {
            FileHandle.standardError.write(Data("Account rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if account.isEmpty { print("account rehearsal passed") }
        let platformAccount = await PlatformAccountRehearsal.run()
        for failure in platformAccount {
            FileHandle.standardError.write(Data("Platform account rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if platformAccount.isEmpty { print("platform account rehearsal passed") }
        let penliftAI = await PenliftAIRehearsal.run()
        for failure in penliftAI {
            FileHandle.standardError.write(Data("Penlift AI rehearsal failed: \(failure)\n".utf8))
            ok = false
        }
        if penliftAI.isEmpty { print("penlift ai rehearsal passed") }
        for scene in await PenliftAIRehearsal.scenes() {
            ok = await write(scene.model, "\(scene.name)-1100x772", reference, directory) && ok
        }
        for scene in await AccountFixtures.scenes(for: .mac) {
            // The list of sections is always beside the pane in a Mac window.
            guard let section = scene.section else { continue }
            for (size, label) in [(settings, "820x620"), (settingsWhole, "whole-820x1500")] {
                let view = PenliftSettingsView(
                    account: scene.account, machine: scene.machine, compact: false, showing: section, loads: false
                )
                ok = await write(AnyView(view), "\(scene.name)-\(label)", size, directory) && ok
            }
        }
        print("screen reader pass read \(ScreenReading.answers) answers on \(ScreenReading.screens) screens")
        return ok
    }

    private static func write(_ model: AppModel, _ name: String, _ size: CGSize, _ directory: URL) async -> Bool {
        await write(AnyView(SnapshotFrame(model: model)), name, size, directory)
    }

    private static func write(_ view: AnyView, _ name: String, _ size: CGSize, _ directory: URL) async -> Bool {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        ScreenReading.attach(host)
        host.layoutSubtreeIfNeeded()
        // Let SwiftUI finish its first layout and draw pass.
        try? await Task.sleep(nanoseconds: 250_000_000)
        host.layoutSubtreeIfNeeded()

        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: directory.appendingPathComponent("\(name).png"))
            print("snapshot \(name).png")
            ScreenReading.read(host, screen: name)
            return true
        } catch {
            FileHandle.standardError.write(Data("Cannot write \(name).png: \(error)\n".utf8))
            return false
        }
    }
}

/// The workspace as it appears in a window, with a stand-in for the window toolbar.
private struct SnapshotFrame: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let inputs = model.workspaceInputs
        let tool = model.activeDeviceTool
        let chrome = Workspace.chrome(inputs, selected: model.sidebarStage)

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ProjectControls(model: model, showsName: false)
                // The window title: the project's name, and "Edited" while it has unsaved work.
                Text(model.projectTitle + (model.hasUnsavedChanges ? " — Edited" : ""))
                    .font(WS.font(15, .semibold))
                    .foregroundColor(WS.ink)
                Spacer()
                SimulatorMenu(model: model)
                ConnectionChip(badge: chrome.connection)
                WorkspaceEmergencyStop(enabled: chrome.emergencyStopEnabled) {}
            }
            .padding(.horizontal, 18)
            .frame(height: WS.toolbarHeight)
            .background(Color.white)
            .overlay(alignment: .bottom) {
                Rectangle().fill(WS.mist).frame(height: 1)
            }
            WorkspaceBody(
                chrome: chrome,
                tool: tool,
                screen: model.workspaceScreen,
                stopDialog: model.showStopConfirmation ? Workspace.stopConfirmation(inputs) : nil
            )
        }
        .environmentObject(model)
        .environment(\.colorScheme, .light)
    }
}
#endif
