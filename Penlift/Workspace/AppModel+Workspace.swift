import CNCCore
import Foundation
import UniformTypeIdentifiers

/// Tools reached from the sidebar's Device tools group, and the artwork editors.
enum DeviceTool: String, Identifiable {
    case moveCalibrate
    case advanced
    case compose
    case inkCanvas
    case design

    var id: String { rawValue }
}

/// What Remove took off the page, so Undo can put it back.
struct RemovedArtwork: Equatable {
    var name: String
    var elements: [PageElement]
    var fileArtwork: FileArtwork?
    var jobURL: URL?
}

/// A G-code file opened as artwork. It plots at the coordinates written in it.
struct FileArtwork: Equatable {
    var name: String
    var gcode: String
    var job: PlotJob
    var drawBounds: PlotBounds?
    var dependsOnStartXY: Bool
}

extension AppModel {
    /// Longer than a full-bed homing cycle at the slowest seek rate.
    static let longestExpectedQuiet: TimeInterval = 90

    static func now() -> TimeInterval {
        Date().timeIntervalSinceReferenceDate
    }

    // MARK: - State for the workspace screens

    var linkState: LinkState {
        switch connectionState {
        case .disconnected: return .offline
        case .connecting: return .connecting
        case .connected: return controllerQuiet ? .notResponding : .connected
        case .fault(let message): return .fault(message)
        }
    }

    private var visibleElements: [PageElement] {
        let visibleLayers = Set(page.layers.filter(\.visible).map(\.id))
        return page.elements.filter { $0.visible && visibleLayers.contains($0.layerID) }
    }

    /// Layers that will actually plot, in plotting order.
    var plotLayers: [PageLayer] {
        let used = Set(visibleElements.map(\.layerID))
        return page.layers
            .filter { $0.visible && used.contains($0.id) }
            .sorted { $0.order < $1.order }
    }

    func itemCount(inLayer id: UUID) -> Int {
        visibleElements.filter { $0.layerID == id }.count
    }

    /// The layer the pen tool edits.
    var activePenLayer: PageLayer? {
        let pens = page.penLayers
        if let id = selectedLayerID, let match = pens.first(where: { $0.id == id }) {
            return match
        }
        return plotLayers.first ?? pens.first
    }

    var isGCodeArtwork: Bool {
        fileArtwork != nil && !pageHasVisiblePlotContent
    }

    var artworkSummary: ArtworkSummary? {
        if let file = fileArtwork, !pageHasVisiblePlotContent {
            return ArtworkSummary(fileName: file.name, isGCodeFile: true)
        }
        guard pageHasVisiblePlotContent else { return nil }
        let layers = plotLayers
        let elements = visibleElements
        return ArtworkSummary(
            fileName: elements.count == 1 ? elements[0].name : page.name,
            layers: layers.map { PenLayerSummary(name: $0.name, penName: $0.pen.name, passes: $0.pen.passes) },
            selectedLayerIndex: layers.firstIndex { $0.id == activePenLayer?.id } ?? 0
        )
    }

    /// The G-code a plot would stream: the composed page, or the opened G-code file.
    var plotGCode: String? {
        if pageHasVisiblePlotContent { return composedPage?.gcode }
        return fileArtwork?.gcode
    }

    private var busyElsewhere: Bool {
        busyReason != nil && !(run?.isActive ?? false)
    }

    private var machineReadyForMotion: Bool {
        isConnected && !controllerQuiet && controllerResponded && !isAlarm && motorsPowerConfirmed
            && xyHomedThisSession && machine.softLimitsSetForPlotting && !busyElsewhere
    }

    var workspaceInputs: WorkspaceInputs {
        var inputs = WorkspaceInputs()
        inputs.link = linkState
        inputs.medium = linkMedium
        inputs.host = hostDevice
        if !isConnected {
            inputs.portLabel = linkTargetLabel
        }
        inputs.controllerResponded = isConnected && controllerResponded
        inputs.motorPowerConfirmed = motorsPowerConfirmed
        inputs.alarm = isConnected && isAlarm
        inputs.unlocking = isUnlocking
        inputs.homed = xyHomedThisSession
        inputs.softLimitsEnabled = machine.softLimitsEnabled
        inputs.softLimitsBlockPen = machine.softLimitsBlockPenLift
        inputs.busyElsewhere = busyElsewhere
        inputs.preparingStream = preparingStream
        if isConnected, controllerResponded {
            inputs.penRaised = status.wpos.z >= (machine.penUpZ + machine.penDownZ) / 2
        }
        inputs.bedWidthMm = machine.travelX
        inputs.bedHeightMm = machine.travelY
        inputs.artwork = artworkSummary
        inputs.sheet = SheetSummary(
            name: page.format.name,
            widthMm: page.format.widthMm,
            heightMm: page.format.heightMm,
            originX: page.bedOriginX,
            originY: page.bedOriginY
        )
        inputs.fit = artworkFit
        inputs.jobIssues = jobIssues
        inputs.machineIssues = machineIssues
        inputs.framed = frameGate.isSatisfied(for: plotSignature)
        inputs.paperOriginConfirmed = paperOriginConfirmed
        inputs.run = run
        inputs.pauseLabel = pauseLabel
        inputs.resume = resumeOffer
        inputs.penSeat = penSeatPhase
        inputs.penSeatingInUse = requiresPenSeating
        inputs.penSeatNote = penSeating.note
        inputs.seatingKnife = seatingKnife
        inputs.pauseSeatsPen = runSeatsPenAtChanges
        return inputs
    }

