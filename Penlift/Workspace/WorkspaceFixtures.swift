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
        Fixture(name: "p05-artwork-removed", small: true) {
            let model = withArtwork(connected(base()))
            model.perform(.removeArtwork)
            return model
        },
        Fixture(name: "p06-sketch-loaded") {
            let model = withSketch(connected(base()))
            model.useInkSketch()
            return model
        },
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
        Fixture(name: "p08-pen-pull-only") {
            let model = withArtwork(connected(base()))
            model.prepareTool = .penLayer
            if let id = model.activePenLayer?.id {
                model.updateLayer(id) {
                    $0.pen.strokeDirection = .pullOnly
                    $0.pen.pullDirection = .left
                }
            }
            return model
        },
        Fixture(name: "p09-knife") {
            let model = withArtwork(connected(base()))
            model.prepareTool = .penLayer
            if let id = model.activePenLayer?.id {
                model.updateLayer(id) { $0.pen.useKnife(for: .fabric) }
            }
            model.addKnifeTestCut()
            return model
        },
        Fixture(name: "p07-two-pens") {
            let model = twoPenDesign()
            model.useStudioDesign()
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
        Fixture(name: "k1-align-pen", small: true) { seatingPen { _ in } },
        Fixture(name: "k2-seat-pen") {
            seatingPen {
                $0.begin()
                $0.lowered()
            }
        },
        Fixture(name: "k3-judge-mark", small: true) {
            seatingPen {
                $0.begin()
                $0.lowered()
                _ = $0.confirmSeated(ticksAvailable: PenSeatSpot.maxTicks)
                $0.marked()
            }
        },
        Fixture(name: "k4-pen-change-seat") {
            let model = plotting(progress: 0.42)
            mutateRun(model) { $0.streamerReported(.waitingForPenChange, progress: 0.42, now: AppModel.now()) }
            model.status.state = "Hold:0"
            model.pauseLabel = "Fineliner 0.3 mm, blue"
            model.runSeatsPenAtChanges = true
            return model
        },
        // Penlift with no plotter: the simulated one, offline and part-way through a plot.
        Fixture(name: "n1-simulated-connect", small: true) {
            let model = base()
            model.realPlotterSetup = model.machine
            model.linkMedium = .simulated
            model.machine = .simulatedBachin3CTA4
            model.recomposePage()
            return model
        },
        Fixture(name: "n2-simulated-plotting", small: true) {
            let model = plotting(progress: 0.42)
            model.linkMedium = .simulated
            model.simulationSpeed = 4
            // The sheet holds what the pen has drawn so far: a little less than the plan
            // has sent, since the plotter reads ahead of its pen.
            if let job = model.runPreviewJob {
                var strokes: [[PlotPoint]] = []
                var at: PlotPoint?
                var open = false
                for command in job.split(atFraction: 0.36).0.commands {
                    switch command {
                    case .move(let point):
                        at = point
                        open = false
                    case .line(let point):
                        if open { strokes[strokes.count - 1].append(point) } else { strokes.append([at ?? point, point]) }
                        at = point
                        open = true
                    case .penChange:
                        open = false
                    }
                }
                model.simulatedInk = strokes
            }
            return model
        },
        Fixture(name: "m06-in-progress", small: true) { plotting(progress: 0.42) },
        Fixture(name: "m07-paused") { paused() },
        Fixture(name: "m09-pen-change") {
            let model = plotting(progress: 0.42)
            mutateRun(model) { $0.streamerReported(.waitingForPenChange, progress: 0.42, now: AppModel.now()) }
            model.status.state = "Hold:0"
            model.pauseLabel = "Fineliner 0.3 mm, blue"
            return model
        },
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
        Fixture(name: "rF-reconnecting") { interrupted(.reconnecting) },
        Fixture(name: "rG-plot-interrupted", small: true) { interrupted(.ready) },
        Fixture(name: "rH-find-home-to-resume") { interrupted(.needsHome) },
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
            model.stage = .prepare
            model.openTool(.inkCanvas)
            return model
        },
        Fixture(name: "t04-ink-sketch") {
            let model = withSketch(connected(base()))
            model.useInkSketch()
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
        Fixture(name: "s08-studio-handwriting", small: true) {
            let model = studioDesign("thank-you")
            let texts = model.studioElements.filter {
                if case .textBox = $0.kind { return true }
                return false
            }
            // One text in a joined script and the rest in a plain hand.
            for (index, text) in texts.enumerated() {
                model.studioSelect(text.id)
                model.studioSetFont(StrokeFontLibrary.resolve(index == 0 ? "EMS Allure" : "EMS Casual Hand"))
            }
            if let last = texts.last { model.studioSelect(last.id) }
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
        Fixture(name: "s09-studio-two-pens") {
            let model = twoPenDesign()
            model.studioShow(.text)
            return model
        },
        Fixture(name: "s10-generate-key") {
            generateStudio(key: nil) { _, _ in }
        },
        Fixture(name: "s15-generate-sign-in") {
            generateStudio(key: nil, account: ScriptedAccount()) { _, _ in }
        },
        Fixture(name: "s16-generate-no-sign-in-tool") {
            generateStudio(key: nil, account: ScriptedAccount(installed: false)) { _, _ in }
        },
        Fixture(name: "s17-generate-signing-in") {
            let account = ScriptedAccount()
            account.waits = true
            return generateStudio(key: nil, account: account) { _, session in
                session.signIn()
            }
        },
        Fixture(name: "s11-generate-idea") {
            generateStudio { _, session in
                session.idea = GenerateSample.idea
            }
        },
        Fixture(name: "s18-generate-thinking") {
            generateStudio { model, session in
                session.idea = GenerateSample.idea
                session.stage(
                    .working(characters: 0),
                    thought: "The lens goes in the middle, with the dimension lines in the fine pen.",
                    since: Date().addingTimeInterval(-95),
                    on: model.page
                )
            }
        },
        Fixture(name: "s12-generate-drawing") {
            generateStudio { model, session in
                session.idea = GenerateSample.idea
                let made = DesignStudio.generateRequest(idea: session.idea, style: session.style, on: model.page)
                let partial = GenerateSample.partial(0.45)
                session.stage(
                    .working(characters: partial.utf8.count),
                    sketch: try? GeneratedDesign.parse(reply: partial, request: made.request, complete: false),
                    on: model.page
                )
            }
        },
        Fixture(name: "s13-generate-result") {
            generateStudio { model, session in
                session.idea = GenerateSample.idea
                let made = DesignStudio.generateRequest(idea: session.idea, style: session.style, on: model.page)
                if let design = try? GeneratedDesign.parse(reply: GenerateSample.reply, request: made.request) {
                    session.stage(.result(design), on: model.page)
                }
            }
        },
        Fixture(name: "w1-write-words") {
            writeStudio { session in
                session.typed = WriteSample.note
            }
        },
        Fixture(name: "w2-write-video-link") {
            writeStudio { session in
                session.source = .link
                session.link = "https://youtu.be/jNQXAC9IVRw"
                session.summarise = true
                session.show(WriteSession.videoNotice)
            }
        },
        Fixture(name: "w3-write-summarising") {
            writeStudio { session in
                session.source = .link
                session.link = "https://example.com/seating"
                session.summarise = true
                session.stage(
                    .summarising(characters: 0),
                    thought: "Picking out the two points that matter", since: Date().addingTimeInterval(-41)
                )
            }
        },
        Fixture(name: "w4-write-review") {
            writeStudio { session in
                session.summarise = true
                session.stage(.review, draft: WriteSample.long(paragraphs: 9), summary: false)
            }
        },
        Fixture(name: "w5-write-no-claude") {
            writeStudio { session in
                session.source = .pdf
                session.summarise = true
                session.show(WriteSession.needsClaude)
            }
        },
        Fixture(name: "f1-form-choose") {
            formStudio { _ in }
        },
        Fixture(name: "f2-form-filling") {
            formStudio { model in
                model.formOpen(pdf: FormSample.pdf(), name: FormSample.name)
                guard let fields = model.page.form?.fields, fields.count == 3 else { return }
                model.formFill(fields[0], with: "Sasan Mostajeran")
                model.formFill(fields[1], with: "Mornings suit me best, and I can bring my own pens.")
                model.formMark(fields[2], true)
                model.formWords = "18 December"
                model.studioSelect(nil)
            }
        },
        Fixture(name: "f4-form-on-the-bed") {
            let model = formStudio { model in
                model.formOpen(pdf: FormSample.pdf(), name: FormSample.name)
                guard let fields = model.page.form?.fields, fields.count == 3 else { return }
                model.formFill(fields[0], with: "Sasan Mostajeran")
                model.formMark(fields[2], true)
            }
            model.useStudioDesign()
            return model
        },
        Fixture(name: "f3-form-picture") {
            formStudio { model in
                model.formOpen(picture: FormSample.picture(width: 500, height: 707), name: "Scan of a form")
                model.formTool = .tick
            }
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
        return (
            "s07-studio-edited-by-hand",
            model,
            StudioRehearsal.run(on: model) + StudioRehearsal.picture() + StudioRehearsal.letterings()
        )
    }

    /// The studio's Generate panel on an empty A4 sheet with a fine pen and a broad one.
    /// Requests are answered from a script and the key is held in memory, so a fixture
    /// reads no keychain and reaches no network.
    static func generateStudio(
        key: String? = "sk-ant-fixture-not-a-real-key",
        account: ClaudeAccount? = nil,
        _ arrange: (AppModel, GenerateSession) -> Void
    ) -> AppModel {
        let model = connected(base())
        model.addPenLayer()
        if let id = model.selectedLayerID {
            model.updateLayer(id) {
                $0.pen.name = "Marker"
                $0.pen.tipWidthMm = 0.7
            }
        }
        model.selectedLayerID = model.page.penLayers.first?.id
        model.openStudio(.generate)
        model.generate.use(store: MemoryKeyStore(key: key), transport: ScriptedTransport(), account: account)
        arrange(model, model.generate)
        return model
    }

    /// The design studio on its Form panel.
    static func formStudio(_ arrange: (AppModel) -> Void) -> AppModel {
        let model = connected(base())
        model.openStudio(.form)
        arrange(model)
        return model
    }

    /// The design studio on its Write panel, with links and replies scripted.
    static func writeStudio(_ arrange: (WriteSession) -> Void) -> AppModel {
        let model = connected(base())
        model.generate.use(store: MemoryKeyStore(key: nil), transport: ScriptedTransport())
        model.write.use(fetcher: ScriptedFetcher())
        model.openStudio(.write)
        arrange(model.write)
        return model
    }

    /// The thank-you card with its heading on a second, broader pen.
    static func twoPenDesign() -> AppModel {
        let model = studioDesign("thank-you")
        if let heading = model.studioElements.first(where: {
            if case .textBox = $0.kind { return true }
            return false
        }) {
            model.studioSelect(heading.id)
            model.studioMoveSelectionToNewPen()
            if let id = model.selectedLayerID {
                model.updateLayer(id) {
                    $0.pen.name = "Marker"
                    $0.pen.tipWidthMm = 0.7
                }
            }
        }
        return model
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
        // No work store: a fixture never autosaves over, reopens or remembers real projects.
        let model = AppModel(workStore: nil)
        // Screens that are about the pen's height switch this back on.
        model.requiresPenSeating = false
        model.machine = .ta4
        // The fixture plotter homes every axis to its low end and makes that corner
        // machine zero, so its machine positions are bed millimetres.
        model.machine.homingDirInvertMask = 7
        model.machine.homingForcesOrigin = true
        model.ports = []
        model.selectedPort = nil
        model.bridgeAddress = ""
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

    /// A generated squiggle on the ink canvas, drawn inside the sheet of paper.
    private static func withSketch(_ model: AppModel) -> AppModel {
        let sheet = model.sheetOnBed
        let width = min(sheet.width, model.machine.travelX - sheet.minX)
        let height = min(sheet.height, model.machine.travelY - sheet.minY)
        var strokes: [InkDocument.Stroke] = []
        for row in 0..<3 {
            let baseline = sheet.minY + height * (0.3 + 0.2 * Double(row))
            let samples = (0...60).map { step -> InkDocument.Sample in
                let t = Double(step) / 60
                return InkDocument.Sample(
                    x: sheet.minX + width * (0.15 + 0.7 * t),
                    y: baseline + height * 0.06 * sin(t * .pi * Double(4 + row)),
                    pressure: 0.35 + 0.5 * t
                )
            }
            strokes.append(InkDocument.Stroke(samples: samples))
        }
        model.inkDocument = InkDocument(travelX: model.machine.travelX, travelY: model.machine.travelY, strokes: strokes)
        return model
    }

    /// Removes artwork and puts it back, for each kind of artwork, and checks the model
    /// after every step. Returns what went wrong; empty when every step did what it should.
    static func artworkRemovalRehearsal() -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        let drawing = withArtwork(connected(base()))
        let elements = drawing.page.elements
        let signature = drawing.plotSignature
        check(drawing.workspaceScreen.bar.buttons.contains { $0.action == .removeArtwork && $0.enabled },
              "Prepare offers no enabled Remove with artwork loaded")
        drawing.perform(.removeArtwork)
        check(drawing.artworkSummary == nil, "artwork is still loaded after Remove")
        check(drawing.page.elements.isEmpty, "the page still has elements after Remove")
        check(drawing.effectiveStage == .prepare && drawing.activeDeviceTool == nil, "Remove did not return to Prepare")
        check(drawing.workspaceScreen.bar.buttons.allSatisfy { $0.action != .runPreflight },
              "preflight is still offered with no artwork")
        check(drawing.removedArtwork?.elements == elements, "the removed artwork was not kept for Undo")
        drawing.restoreRemovedArtwork()
        check(drawing.page.elements == elements, "Undo did not put the drawing back")
        check(drawing.plotSignature == signature, "the restored drawing would plot differently")
        check(drawing.removedArtwork == nil, "Undo is still offered after it was used")

        // Loading other artwork withdraws the offer to undo an earlier removal.
        drawing.perform(.removeArtwork)
        drawing.importArtwork(text: testPatternSVG, name: "Second.svg", isSVG: true, url: nil)
        check(drawing.removedArtwork == nil, "Undo is still offered after new artwork was loaded")
        drawing.restoreRemovedArtwork()
        check(drawing.page.elements.first?.name == "Second.svg", "a stale Undo replaced the new artwork")

        let file = connected(base())
        file.importArtwork(
            text: "G21\nG90\nG0 Z5\nG0 X10 Y10\nG1 Z0 F1500\nG1 X40 Y10 F3000\nG1 X40 Y30\nG0 Z5\n",
            name: "Lines.gcode",
            isSVG: false,
            url: nil
        )
        check(file.artworkSummary?.isGCodeFile == true, "the G-code file did not load")
        let loaded = file.fileArtwork
        file.perform(.removeArtwork)
        check(file.artworkSummary == nil && file.fileArtwork == nil, "the G-code file is still loaded after Remove")
        file.restoreRemovedArtwork()
        check(file.fileArtwork == loaded, "Undo did not put the G-code file back")

        let sketch = withSketch(connected(base()))
        sketch.useInkSketch()
        check(sketch.page.elements.count == 1 && sketch.canEditInkSketch, "Use sketch did not put one sketch on the page")
        sketch.openTool(.inkCanvas)
        check(sketch.activeDeviceTool == .inkCanvas && sketch.sidebarStage == .prepare,
              "the ink canvas did not open as part of Prepare")
        sketch.useInkSketch()
        check(sketch.page.elements.count == 1, "using the sketch again left two sketches on the page")
        sketch.perform(.removeArtwork)
        check(sketch.artworkSummary == nil && !sketch.inkDocument.strokes.isEmpty,
              "Remove should take the sketch off the page and keep it on the ink canvas")

        // A plot in progress owns the artwork.
        let busy = plotting(progress: 0.42)
        busy.perform(.removeArtwork)
        check(busy.artworkSummary != nil, "Remove took artwork away during a plot")

        let studio = studioDesign("thank-you")
        check(studio.effectiveStage == .prepare, "the studio did not open as part of Prepare")
        studio.studioClearDesign()
        check(studio.page.elements.isEmpty, "Clear all left elements on the paper")
        studio.studioUndo()
        check(!studio.page.elements.isEmpty, "Undo did not bring the cleared design back")
        return failures
    }

    /// Preflight passed and the pen in the clamp is somewhere on the way to being seated.
    private static func seatingPen(_ steps: (inout PenSeating) -> Void) -> AppModel {
        let model = readyToFrame()
        model.requiresPenSeating = true
        var seating = PenSeating()
        steps(&seating)
        model.penSeating = seating
        model.penSeatedKey = model.penSeatKey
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

    /// A plot that lost its link at 42%, at one of the points on its way to going on.
    private static func interrupted(_ offer: ResumeOffer) -> AppModel {
        let model = plotting(progress: 0.42)
        model.reachesPlotterAgainByItself = false
        let reason = NetworkLinkError.closedByPeer.localizedDescription
        model.connectionState = .fault(reason)
        model.workspaceConnectionChanged(.fault(reason))
        if let parse = model.runParse, let gcode = model.plotGCode {
            let confirmed = Int(0.42 * Double(model.runLineCount))
            if let point = PlotResumePoint.find(in: parse, confirmedLines: confirmed, sentLines: confirmed + 6) {
                model.interruptedPlot = InterruptedPlot(
                    gcode: gcode, point: point, signature: model.plotSignature,
                    redrawFrom: parse.plottedFraction(ackedLines: point.lineIndex), offsetAtStart: nil
                )
            }
        }
        guard offer != .reconnecting else { return model }
        model.connectionState = .connected
        model.controllerResponded = true
        model.status.state = offer == .needsHome ? "Alarm" : "Idle"
        model.status.wpos.z = model.machine.penUpZ
        model.machine.homingEnabled = true
        // Found home again is the plain way to "ready" without a live plotter.
        model.xyHomedThisSession = offer == .ready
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
