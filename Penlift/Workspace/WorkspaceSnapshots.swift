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

    private struct Fixture {
        let name: String
        /// Also drawn at the small window size.
        var small = false
        let build: @MainActor () -> AppModel
    }

    static func render(into directory: URL) async -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("Cannot create \(directory.path): \(error)\n".utf8))
            return false
        }
        var ok = true
        for fixture in fixtures {
            let model = fixture.build()
            ok = await write(model, "\(fixture.name)-1100x772", reference, directory) && ok
            if fixture.small {
                ok = await write(model, "\(fixture.name)-820x612", small, directory) && ok
            }
        }
        return ok
    }

    private static func write(_ model: AppModel, _ name: String, _ size: CGSize, _ directory: URL) async -> Bool {
        let host = NSHostingView(rootView: SnapshotFrame(model: model))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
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
            return true
        } catch {
            FileHandle.standardError.write(Data("Cannot write \(name).png: \(error)\n".utf8))
            return false
        }
    }

    // MARK: - Fixtures

    private static let fixtures: [Fixture] = [
        Fixture(name: "m01-connect-offline", small: true) { base() },
        Fixture(name: "rA-motor-power-unconfirmed") { connected(base(), powered: false) },
        Fixture(name: "m02-connect-ready") { connected(base()) },
        Fixture(name: "p01-choose-artwork") {
            let model = connected(base())
            model.stage = .prepare
            return model
        },
        Fixture(name: "m03-artwork-loaded", small: true) { withArtwork(connected(base())) },
        Fixture(name: "p02-placement", small: true) {
            let model = withArtwork(connected(base()))
            model.prepareTool = .placement
            return model
        },
        Fixture(name: "p03-paper-origin") {
            let model = withArtwork(connected(base()))
            model.prepareTool = .paperOrigin
            return model
        },
        Fixture(name: "p04-pen-layer") {
            let model = withArtwork(connected(base()))
            model.prepareTool = .penLayer
            return model
        },
        Fixture(name: "rB-artwork-outside-paper") {
            let model = withArtwork(connected(base()))
            model.setPlacementPosition(x: 215)
            model.stage = .check
            model.refreshJobCheck()
            return model
        },
        Fixture(name: "m04-frame-required", small: true) { readyToFrame() },
        Fixture(name: "m05-ready-to-plot") {
            let model = readyToFrame()
            model.frameGate.framePassCompleted(for: model.plotSignature)
            return model
        },
        Fixture(name: "m06-in-progress", small: true) { plotting(progress: 0.42) },
        Fixture(name: "m07-paused") { paused() },
        Fixture(name: "rD-stop-confirmation", small: true) {
            let model = paused()
            model.showStopConfirmation = true
            return model
        },
        Fixture(name: "rC-connection-lost") {
            let model = plotting(progress: 0.42)
            model.connectionState = .fault("The USB serial port closed.")
            model.workspaceConnectionChanged(.fault("The USB serial port closed."))
            return model
        },
        Fixture(name: "rE-stopped") {
            let model = paused()
            mutateRun(model) {
                $0.stopRequested(now: AppModel.now())
                $0.stopResolved(.acknowledged(alarm: false), now: AppModel.now() + 2)
            }
            model.frameGate.invalidate()
            return model
        },
        Fixture(name: "m08-complete") {
            let model = plotting(progress: 0.42)
            let remaining = model.run?.remaining ?? 0
            mutateRun(model) { $0.streamerReported(.completed, progress: 1, now: AppModel.now() + remaining) }
            model.status.state = "Idle"
            return model
        },
    ]

    private static func base() -> AppModel {
        let model = AppModel()
        model.machine = .ta4
        model.page = PageDocument()
        model.selectedLayerID = model.page.defaultLayerID
        model.ports = []
        model.selectedPort = nil
        model.pendingAutosaveRecovery = nil
        model.showAutosaveRecoveryAlert = false
        model.recomposePage()
        return model
    }

    private static func connected(_ model: AppModel, powered: Bool = true) -> AppModel {
        let port = SerialPortInfo(path: "/dev/cu.usbserial-fixture", name: "usbserial-fixture")
        model.ports = [port]
        model.selectedPort = port.path
        model.connectionState = .connected
        model.controllerResponded = true
        var status = GRBLStatus()
        status.state = "Idle"
        status.wpos.z = model.machine.penUpZ
        status.mpos.z = model.machine.penUpZ
        // A real controller reports its work offset; without it preflight refuses the job.
        status.sawMPos = true
        status.sawWPos = true
        status.sawWCO = true
        model.status = status
        if powered {
            model.motorsPowerConfirmed = true
            model.xyHomedThisSession = true
            model.workZeroKnown = true
            model.machine.softLimitsEnabled = true
        }
        return model
    }

    private static func withArtwork(_ model: AppModel) -> AppModel {
        model.importArtwork(text: testPatternSVG, name: "Test pattern.svg", isSVG: true, url: nil)
        return model
    }

    private static func readyToFrame() -> AppModel {
        let model = withArtwork(connected(base()))
        model.paperOriginConfirmed = true
        model.stage = .check
        model.refreshJobCheck()
        return model
    }

    private static func plotting(progress: Double) -> AppModel {
        let model = readyToFrame()
        guard let gcode = model.plotGCode else { return model }
        let parse = GCodeParser.parse(
            gcode,
            defaultFeed: model.machine.drawFeed,
            defaultRapid: model.machine.jogFeed
        )
        model.runParse = parse
        model.runPreviewJob = parse.plotJob.simplified()
        model.runLineCount = GCodeStreamer.normalize(gcode).count
        // The run uses the app's own clock, started far enough back to match the progress.
        let now = AppModel.now()
        var run = PlotRun(kind: .plot, estimatedTotal: parse.estimatedSeconds, now: now - parse.estimatedSeconds * progress)
        run.streamerReported(.running, progress: progress, now: now)
        run.tick(now: now)
        model.run = run
        model.stage = .plot
        model.status.state = "Run"
        if let head = model.runPreviewParts?.done.previewPoints.last {
            model.status.mpos.x = head.x
            model.status.mpos.y = head.y
            model.status.wpos.x = head.x
            model.status.wpos.y = head.y
        }
        return model
    }

    private static func paused() -> AppModel {
        let model = plotting(progress: 0.42)
        mutateRun(model) {
            $0.streamerReported(.paused, progress: 0.42, now: AppModel.now())
            $0.controllerReported(state: "Hold:0")
        }
        model.status.state = "Hold:0"
        return model
    }

    private static func mutateRun(_ model: AppModel, _ change: (inout PlotRun) -> Void) {
        guard var run = model.run else { return }
        change(&run)
        model.run = run
    }

    /// Five wobbling rings, 104 × 111 mm. Stands in for a user's drawing.
    private static let testPatternSVG: String = {
        var path = ""
        for ring in 0..<5 {
            let radius = 14.0 + Double(ring) * 9.0
            for step in 0...48 {
                let angle = Double(step) / 48 * 2 * Double.pi
                let wobble = 1 + 0.12 * sin(angle * 6 + Double(ring))
                let x = 60 + radius * wobble * cos(angle)
                let y = 60 + radius * wobble * sin(angle)
                path += String(format: "%@%.2f %.2f ", step == 0 ? "M" : "L", x, y)
            }
            path += "Z "
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" width="120mm" height="120mm" viewBox="0 0 120 120">\
        <path d="\(path)" fill="none" stroke="black"/></svg>
        """
    }()
}

/// The workspace as it appears in a window, with a stand-in for the window toolbar.
private struct SnapshotFrame: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let inputs = model.workspaceInputs
        let tool = model.activeDeviceTool
        let chrome = Workspace.chrome(inputs, selected: tool == nil ? model.effectiveStage : nil)

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Penlift")
                    .font(WS.font(15, .semibold))
                    .foregroundColor(WS.ink)
                Spacer()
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