    /// The stage on screen. A running job pins the workspace to the stage that controls it.
    var effectiveStage: WorkspaceStage {
        Workspace.lockedStage(workspaceInputs) ?? stage
    }

    var activeDeviceTool: DeviceTool? {
        Workspace.lockedStage(workspaceInputs) == nil ? deviceTool : nil
    }

    /// The stage the sidebar marks as current. The artwork tools are part of Prepare;
    /// the device tools belong to no stage.
    var sidebarStage: WorkspaceStage? {
        switch activeDeviceTool {
        case .none: return effectiveStage
        case .some(.design), .some(.inkCanvas), .some(.compose): return .prepare
        case .some(.moveCalibrate), .some(.advanced): return nil
        }
    }

    var workspaceScreen: WorkspaceScreen {
        let inputs = workspaceInputs
        switch Workspace.lockedStage(inputs) ?? stage {
        case .connect: return Workspace.connect(inputs)
        case .prepare: return Workspace.prepare(inputs, tool: prepareTool)
        case .check: return Workspace.check(inputs)
        case .plot: return Workspace.plot(inputs)
        }
    }

    /// Where the plotter last said the pen is, in bed millimetres. Nil when that is not live.
    var liveHeadPosition: PlotPoint? {
        guard linkState == .connected, controllerResponded, let bed = bedPosition else { return nil }
        return PlotPoint(x: bed.x, y: bed.y)
    }

    /// Where the head is in bed millimetres, measured from the homed corner: the plotter's
    /// work position, the coordinates jobs are sent in and the paper origin is stored in.
    ///
    /// Not the machine position. On a stock GRBL build that runs from minus the travel up
    /// to zero, and only a build that makes home machine zero counts up from the corner.
    var bedPosition: SIMD3<Double>? {
        status.hasReliableWorkOffset ? status.wpos : nil
    }

    private var usesRelativeArtworkStart: Bool {
        isGCodeArtwork && fileArtwork?.dependsOnStartXY == true
    }

    private var relativeArtworkStart: SIMD3<Double>? {
        guard usesRelativeArtworkStart, linkState == .connected, controllerResponded else { return nil }
        return bedPosition
    }

    /// The running job split at the last acknowledged line.
    var runPreviewParts: (done: PlotJob, remaining: PlotJob)? {
        guard let run, run.kind == .plot, let job = runPreviewJob, let parse = runParse else { return nil }
        if run.phase == .completed { return (job, PlotJob(commands: [])) }
        let acked = Int((run.progress * Double(runLineCount)).rounded(.down))
        return job.split(atFraction: parse.plottedFraction(ackedLines: acked))
    }

    // MARK: - Navigation

    func select(stage next: WorkspaceStage) {
        guard Workspace.lockedStage(workspaceInputs) == nil else { return }
        deviceTool = nil
        stage = next
        if next == .prepare { prepareTool = .overview }
        if next == .check {
            requestStatus()
            refreshJobCheck()
        }
    }

    func openTool(_ tool: DeviceTool) {
        guard Workspace.lockedStage(workspaceInputs) == nil else { return }
        if tool == .inkCanvas {
            inkDocument.travelX = machine.travelX
            inkDocument.travelY = machine.travelY
        }
        // The artwork tools are part of Prepare, and close back to it.
        if tool == .inkCanvas || tool == .compose {
            stage = .prepare
            prepareTool = .overview
        }
        deviceTool = tool
    }

    func openPrepare(_ tool: PrepareTool) {
        guard Workspace.lockedStage(workspaceInputs) == nil else { return }
        deviceTool = nil
        stage = .prepare
        prepareTool = tool
    }

