import CNCCore
import Foundation

/// Model states for drawing the workspace screens without a plotter: the main flow,
/// the Prepare tools and the recovery states.
///
/// The fixtures set model state directly. They never open a port, send a command,
/// or save anything, and the drawing they load is a generated test pattern.
@MainActor
enum WorkspaceFixtures {
    struct Fixture {
        let name: String
        /// Also drawn at the small window size on the Mac.
        var small = false
        let build: @MainActor () -> AppModel
    }

    static let all: [Fixture] = [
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
            let reason = model.linkMedium == .usb
                ? "The USB serial port closed."
                : NetworkLinkError.closedByPeer.localizedDescription
            model.connectionState = .fault(reason)
            model.workspaceConnectionChanged(.fault(reason))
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

    /// The device tools, which the workspace screens above do not open.
    static let tools: [Fixture] = [
        Fixture(name: "t01-move-and-calibrate") {
            let model = connected(base())
            model.openTool(.moveCalibrate)
            return model
        },
        Fixture(name: "t02-advanced") {
            let model = connected(base())
            model.openTool(.advanced)
            return model
        },
        Fixture(name: "t03-ink-canvas") {
            let model = connected(base())
            model.openTool(.inkCanvas)
            return model
        },
    ]

    /// The design studio: an empty sheet, a template being edited, and each way of adding to it.
    static let studio: [Fixture] = [
        Fixture(name: "s01-studio-templates", small: true) {
            let model = connected(base())
            model.openStudio(.templates)
            return model
        },
        Fixture(name: "s02-studio-text", small: true) {
            let model = studioDesign("thank-you")
            if let text = model.studioElements.first(where: {
                if case .textBox = $0.kind { return true }
                return false
            }) {
                model.studioSelect(text.id)
            }
            model.studioShow(.text)
            return model
        },
        Fixture(name: "s03-studio-graphics") {
            let model = studioDesign("birthday")
            model.studioShow(.graphics)
            if let star = DesignGraphics.graphic(id: "shape.star") ?? DesignGraphics.all.first {
                model.studioAddGraphic(star)
            }
            return model
        },
        Fixture(name: "s04-studio-draw") {
            let model = connected(base())
            model.openStudio(.draw)
            for row in 0..<3 {
                let stroke = (0...60).map { step -> PlotPoint in
                    let t = Double(step) / 60
                    return PlotPoint(
                        x: 50 + t * 190,
                        y: 150 - Double(row) * 40 + 14 * sin(t * 4 * Double.pi + Double(row))
                    )
                }
                model.studioAddStroke(stroke)
            }
            return model
        },
        Fixture(name: "s05-studio-picture") {
            let model = studioDesign("sign")
            model.studioShow(.picture)
            return model
        },
        Fixture(name: "s06-studio-paper") {
            let model = studioDesign("place-card")
            model.studioShow(.page)
            return model
        },
    ]

    /// A template edited by `StudioRehearsal`, with the steps that went wrong there and
    /// in reading and tracing a picture.
    static func studioEditedByHand() -> (name: String, model: AppModel, failures: [String]) {
        let model = studioDesign("thank-you")
        model.studioShow(.text)
        return ("s07-studio-edited-by-hand", model, StudioRehearsal.run(on: model) + StudioRehearsal.picture())
    }

    private static func studioDesign(_ templateID: String) -> AppModel {
        let model = connected(base())
        model.openStudio(.templates)
        if let template = DesignTemplates.template(id: templateID) ?? DesignTemplates.all.first {
            model.studioApplyTemplate(template)
        }
        return model
    }

    private static func base() -> AppModel {
        let model = AppModel()
        model.machine = .ta4
        model.page = PageDocument()
        model.selectedLayerID = model.page.defaultLayerID
        model.ports = []
        model.selectedPort = nil
        model.bridgeAddress = ""
        model.pendingAutosaveRecovery = nil
        model.showAutosaveRecoveryAlert = false
        model.recomposePage()
        return model
    }

    private static func connected(_ model: AppModel, powered: Bool = true) -> AppModel {
        if model.linkMedium == .usb {
            let port = SerialPortInfo(path: "/dev/cu.usbserial-fixture", name: "usbserial-fixture")
            model.ports = [port]
            model.selectedPort = port.path
        } else {
            model.bridgeAddress = "192.168.4.1:23"
        }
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