    func openCheck() {
        guard Workspace.lockedStage(workspaceInputs) == nil else { return }
        deviceTool = nil
        stage = .check
        requestStatus()
        refreshJobCheck()
    }

    func perform(_ action: WorkspaceAction) {
        switch action {
        case .useSimulatedPlotter:
            useSimulatedPlotter()
        case .useRealPlotter:
            useRealPlotter()
        case .refreshCables:
            refreshPorts()
        case .connect:
            reconnect()
        case .checkMachine:
            probe()
            requestStatus()
        case .confirmMotorPower:
            confirmMotorsPowered(true)
        case .unlock:
            unlock()
        case .openArtwork, .chooseFile, .replaceArtwork:
            chooseArtworkFile()
        case .removeArtwork:
            removeArtwork()
        case .checkMovement, .openMoveCalibrate:
            openTool(.moveCalibrate)
        case .runPreflight, .goToCheck:
            openCheck()
        case .adjustPlacement:
            openPrepare(.placement)
        case .penSettings:
            openPrepare(.penLayer)
        case .backToPlacement:
            openPrepare(hasPlaceableArtwork ? .placement : .overview)
        case .homeXY:
            confirmHomeXY = true
        case .setPaperOrigin:
            setPaperCornerHere()
        case .chooseArtwork, .backToArtwork:
            openPrepare(.overview)
        case .framePlotArea:
            framePlotArea()
        case .stopFramePass, .retryStop:
            stopRun()
        case .startPlot:
            startPlot()
        case .alignPen:
            alignPen()
        case .penAlreadySeated:
            penAlreadySeated()
        case .penIsSeated:
            penIsSeated()
        case .cancelPenSeating:
            cancelPenSeating()
        case .markTooFaint:
            judgeSeatMark(.tooFaint)
        case .markTooHeavy:
            judgeSeatMark(.tooHeavy)
        case .markLooksGood:
            judgeSeatMark(.good)
        case .goToConnect:
            select(stage: .connect)
        case .requestStop:
            requestStop()
        case .holdPlot:
            holdPlot()
        case .resumePlot:
            resumePlot()
        case .returnToPreflight:
            run = nil
            runParse = nil
            runPreviewJob = nil
            openCheck()
        case .checkConnection:
            checkConnection()
        case .resumeInterruptedPlot:
            resumeInterruptedPlot()
        case .homeForResume:
            homeForResume()
        case .prepareAnotherPlot:
            run = nil
            runParse = nil
            runPreviewJob = nil
            openPrepare(.overview)
        }
    }

    // MARK: - Artwork

    var hasPlaceableArtwork: Bool {
        pageHasVisiblePlotContent
    }

    /// The element the placement fields edit: the selection, or the newest visible element.
    var placementTarget: PageElement? {
        let elements = visibleElements
        if let id = selectedElementID, let match = elements.first(where: { $0.id == id }) {
            return match
        }
        return elements.max { $0.zOrder < $1.zOrder }
    }

    static var artworkContentTypes: [UTType] {
        var types: [UTType] = [.svg, .plainText]
        for ext in ["gcode", "nc", "ngc", "gc", "tap"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }

    func chooseArtworkFile() {
        guard Workspace.lockedStage(workspaceInputs) == nil else { return }
        FileDialogs.open(
            types: Self.artworkContentTypes,
            message: "Choose an SVG or G-code file to plot."
        ) { [weak self] url in
            self?.openArtwork(url: url)
        }
    }

    func openArtwork(url: URL) {
        guard url.isFileURL, Workspace.lockedStage(workspaceInputs) == nil else { return }
        // A file opened in place from Files is readable only inside this access.
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        if Self.projectFileExtensions.contains(ext) {
            openProject(at: url)
            return
        }
        if ext == "ta4ink" || (ext == "json" && url.lastPathComponent.contains("ink")) {
            loadInkDocument(url: url)
            openTool(.inkCanvas)
            return
        }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            lastError = "Penlift could not read \(url.lastPathComponent) as text."
            return
        }
        let isSVG = ext == "svg" || text.contains("<svg")
        if importArtwork(text: text, name: url.lastPathComponent, isSVG: isSVG, url: url) {
            rememberRecent(url)
        }
    }

    func pasteArtwork() {
        guard Workspace.lockedStage(workspaceInputs) == nil else { return }
        guard let raw = Platform.clipboardText else {
            lastError = "The clipboard has no SVG or G-code text to paste."
            return
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            lastError = "The clipboard has no SVG or G-code text to paste."
            return
        }
        let isSVG = text.contains("<svg")
        importArtwork(text: text, name: isSVG ? "Clipboard.svg" : "Clipboard.gcode", isSVG: isSVG, url: nil)
    }

    /// Replaces the artwork with one drawing and opens Prepare. Undo restores the previous page.
    @discardableResult
    func importArtwork(text: String, name: String, isSVG: Bool, url: URL?) -> Bool {
        guard Workspace.lockedStage(workspaceInputs) == nil else { return false }
        if isSVG {
            let layerID = page.layers.first { $0.id == selectedLayerID && $0.visible }?.id
                ?? page.layers.filter(\.visible).sorted { $0.order < $1.order }.first?.id
                ?? page.defaultLayerID
            var element = PageElement(name: name, kind: .svg(text), xMm: 0, yMm: 0, layerID: layerID, zOrder: 1)
            guard let bounds = ArtworkPlacement.boundsOnSheet(of: element, profile: machine) else {
                lastError = "Penlift found no paths to plot in \(name)."
                return false
            }
            // Keep the drawing at its true size. Centre it when it fits; otherwise leave it
            // at the margin so the overflow is visible and can be fixed in placement.
            if bounds.width <= page.format.widthMm, bounds.height <= page.format.heightMm {
                element = ArtworkPlacement.centered(element, on: page.format, profile: machine)
            } else {
                let margin = page.editor.marginMm
                element = ArtworkPlacement.moving(element, lowerLeftTo: margin, margin, profile: machine)
            }
            checkpointDocument()
            page.elements = [element]
            fileArtwork = nil
            jobURL = nil
            stopFileWatch()
            selectElement(element.id)
        } else {
            let normalized = GCodeNormalizer.normalizePenCommands(text, profile: machine)
            let parse = GCodeParser.parse(
                normalized.text,
                defaultFeed: machine.drawFeed,
                defaultRapid: machine.jogFeed
            )
            guard !parse.plotJob.commands.isEmpty else {
                lastError = "Penlift found no moves to plot in \(name)."
                return false
            }
            if normalized.substitutions > 0 {
                console.append("--- Normalized \(normalized.substitutions) pen M3/M5/SM03 → Z moves ---")
            }
            checkpointDocument()
            page.elements = []
            selectElement(nil)
            fileArtwork = FileArtwork(
                name: name,
                gcode: normalized.text,
                job: parse.plotJob.simplified(),
                drawBounds: parse.plotJob.drawBounds,
                dependsOnStartXY: parse.dependsOnStartXY
            )
            jobName = name
            jobURL = url
            stopFileWatch()
        }
        paperOriginConfirmed = false
        run = nil
        runParse = nil
        runPreviewJob = nil
        recomposePage()
        openPrepare(.overview)
        return true
    }

    /// Puts the ink sketch on the page and opens Prepare. A sketch already on the page
    /// is replaced by this one and the rest of the design stays; otherwise the sketch
    /// replaces whatever was loaded.
    func useInkSketch() {
        guard Workspace.lockedStage(workspaceInputs) == nil else { return }
        guard !inkDocument.strokes.isEmpty else {
            lastError = "Draw at least one stroke on the ink canvas first."
            return
        }
        checkpointDocument()
        if pageHasInkSketch {
            page.elements.removeAll { $0.isInkSketch }
        } else {
            page.elements = []
        }
        fileArtwork = nil
        jobURL = nil
        stopFileWatch()
        addInkToPage()
        if let id = selectedElementID, let index = page.elements.firstIndex(where: { $0.id == id }) {
            page.elements[index].name = "Sketch"
        }
        paperOriginConfirmed = false
        openPrepare(.overview)
    }

    private var pageHasInkSketch: Bool {
        page.elements.contains { $0.isInkSketch }
    }

    /// The sketch on the page is still on the ink canvas, so it can be reopened there.
    var canEditInkSketch: Bool {
        pageHasInkSketch && !inkDocument.strokes.isEmpty
    }

    /// Where the sheet of paper lies on the bed, in bed millimetres.
    var sheetOnBed: PlotBounds {
        PlotBounds(
            minX: page.bedOriginX,
            minY: page.bedOriginY,
            maxX: page.bedOriginX + page.format.widthMm,
            maxY: page.bedOriginY + page.format.heightMm
        )
    }

    // MARK: - Removing artwork

    /// Takes the artwork off the page and returns to choosing artwork. The paper, the
    /// pen layers and the paper origin stay as they are. `restoreRemovedArtwork` undoes it.
    func removeArtwork() {
        guard Workspace.lockedStage(workspaceInputs) == nil, let summary = artworkSummary else { return }
        studioFlush()
        let removed = RemovedArtwork(
            name: summary.displayName,
            elements: page.elements,
            fileArtwork: fileArtwork,
            jobURL: jobURL
        )
        checkpointDocument()
        page.elements = []
        selectElement(nil)
        studioDrawingID = nil
        studioDrawingActive = false
        fileArtwork = nil
        jobURL = nil
        stopFileWatch()
        // A finished run belongs to the artwork that was plotted.
        run = nil
        runParse = nil
        runPreviewJob = nil
        recomposePage()
        removedArtwork = removed
        openPrepare(.overview)
    }

    /// Puts back what `removeArtwork` took off, unless other artwork has been loaded since.
    func restoreRemovedArtwork() {
        guard let removed = removedArtwork else { return }
        removedArtwork = nil
        guard Workspace.lockedStage(workspaceInputs) == nil, artworkSummary == nil else { return }
        checkpointDocument()
        page.elements = removed.elements
        fileArtwork = removed.fileArtwork
        jobURL = removed.jobURL
        if let file = removed.fileArtwork { jobName = file.name }
        recomposePage()
        openPrepare(.overview)
    }

    /// Recomputes what the workspace shows about the artwork. Called after every page change.
    func refreshWorkspaceArtwork() {
        // Once there is artwork again, an earlier removal can no longer be undone.
        if removedArtwork != nil, pageHasVisiblePlotContent || fileArtwork != nil {
            removedArtwork = nil
        }
        if pageHasVisiblePlotContent {
            if fileArtwork != nil { fileArtwork = nil }
            if let composed = composedPage {
                artworkPreview = composed.job.simplified()
                artworkDrawBounds = composed.job.drawBounds
            } else {
                // The composer rejects a page that overflows; draw it anyway so the
                // overflow can be seen and fixed.
                let placed = ArtworkPlacement.placedJob(page: page, profile: machine)
                artworkPreview = placed?.simplified()
                artworkDrawBounds = placed?.drawBounds
            }
            placementBounds = placementTarget.flatMap {
                ArtworkPlacement.boundsOnSheet(of: $0, profile: machine)
            }
        } else if let file = fileArtwork {
            if let start = relativeArtworkStart {
                let parse = GCodeParser.parse(
                    file.gcode, defaultFeed: machine.drawFeed, defaultRapid: machine.jogFeed, start: start
                )
                artworkPreview = parse.plotJob.simplified()
                artworkDrawBounds = parse.plotJob.drawBounds
            } else {
                artworkPreview = file.job
                artworkDrawBounds = file.drawBounds
            }
            placementBounds = nil
        } else {
            artworkPreview = nil
            artworkDrawBounds = nil
            placementBounds = nil
        }
        artworkFit = ArtworkPlacement.fit(drawBounds: artworkDrawBounds, page: page, profile: machine)
        plotSignature = workspacePlotSignature
        refreshJobCheck()
    }

    private var workspacePlotSignature: String {
        var parts = [
            String(plotGCode?.hashValue ?? 0),
            "\(page.format.widthMm)x\(page.format.heightMm)",
            "\(page.bedOriginX),\(page.bedOriginY)",
            "\(machine.penUpZ),\(machine.penDownZ)",
        ]
        if let start = relativeArtworkStart {
            parts.append(String(format: "%.3f,%.3f", start.x, start.y))
            parts.append(String(format: "%.3f,%.3f", status.mpos.x - start.x, status.mpos.y - start.y))
        }
        return parts.joined(separator: "|")
    }

    private func refreshRelativeArtworkPlacement() {
        guard usesRelativeArtworkStart, run?.isActive != true, plotSignature != workspacePlotSignature else { return }
        frameGate.invalidate()
        refreshWorkspaceArtwork()
    }

    /// Blocking preflight findings, split into those about the job and those about the
    /// plotter's reported state. A running job is left alone: the controller is busy with
    /// it by definition, and that must not be recorded as a finding that outlives the run.
    func refreshJobCheck() {
        guard !(run?.isActive ?? false) else { return }
        var issues: [String] = []
        var machineFindings: [String] = []
        if pageHasVisiblePlotContent, hasBlockingTextOverflow {
            issues.append("Text does not fit its box. Resolve the overflow in Compose before plotting.")
        }
        if let gcode = plotGCode {
            lastMachineReady = machineReadyForMotion
            // With a ready machine, check against its live position and work offset too.
            let report = lastMachineReady
                ? assessJobPreflight(gcode: gcode, paperBounds: page.pageBoundsOnBed)
                : JobPreflight.assess(gcode: gcode, profile: machine, workZeroKnown: true)
            let errors = report.issues.filter { $0.severity == .error }
            issues += errors.filter { $0.scope == .job }.map(\.message)
            machineFindings = errors.filter { $0.scope == .machine }.map(\.message)
            // Warnings do not block the job; they are kept in the console for whoever
            // has to explain an alarm later.
            let warnings = report.issues.filter { $0.severity == .warning }.map(\.message)
            for warning in warnings where !notedJobWarnings.contains(warning) {
                console.append("--- Note: \(warning) ---")
                notedJobWarnings.append(warning)
            }
        }
        if issues != jobIssues { jobIssues = issues }
        if machineFindings != machineIssues { machineIssues = machineFindings }
    }

    // MARK: - Placement on the sheet

    private func updatePlacement(_ transform: (PageElement) -> PageElement) {
        guard Workspace.lockedStage(workspaceInputs) == nil,
              let target = placementTarget,
              let index = page.elements.firstIndex(where: { $0.id == target.id }) else { return }
        let updated = transform(target)
        guard updated != target else { return }
        checkpointDocument()
        page.elements[index] = updated
        recomposePage()
    }

    /// Moves the artwork so its lower-left corner is `x`,`y` millimetres from the paper origin.
    /// The paper origin's own position on the bed is not touched.
    func setPlacementPosition(x: Double? = nil, y: Double? = nil) {
        guard let bounds = placementBounds else { return }
        let profile = machine
        updatePlacement {
            ArtworkPlacement.moving($0, lowerLeftTo: x ?? bounds.minX, y ?? bounds.minY, profile: profile)
        }
    }

    func setPlacementScale(percent: Double) {
        guard let bounds = placementBounds, percent.isFinite else { return }
        let profile = machine
        updatePlacement { element in
            var scaled = element
            scaled.scale = min(max(percent / 100, 0.01), 100)
            return ArtworkPlacement.moving(scaled, lowerLeftTo: bounds.minX, bounds.minY, profile: profile)
        }
    }

    func setPlacementRotation(degrees: Double) {
        guard let bounds = placementBounds, degrees.isFinite else { return }
        let profile = machine
        updatePlacement { element in
            var rotated = element
            rotated.rotationDegrees = degrees
            guard let turned = ArtworkPlacement.boundsOnSheet(of: rotated, profile: profile) else { return element }
            // Turn the drawing about its own centre.
            return ArtworkPlacement.moving(
                rotated,
                lowerLeftTo: bounds.minX + (bounds.width - turned.width) / 2,
                bounds.minY + (bounds.height - turned.height) / 2,
                profile: profile
            )
        }
    }

    func centerArtworkOnSheet() {
        let format = page.format
        let profile = machine
        updatePlacement { ArtworkPlacement.centered($0, on: format, profile: profile) }
    }

    func fitArtworkToSheet() {
        let format = page.format
        let margin = page.editor.marginMm
        let profile = machine
        updatePlacement { ArtworkPlacement.fitted($0, to: format, marginMm: margin, profile: profile) }
    }

    // MARK: - Frame pass and plot

    /// Traces the drawing's outline with the pen raised. Refused until the artwork fits.
    func framePlotArea() {
        refreshRelativeArtworkPlacement()
        refreshJobCheck()
        guard Workspace.canFrame(workspaceInputs), let bounds = artworkDrawBounds else { return }
        let start = relativeArtworkStart.map { PlotPoint(x: $0.x, y: $0.y) }
        let frame = JobPreflight.frameGCode(bounds: bounds, profile: machine, returnTo: start)
        let signature = plotSignature
        lastError = nil
        frameGate.invalidate()
        startStream(gcode: frame) { [weak self] _ in
            guard let self else { return }
            self.frameSignatureInFlight = signature
            self.runParse = nil
            self.runPreviewJob = nil
            self.beginRun(.frame, estimatedTotal: nil)
        }
    }

    /// Starts the plot. Refused until a frame pass has finished for this exact job.
    func startPlot() {
        refreshRelativeArtworkPlacement()
        refreshJobCheck()
        guard Workspace.canStart(workspaceInputs), let gcode = plotGCode else { return }
        lastError = nil
        let batchPageID = queuedBatchPageID
        startStream(gcode: gcode, paperBounds: page.pageBoundsOnBed) { [weak self] parse in
            guard let self else { return }
            // The next plot, on the next sheet, needs its own frame pass.
            self.frameGate.invalidate()
            self.frameSignatureInFlight = nil
            self.runParse = parse
            self.runPreviewJob = parse.plotJob.simplified()
            // A composed page waits at each pen change with the lift at the seating
            // height; a G-code file leaves the pen wherever its own lines put it.
            self.runSeatsPenAtChanges = self.pageHasVisiblePlotContent
            self.runGCode = gcode
            self.runLineCount = self.runner.streamer.lines.count
            self.beginRun(.plot, estimatedTotal: parse.estimatedSeconds > 1 ? parse.estimatedSeconds : nil,
                          batchPageID: batchPageID)
            self.deviceTool = nil
            self.stage = .plot
        }
    }

    private func beginRun(_ kind: RunKind, estimatedTotal: TimeInterval?, batchPageID: UUID? = nil) {
        let now = Self.now()
        run = PlotRun(kind: kind, estimatedTotal: estimatedTotal, now: now, batchPageID: batchPageID)
        linkWatchdog.arm(now: now)
        showStopConfirmation = false
    }

    /// Hold: pause the carriage. The job stays loaded and can resume.
    func holdPlot() {
        guard run?.canHold == true else { return }
        pauseJob()
    }

    func resumePlot() {
        guard run?.canResume == true else { return }
        showStopConfirmation = false
        resumeJob()
    }

    /// Stop asks first. A moving plot is held while the question is on screen.
    func requestStop() {
        guard let current = run, current.canRequestStop else { return }
        if current.kind == .frame {
            stopRun()
            return
        }
        if current.phase == .running {
            pauseJob()
        }
        showStopConfirmation = true
    }

    /// Stop: end the run. It shows as stopped only once the controller acknowledges.
    func stopRun() {
        guard var current = run, current.canRequestStop else { return }
        showStopConfirmation = false
        switch runner.streamer.state {
        case .running, .paused, .waitingForPenChange:
            break
        default:
            return
        }
        current.stopRequested(now: Self.now())
        run = current
        penChangeMessage = nil
        runner.stop()
    }

    func reconnect() {
        if !isConnected, connectionState != .disconnected, connectionState != .connecting {
            disconnect()
        }
        connect()
    }

    /// Closes and reopens the port. Nothing is sent to a plotter whose state is unknown.
    func checkConnection() {
        guard !(run?.isActive ?? false) else { return }
        disconnect()
        refreshPorts()
        if linkTargetLabel != nil { connect() }
        deviceTool = nil
        stage = .connect
    }

    // MARK: - Events from the device layer

    func workspaceStreamReported(_ state: StreamerState, progress: Double) {
        guard var current = run, current.isActive else { return }
        current.streamerReported(state, progress: progress, now: Self.now())
        run = current
        switch current.phase {
        case .completed:
            if current.kind == .frame, let signature = frameSignatureInFlight {
                frameGate.framePassCompleted(for: signature)
            }
            frameSignatureInFlight = nil
            showStopConfirmation = false
        case .connectionLost:
            workspaceLinkDropped(portOpen: true)
        case .faulted:
            frameSignatureInFlight = nil
            frameGate.invalidate()
            showStopConfirmation = false
        default:
            break
        }
    }

    func workspaceStopResolved(_ outcome: StopOutcome) {
        guard var current = run else { return }
        current.stopResolved(outcome, now: Self.now())
        run = current
        guard case .acknowledged(let alarm) = outcome else { return }
        frameGate.invalidate()
        frameSignatureInFlight = nil
        penChangeMessage = nil
        if alarm {
            // A reset that raised an alarm may have lost steps.
            xyHomedThisSession = false
            awaitingHomeCompletion = false
        } else {
            raisePenAfterStop()
        }
        requestStatus()
    }

    /// A stop holds the plotter where it is and resets it, so the pen stays where it was:
    /// when it was drawing, down on the sheet. Once the plotter has acknowledged the stop
    /// and is taking moves again, the pen is lifted clear. A locked plotter takes no move;
    /// the Plot screen says the pen may still be down.
    private func raisePenAfterStop() {
        do {
            try coordinator.penUp(machine)
        } catch {
            lastError = "The plot stopped, but the pen could not be raised: \(error.localizedDescription) "
                + "Raise it in Move & calibrate before you move the sheet."
        }
    }

    func workspaceHeardStatus(_ status: GRBLStatus) {
        linkWatchdog.heardFromController(now: Self.now())
        if !controllerResponded {
            controllerResponded = true
            // Read `$$` once per connection so soft limits and travel are the controller's
            // own values, not ones remembered from an earlier session. Nothing is reset.
            if !(run?.isActive ?? false), !coordinator.isJobActive {
                refreshControllerSettingsLight()
            }
        }
        if controllerQuiet { controllerQuiet = false }
        interruptedPlotHeard(status)
        refreshRelativeArtworkPlacement()
        if var current = run, case .holding(confirmed: false) = current.phase {
            current.controllerReported(state: status.state)
            if current != run { run = current }
        }
        // A finding about the plotter's state (for example no work offset reported yet)
        // clears itself as soon as a later report resolves it.
        if machineReadyForMotion != lastMachineReady || !machineIssues.isEmpty {
            refreshJobCheck()
        }
    }

    func workspaceConnectionChanged(_ state: GRBLConnectionState) {
        switch state {
        case .connected:
            linkWatchdog.arm(now: Self.now())
        case .fault:
            workspaceLinkDropped(portOpen: false)
        case .disconnected:
            linkWatchdog.disarm()
            controllerResponded = false
            controllerQuiet = false
        case .connecting:
            break
        }
    }

    /// The plotter went away mid-session. Keep the last reported progress; send nothing.
    func workspaceLinkDropped(portOpen: Bool) {
        if preparingStream {
            clearPendingStart()
            runner.abandonKeepingProgress()
        }
        if var current = run, current.isActive {
            // Read how far the plot got before the stream is let go.
            let plan = current.kind == .plot ? interruptedPlotNow() : nil
            current.linkLost(portOpen: portOpen, now: Self.now())
            run = current
            runner.abandonKeepingProgress()
            interruptedPlot = plan
        } else if var current = run {
            current.linkLost(portOpen: portOpen, now: Self.now())
            if current != run { run = current }
        } else if coordinator.isJobActive {
            runner.abandonKeepingProgress()
        }
        showStopConfirmation = false
        frameGate.invalidate()
        frameSignatureInFlight = nil
        penChangeMessage = nil
        // Neither motor power nor position can be assumed after a dropped link.
        motorsPowerConfirmed = false
        xyHomedThisSession = false
        awaitingHomeCompletion = false
        if portOpen {
            controllerQuiet = true
        } else {
            controllerResponded = false
        }
    }

    /// The port is being closed on purpose.
    func workspaceLinkClosed() {
        if var current = run, current.isActive {
            current.linkLost(portOpen: false, now: Self.now())
            run = current
        }
        showStopConfirmation = false
        frameGate.invalidate()
        frameSignatureInFlight = nil
        linkWatchdog.disarm()
        controllerResponded = false
        controllerQuiet = false
    }

    func workspaceEmergencyStopped() {
        if var current = run, current.isActive {
            current.emergencyStopped(now: Self.now())
            run = current
        }
        showStopConfirmation = false
        frameGate.invalidate()
        frameSignatureInFlight = nil
    }

    // MARK: - Leaving and returning to the screen (iPhone and iPad)

    /// The app is about to be suspended. A suspended app cannot stream, watch the link
    /// or send a stop, so nothing is left moving unattended: a plot is held, to be
    /// resumed deliberately, and a frame pass is ended.
    func appMovedToBackground() {
        // iOS can end the app while it is off screen, without a chance to ask about saving.
        performAutosave()
        if preparingStream { halt() }
        if let current = run, current.isActive {
            if current.kind == .frame {
                stopRun()
                noticeTitle = "Frame pass stopped"
                motionWarning = "Penlift stopped the frame pass when it left the screen. Frame the plot area again."
            } else if current.phase == .running {
                pauseJob()
                noticeTitle = "Plot held"
                motionWarning = "Penlift held the plot when it left the screen. Check the plotter, then resume."
            }
        }
        // Silence while suspended says nothing about the link.
        linkWatchPaused = true
        linkWatchdog.disarm()
    }

    func appReturnedToForeground() {
        linkWatchPaused = false
        quietAllowedSince = nil
        guard isConnected else { return }
        linkWatchdog.arm(now: Self.now())
        requestStatus()
    }

    /// Runs twice a second while the port is open.
    func workspaceTick() {
        guard !linkWatchPaused else { return }
        let now = Self.now()
        if var current = run, current.isActive {
            current.tick(now: now)
            run = current
        }
        // Homing and the firmware check hold the line; silence then is expected, but
        // not for ever: a homing cycle that never reports back is a lost plotter too.
        if awaitingHomeCompletion || isUnlocking || busyReason == .probing {
            let since = quietAllowedSince ?? now
            quietAllowedSince = since
            // Homing reports its own failure to finish; the link is judged after that.
            let allowed = awaitingHomeCompletion
                ? max(Self.longestExpectedQuiet, Self.homingTimeout + 20)
                : Self.longestExpectedQuiet
            if now - since < allowed {
                linkWatchdog.arm(now: now)
                return
            }
        } else {
            quietAllowedSince = nil
        }
        guard linkWatchdog.hasExpired(now: now) else { return }
        if run?.isActive == true || coordinator.isJobActive {
            workspaceLinkDropped(portOpen: true)
        } else if !controllerQuiet {
            controllerQuiet = true
        }
    }
}
