import Foundation
import Combine
import CNCCore
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var ports: [SerialPortInfo] = []
    @Published var selectedPort: String?
    /// How this device reaches the controller: a USB serial port, or a serial bridge on the network.
    @Published var linkMedium: LinkMedium = .usb
    /// The device named in the workspace copy.
    @Published var hostDevice: HostDevice = .mac
    /// Address of the plotter's network serial bridge, as typed. Used when `linkMedium` is `.network`.
    @Published var bridgeAddress: String = ""
    @Published var baudRate: Int = 115_200
    @Published var connectionState: GRBLConnectionState = .disconnected
    @Published var status = GRBLStatus()
    @Published var console: [String] = []
    @Published var machine = MachineProfile.ta4
    @Published var jogStep: Double = 10
    @Published var jobText: String = ""
    @Published var jobName: String = "Untitled"
    @Published var jobURL: URL?
    @Published var previewJob: PlotJob?
    @Published var streamProgress: Double = 0
    @Published var streamState: StreamerState = .idle
    @Published var lastError: String?
    @Published var recentJobs: [String] = []
    @Published var watchJobFile: Bool = false
    @Published var textInput: String = "Hello TA-4"
    @Published var textHeightMm: Double = 12
    @Published var penChangeMessage: String?
    @Published var inkDocument = InkDocument()
    @Published var showInkCanvas: Bool = false
    @Published var showCalibrationWizard: Bool = false {
        didSet {
            guard showCalibrationWizard != oldValue else { return }
            if showCalibrationWizard {
                do {
                    try coordinator.beginCalibrating()
                    // The wizard shows results itself; start it without an old one.
                    calibrationNote = nil
                } catch {
                    lastError = error.localizedDescription
                    showCalibrationWizard = false
                }
            } else {
                coordinator.endCalibrating()
                // Errors were shown inside the wizard; don't raise one again as an alert.
                lastError = nil
            }
        }
    }
    @Published var calibrationNote: String?
    /// A command that waits for the plotter's answer is running. Names it for the UI.
    @Published var controllerTask: String?
    /// `$$` has been read from the plotter on this connection, so the profile's
    /// direction, homing and limit values are the plotter's own.
    @Published var controllerSettingsRead = false
    /// Counts the steps/mm corrections the plotter has confirmed.
    @Published var scaleCorrectionsConfirmed = 0
    @Published var motionWarning: String?
    /// Title for the top status banner (`motionWarning`). Empty when cleared.
    @Published var noticeTitle: String = "Check power"
    @Published var confirmFactoryReset = false
    @Published var firmwareAssessment = FirmwareAssessment.assess(buildInfo: "")
    @Published var lastProbeBanner: String = ""
    /// What the plotter's `$I` and `$$` said about its travel, as last read on this
    /// connection. Nil until they have been read.
    @Published var firmwareSummary: String?
    /// Session flag: user confirmed regulated 12 V + controller POWER LED for calibration.
    @Published var motorsPowerConfirmed = false
    /// True while Unlock recovery is in flight (soft-reset briefly reports Alarm — suppress nag).
    @Published var isUnlocking = false
    /// X/Y successfully homed on this USB connection. Cleared after E-Stop / disconnect.
    @Published var xyHomedThisSession = false
    /// Homing is running. The plotter sends no status reports until it ends.
    var awaitingHomeCompletion = false
    /// How long the homing cycle may take before it is reported as not finishing.
    static let homingTimeout: TimeInterval = 240

    @Published var showDiagnostics = false
    @Published var workZeroKnown = false
    @Published var svgPlacement: SVGPlacementMode = .originalSize
    @Published var svgOffsetX = 0.0
    @Published var svgOffsetY = 0.0
    @Published var preflightReport: JobPreflightReport?
    @Published var busyReason: MachineBusyReason?
    @Published var allowStartDespiteWarnings = false

    // Page & Batch Composer
    @Published var page = PageDocument()
    @Published var selectedElementID: UUID?
    @Published var selectedElementIDs: Set<UUID> = []
    @Published var selectedLayerID: UUID?
    @Published var composedPage: ComposedPage?
    /// Off by default — serpentine/nearest-neighbor reorder can look like flipped letters.
    @Published var optimizePaths = false
    @Published var batch = BatchDocument()
    @Published var csvHeaders: [String] = []
    @Published var newTextContent = ""
    @Published var newTextHeight = 10.0
    @Published var projectURL: URL?
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var canvasZoom: Double = 1
    @Published var showTravelPaths = true
    @Published var plotOnlySelectedLayer = false
    @Published var pendingAutosaveRecovery: PenliftProject?
    @Published var showAutosaveRecoveryAlert = false

    // Plot workspace
    @Published var stage: WorkspaceStage = .connect
    @Published var prepareTool: PrepareTool = .overview
    @Published var deviceTool: DeviceTool? {
        didSet {
            // However the design studio is left, what was being typed is settled first.
            if oldValue == .design, deviceTool != .design { studioFlush() }
        }
    }
    /// Artwork just taken off the page with Remove, kept so the removal can be undone.
    @Published var removedArtwork: RemovedArtwork?
    /// The design studio's open panel.
    @Published var studioPanel: StudioPanel = .templates
    /// A drag on the studio's paper draws a line instead of moving what is under it.
    @Published var studioDrawingActive = false
    /// The freehand drawing that new strokes join until another one is started.
    var studioDrawingID: UUID?
    var studioRecomposeTask: Task<Void, Never>?
    /// The frame pass or plot started from the workspace. Nil for calibration jobs.
    @Published var run: PlotRun?
    @Published var showStopConfirmation = false
    @Published var paperOriginConfirmed = false
    /// A status report has arrived on this connection.
    @Published var controllerResponded = false
    /// The port is open but status requests have gone unanswered.
    @Published var controllerQuiet = false
    @Published var frameGate = FrameGate()
    @Published var artworkFit: ArtworkFit = .noArtwork
    /// The drawing in bed coordinates, including parts that overflow the sheet.
    @Published var artworkPreview: PlotJob?
    @Published var artworkDrawBounds: PlotBounds?
    /// Bounds of the element being placed, measured from the paper origin.
    @Published var placementBounds: PlotBounds?
    @Published var jobIssues: [String] = []
    @Published var machineIssues: [String] = []
    @Published var fileArtwork: FileArtwork?
    /// The job being plotted, parsed once at Start so the preview can follow acknowledged lines.
    @Published var runParse: GCodeParseResult?
    /// The same job reduced for drawing, split into plotted and remaining parts as it runs.
    @Published var runPreviewJob: PlotJob?
    @Published var confirmHomeXY = false
    var runLineCount = 0
    var plotSignature = ""
    var frameSignatureInFlight: String?
    var linkWatchdog = LinkWatchdog()
    /// The app is in the background, where a quiet link means nothing.
    var linkWatchPaused = false
    /// When the link watchdog started tolerating an expected silence (homing, unlock, probe).
    var quietAllowedSince: TimeInterval?
    var lastMachineReady = false
    /// Preflight warnings already written to the console, so each is noted once.
    var notedJobWarnings: [String] = []

    let client: GRBLClient
    let coordinator: CommandCoordinator
    /// Off for rehearsals against a simulated plotter, which must not replace the
    /// saved profile of the real one.
    var savesMachineProfile = true
    let runner = JobRunner()
    private var previewTask: Task<Void, Never>?
    private var statusTimer: Timer?
    private var fileWatchSource: DispatchSourceFileSystemObject?
    private var fileWatchFD: Int32 = -1
    private let documentHistory = DocumentHistory()
    private var clipboardElements: [PageElement] = []
    private var autosaveTimer: Timer?
    private var suppressHistory = false

    private static let recentKey = "penlift.recentJobs"
    private static let portKey = "penlift.lastPort"
    private static let baudKey = "penlift.lastBaud"
    private static let bridgeKey = "penlift.bridgeAddress"
    private static let recentProjectsKey = "penlift.recentProjects"
    private static let autosaveName = "PenliftAutosave.penlift"
    /// `.quill` is the extension projects were saved with before the app was renamed.
    private static let projectFileExtensions = ["penlift", "quill"]
    private static let lastProjectPathKey = "penlift.lastProjectPath"

    var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    var allowsManualCommands: Bool { coordinator.allowsManualCommands }

    var portsEmpty: Bool { ports.isEmpty }

    var isAlarm: Bool {
        status.state.localizedCaseInsensitiveContains("alarm")
    }

    static let emptyPortHelp = """
    No USB serial port found. Checklist:
    • Use a data USB cable (not charge-only).
    • Plug directly into the Mac (avoid flaky hubs).
    • Install/allow the CH340 (WCH) driver: System Settings → General → Login Items & Extensions → Driver Extensions.
    • Quit other apps that may hold the COM port (Bachin Draw, Candle, serial monitors).
    • Power the machine with its 12V adapter — USB can connect with motors unpowered.
    """

    /// True when Start should be blocked by an exclusive owner (not calibration wizard).
    private var isBusyBlockingJob: Bool {
        switch coordinator.busyReason {
        case .streaming, .waitingForPenChange, .probing: return true
        case .calibrating, .none: return false
        }
    }

    /// - Parameter transport: the link to the plotter. Rehearsals pass a simulated one.
    init(transport: GRBLTransport = LinkTransport()) {
        client = GRBLClient(transport: transport)
        coordinator = CommandCoordinator(client: client)
        linkMedium = Platform.linkMedium
        hostDevice = Platform.host

        if let saved = MachineProfile.loadFromDefaults() {
            machine = saved
        }
        recentJobs = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        selectedPort = UserDefaults.standard.string(forKey: Self.portKey)
        let baud = UserDefaults.standard.integer(forKey: Self.baudKey)
        if baud > 0 { baudRate = baud }
        bridgeAddress = UserDefaults.standard.string(forKey: Self.bridgeKey) ?? ""
        selectedLayerID = page.defaultLayerID
        recoverAutosaveIfNeeded()
        startAutosave()

        runner.attach(coordinator: coordinator, client: client)
        coordinator.onBusyChange = { [weak self] reason in
            Task { @MainActor in
                self?.busyReason = reason
            }
        }
        client.onConsole = { [weak self] line in
            Task { @MainActor in
                self?.console.append(line)
                if let self, self.console.count > 400 {
                    self.console.removeFirst(self.console.count - 400)
                }
                if line.contains("PEN CHANGE") || line.hasPrefix("M0") {
                    self?.penChangeMessage = "Pen change pause — swap pen, then Resume"
                }
            }
        }
        client.onStatus = { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                self.status = status
                self.runner.noteStatus(status)
                self.workspaceHeardStatus(status)
                let alarm = status.state.localizedCaseInsensitiveContains("alarm")
                if alarm {
                    // Soft-reset briefly reports Alarm during Unlock — don't overwrite that progress.
                    if !self.isUnlocking {
                        self.noticeTitle = "Machine locked"
                        self.motionWarning = "Controller is in Alarm — tap Unlock ($X). After Emergency Stop (ALARM:3), do not Soft reset again first."
                    }
                } else if self.noticeTitle == "Machine locked" {
                    self.noticeTitle = ""
                    if self.motionWarning?.localizedCaseInsensitiveContains("alarm") == true {
                        self.motionWarning = nil
                    }
                }
            }
        }
        client.onCommandRejected = { [weak self] sent, reply in
            Task { @MainActor in
                guard let self else { return }
                // A running job reports its own faults.
                guard !self.coordinator.isJobActive, !(self.run?.isActive ?? false) else { return }
                if let height = GRBLClient.refusedPenHeight(sent: sent, reply: reply) {
                    self.penLiftWasRefused(height: height)
                    return
                }
                let what = sent.map { "“\($0)”" } ?? "a command"
                self.lastError = "The plotter refused \(what). \(GRBLCodes.describe(reply))"
            }
        }
        client.onManualLineDropped = { [weak self] line, reason in
            Task { @MainActor in
                guard let self else { return }
                self.lastError = "“\(line)” was not sent. \(reason)"
            }
        }
        client.onConnectionChange = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                self.connectionState = state
                if case .connected = state {
                    // New link — require Home before Start even if MPos reads 0,0.
                    self.xyHomedThisSession = false
                    self.awaitingHomeCompletion = false
                    self.controllerSettingsRead = false
                    self.firmwareSummary = nil
                }
                if case .disconnected = state {
                    self.xyHomedThisSession = false
                    self.awaitingHomeCompletion = false
                    self.controllerSettingsRead = false
                    self.firmwareSummary = nil
                }
                self.workspaceConnectionChanged(state)
                self.updateStatusPolling()
            }
        }
        runner.onProgress = { [weak self] progress, state in
            Task { @MainActor in
                guard let self else { return }
                self.streamProgress = progress
                self.streamState = state
                if state == .running {
                    self.penChangeMessage = nil
                }
                // A finished frame pass has not plotted the page.
                if state == .completed, self.run?.kind != .frame {
                    self.markCurrentBatchPageCompleted()
                }
                self.workspaceStreamReported(state, progress: progress)
            }
        }
        runner.onStopOutcome = { [weak self] outcome in
            Task { @MainActor in
                self?.workspaceStopResolved(outcome)
            }
        }
        runner.onPenChange = { [weak self] in
            Task { @MainActor in
                self?.penChangeMessage = "Pen change pause — swap pen, then Resume"
            }
        }
        refreshPorts()
    }

    /// The plotter answered a pen lift with "beyond travel" (`error:15`).
    ///
    /// GRBL's soft limits cover the pen axis, which is never homed: on a build that lets
    /// nothing rise above the height the pen had at power-up, the pen cannot be used
    /// while they are on. The profile remembers it, and plotting then asks for soft
    /// limits to be off instead of on.
    func penLiftWasRefused(height: Double) {
        if !machine.softLimitsBlockPenLift {
            machine.softLimitsBlockPenLift = true
            persistMachine()
        }
        var message = String(
            format: "The plotter's soft limits ($20) do not let the pen rise to Z %.1f mm, so it was not lifted. The plotter is not locked.",
            height
        )
        if let range = machine.travelRangeZ {
            message += String(
                format: " This firmware allows the pen machine Z %.0f to %.0f mm, counted from the height it had when the plotter was switched on.",
                range.lowerBound, range.upperBound
            )
        }
        message += " To use the pen, turn soft limits off in Calibrate (Safe travel). Penlift still checks every job against the bed before sending it."
        lastError = message
        console.append("--- \(message) ---")
    }

    /// Switches the plotter's soft limits off (`$20=0`) and reads the settings back.
    /// Only ever called from a button the user presses.
    func turnSoftLimitsOff() {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        let coordinator = self.coordinator
        runOnController("Turning soft limits off") {
            try coordinator.writeSettings([(key: "$20", value: 0)])
        } done: { settings in
            self.controllerSettingsConfirmed(settings)
            self.console.append("--- Soft limits off ($20=0), read back ---")
            self.calibrationNote = "Soft limits are off. Penlift checks every job against the bed before sending it; a jog by hand is no longer stopped by the plotter at the end of its travel."
        } failed: { failure in
            self.lastError = "Soft limits were not switched off. \(failure.message)"
            self.refreshControllerSettingsLight()
        }
    }

    func persistMachine() {
        machine.clampPressureRange()
        guard savesMachineProfile else { return }
        machine.saveToDefaults()
    }

    /// The bridge address as an endpoint, when what was typed is one.
    var bridgeEndpoint: PlotterEndpoint? {
        PlotterEndpoint(bridgeAddress)
    }

    /// What `connect()` would open, as the workspace names it.
    var linkTargetLabel: String? {
        switch linkMedium {
        case .usb:
            guard let path = selectedPort else { return nil }
            return ports.first { $0.path == path }?.name
        case .network:
            return bridgeEndpoint?.label
        }
    }

    /// "USB" or "A network link", for sentences about what a connection does not prove.
    var linkSubject: String {
        linkMedium == .usb ? "USB" : "A network link"
    }

    func refreshPorts() {
        guard linkMedium == .usb else {
            ports = []
            return
        }
        ports = SerialPortEnumerator.listPorts()
        if let selectedPort, ports.contains(where: { $0.path == selectedPort }) {
            return
        }
        selectedPort = ports.first?.path
    }

    func connect() {
        let path: String
        switch linkMedium {
        case .usb:
            refreshPorts()
            if ports.isEmpty {
                lastError = Self.emptyPortHelp
                return
            }
            guard let selectedPort else {
                lastError = "Select a serial port"
                return
            }
            path = selectedPort
            UserDefaults.standard.set(selectedPort, forKey: Self.portKey)
        case .network:
            guard let endpoint = bridgeEndpoint else {
                lastError = bridgeAddress.trimmingCharacters(in: .whitespaces).isEmpty
                    ? "Enter the address of the plotter's network bridge, for example 192.168.4.1:23."
                    : NetworkLinkError.invalidAddress(bridgeAddress).localizedDescription
                return
            }
            path = endpoint.path
            bridgeAddress = endpoint.label
            UserDefaults.standard.set(endpoint.label, forKey: Self.bridgeKey)
        }
        lastError = nil
        motionWarning = nil
        noticeTitle = "Check power"
        connectionState = .connecting
        controllerResponded = false
        controllerQuiet = false
        UserDefaults.standard.set(baudRate, forKey: Self.baudKey)
        let baud = baudRate
        let client = self.client
        Task.detached(priority: .userInitiated) {
            do {
                try client.connect(path: path, baudRate: baud)
                await MainActor.run {
                    self.connectionState = .connected
                    self.xyHomedThisSession = false
                    self.awaitingHomeCompletion = false
                    self.controllerSettingsRead = false
                    // The Connect stage shows what is still unconfirmed; no separate notice.
                    self.noticeTitle = "Check power"
                    self.requestStatus()
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                    self.connectionState = .fault(error.localizedDescription)
                }
            }
        }
    }

    func disconnect() {
        switch streamState {
        case .running, .paused, .waitingForPenChange:
            runner.cancel()
        default:
            break
        }
        workspaceLinkClosed()
        coordinator.endStreaming()
        client.disconnect()
        connectionState = .disconnected
        controllerSettingsRead = false
        motorsPowerConfirmed = false
        xyHomedThisSession = false
        awaitingHomeCompletion = false
        updateStatusPolling()
    }

    /// Calibration and homing must not run on USB-only “connected” without motor power.
    var canCalibrateMotion: Bool {
        isConnected && motorsPowerConfirmed && !isAlarm
    }

    func confirmMotorsPowered(_ confirmed: Bool = true) {
        motorsPowerConfirmed = confirmed
        if confirmed {
            motionWarning = nil
        }
    }

    func updateJobText(_ text: String) {
        jobText = text
        schedulePreviewRebuild()
        // Streamer loads on Start / file open — not every keystroke.
    }

    private func schedulePreviewRebuild() {
        previewTask?.cancel()
        let text = jobText
        let feed = machine.drawFeed
        let rapid = machine.jogFeed
        previewTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            let job = GCodeParser.parse(text, defaultFeed: feed, defaultRapid: rapid).plotJob.simplified()
            await MainActor.run {
                self?.previewJob = job
            }
        }
    }

    func sendConsole(_ line: String) {
        do {
            try coordinator.sendManualLine(line)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func softReset() {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        let coordinator = self.coordinator
        console.append("--- Soft reset… ---")
        Task.detached(priority: .userInitiated) {
            do {
                try coordinator.softReset()
                await MainActor.run {
                    self.console.append("--- Soft reset ---")
                    self.lastError = nil
                    self.requestStatus()
                }
            } catch {
                await MainActor.run { self.lastError = error.localizedDescription }
            }
        }
    }

    /// Clear Locked/Alarm via `$X`. Runs off the main thread so the UI stays responsive.
    /// Does **not** call job cancel/halt — that soft-resets and re-triggers ALARM:3.
    func unlock() {
        lastError = nil
        penChangeMessage = nil
        // Clear Fault: ALARM:3 in the Run panel without soft-resetting again.
        runner.abandonWithoutReset()
        streamState = .idle
        // Alarm / E-Stop may mean lost steps — require Home before the next Start.
        xyHomedThisSession = false
        awaitingHomeCompletion = false
        frameGate.invalidate()
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        guard !isUnlocking else { return }
        isUnlocking = true
        let coordinator = self.coordinator
        console.append("--- Unlocking ($X)… ---")
        noticeTitle = "Unlocking"
        motionWarning = "Clearing Alarm — wait a moment…"
        Task.detached(priority: .userInitiated) {
            defer {
                Task { @MainActor in self.isUnlocking = false }
            }
            do {
                try coordinator.unlock()
                await MainActor.run {
                    self.runner.abandonWithoutReset()
                    self.streamState = .idle
                    self.console.append("--- Unlock: $X accepted ---")
                    self.motionWarning = nil
                    if self.noticeTitle == "Emergency stop"
                        || self.noticeTitle == "Machine locked"
                        || self.noticeTitle == "Unlocking" {
                        self.noticeTitle = ""
                    }
                    self.requestStatus()
                }
                // If soft limits re-trip Alarm, disable $20 once and retry.
                try await Task.sleep(nanoseconds: 400_000_000)
                let stillAlarm = await MainActor.run { self.isConnected && self.isAlarm }
                if stillAlarm {
                    do {
                        try coordinator.disableSoftLimitsForRecovery()
                        try coordinator.unlock()
                        await MainActor.run {
                            self.machine.softLimitsEnabled = false
                            self.persistMachine()
                            self.console.append("--- Soft limits ($20) off, unlock retried ---")
                        }
                    } catch {
                        await MainActor.run {
                            self.lastError = error.localizedDescription
                            self.motionWarning = error.localizedDescription
                            self.noticeTitle = "Machine locked"
                        }
                        return
                    }
                    try await Task.sleep(nanoseconds: 350_000_000)
                }
                await MainActor.run {
                    guard self.isConnected else { return }
                    self.runner.abandonWithoutReset()
                    self.streamState = .idle
                    self.requestStatus()
                    if self.isAlarm {
                        let msg = "Still locked (ALARM). Confirm 12 V power. ALARM:3 means a reset during motion — Unlock again, or Soft reset in Advanced then Unlock."
                        self.lastError = msg
                        self.motionWarning = msg
                        self.noticeTitle = "Machine locked"
                    } else {
                        self.motionWarning = nil
                        self.noticeTitle = ""
                        self.console.append("--- Unlocked — ready to move ---")
                    }
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                    self.motionWarning = error.localizedDescription
                    self.noticeTitle = "Machine locked"
                }
            }
        }
    }

    /// Emergency stop: cancel any job, feed-hold, then soft-reset the controller.
    func halt() {
        penChangeMessage = nil
        workspaceEmergencyStopped()
        runner.cancel()
        // Position may be wrong after a mid-motion reset — block Start until re-homed.
        xyHomedThisSession = false
        awaitingHomeCompletion = false
        guard isConnected else {
            lastError = "Connect first"
            noticeTitle = "Emergency stop"
            return
        }
        let coordinator = self.coordinator
        noticeTitle = "Emergency stop"
        motionWarning = "Stopping…"
        Task.detached(priority: .userInitiated) {
            do {
                try coordinator.halt()
                await MainActor.run {
                    self.xyHomedThisSession = false
                    self.awaitingHomeCompletion = false
                    self.motionWarning = "Motion halted. Unlock if Locked, then Home X/Y before Start — do not plot on an untrusted origin."
                    self.console.append("--- Emergency stop (feed hold + soft reset) — re-home required ---")
                    self.lastError = nil
                    self.requestStatus()
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                    self.motionWarning = error.localizedDescription
                    self.console.append("--- Emergency stop failed: \(error.localizedDescription) ---")
                }
            }
        }
    }
    func feedHold() { try? coordinator.feedHold() }
    func requestStatus() { try? coordinator.requestStatus() }

    /// Sync G54 so the current head position is work (0,0). For Compose, call this only at the
    /// **homed** switch corner — paper placement uses `setPaperCornerHere()` (bedOrigin), not G54.
    func setWorkZero() {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        let coordinator = self.coordinator
        runOnController("Setting work zero") {
            try coordinator.setWorkZero()
        } done: { fresh in
            self.workZeroSet(fresh)
        } failed: { failure in
            self.workZeroKnown = false
            self.lastError = "Work zero was not set. \(failure.message)"
        }
    }

    private func workZeroSet(_ fresh: GRBLStatus) {
        status = fresh
        workZeroKnown = true
        let w = fresh.wpos
        console.append(String(
            format: "--- Work zero set (G10 L20) — WPos now ≈ %.2f, %.2f ---",
            w.x, w.y
        ))
        if fresh.hasReliableWorkOffset, abs(w.x) > 1.0 || abs(w.y) > 1.0 {
            lastError = String(
                format: "Work zero sent, but WPos still reads %.1f, %.1f. Re-home and sync again at the switch corner.",
                w.x, w.y
            )
        } else {
            calibrationNote = "Work zero synced. Compose uses bed coordinates from this corner — use “Paper corner is here” to place the sheet."
        }
    }

    /// Place the Compose page so its bottom-left matches the current head (bed / machine mm).
    /// Does **not** change G54 — shifting work zero for paper was the main cause of runaway
    /// travel (job bed coords + offset → past the open end of the bed).
    func setPaperCornerHere() {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        guard xyHomedThisSession else {
            lastError = "Home X/Y first. Paper corner is measured from the trusted homed bed origin."
            return
        }
        guard let bed = bedPosition else {
            lastError = "The plotter has not reported where the head is yet. Wait a moment, then try again."
            return
        }
        let x = bed.x
        let y = bed.y
        let maxX = max(0, machine.travelX - page.format.widthMm)
        let maxY = max(0, machine.travelY - page.format.heightMm)
        if x < -0.5 || y < -0.5 || x > machine.travelX + 0.5 || y > machine.travelY + 0.5 {
            lastError = "Head reports outside the bed — re-home before setting the paper corner."
            return
        }
        if x > maxX + 0.5 || y > maxY + 0.5 {
            lastError = String(
                format: "Paper %.0f×%.0f mm cannot start at (%.1f, %.1f) — it would hang off the %.0f×%.0f mm bed.",
                page.format.widthMm, page.format.heightMm, x, y,
                machine.travelX, machine.travelY
            )
            return
        }
        checkpointDocument()
        page.bedOriginX = min(max(0, x), maxX)
        page.bedOriginY = min(max(0, y), maxY)
        paperOriginConfirmed = true
        // The job is emitted in bed coordinates, so it has to follow the sheet.
        recomposePage()
        calibrationNote = String(
            format: "Paper corner at bed (%.1f, %.1f) mm. G54 stays at Home — jobs will not offset past the bed.",
            page.bedOriginX, page.bedOriginY
        )
        console.append(String(
            format: "--- Paper corner → bedOrigin %.3f, %.3f (G54 unchanged) ---",
            page.bedOriginX, page.bedOriginY
        ))
    }

    /// Hobbyist wording — paper placement, not G54.
    func setDrawingOriginHere() {
        setPaperCornerHere()
    }

    func applyPaperSize(widthMm: Double, heightMm: Double, writeToController: Bool) {
        guard widthMm > 10, heightMm > 10 else {
            lastError = "Paper size must be larger than 10 mm."
            return
        }
        // Keep machine travel at least as large as the paper (never shrink below paper).
        machine.travelX = max(machine.travelX, widthMm)
        machine.travelY = max(machine.travelY, heightMm)
        // Prefer a matching Compose page format so A4 actually becomes selectable.
        if let match = PageFormat.presets.first(where: {
            abs($0.widthMm - widthMm) < 0.6 && abs($0.heightMm - heightMm) < 0.6 && $0.fits(on: machine)
        }) {
            setPageFormat(match)
        } else if PageFormat.custom(widthMm: widthMm, heightMm: heightMm).fits(on: machine) {
            setPageFormat(.custom(widthMm: widthMm, heightMm: heightMm))
        }
        persistMachine()
        guard writeToController else {
            calibrationNote = String(
                format: "Paper %.0f × %.0f mm set in Penlift (Compose). Soft-limit travel left unchanged on the controller.",
                widthMm, heightMm
            )
            return
        }
        guard isConnected else {
            lastError = "Connect first to save size on the machine."
            return
        }
        // Only write max travel — do not enable $20 here (soft limits need a valid home).
        let coordinator = self.coordinator
        let travelX = machine.travelX
        let travelY = machine.travelY
        runOnController("Saving the travel limits on the plotter") {
            try coordinator.writeSettings([(key: "$130", value: travelX), (key: "$131", value: travelY)])
        } done: { settings in
            self.controllerSettingsConfirmed(settings)
            self.console.append(String(
                format: "--- Soft-limit max travel $130/$131 = %.1f × %.1f ( $20 not changed ) ---",
                travelX, travelY
            ))
            self.calibrationNote = String(
                format: "Paper %.0f × %.0f mm in Penlift. Controller max travel %.0f × %.0f mm. Soft limits ($20) stay off until Homing succeeds in the wizard.",
                widthMm, heightMm, travelX, travelY
            )
        } failed: { failure in
            self.lastError = "The travel limits were not saved on the plotter. \(failure.message)"
        }
    }

    /// Apply a Compose page format that fits the bed (e.g. A4 landscape on TA-4).
    func applyPageFormatPreset(_ format: PageFormat, writeTravelToController: Bool) {
        // Ensure travel can host the paper (TA-4 A4 preset is 297×200).
        machine.travelX = max(machine.travelX, format.widthMm)
        machine.travelY = max(machine.travelY, format.heightMm)
        persistMachine()
        guard format.fits(on: machine) else {
            lastError = String(
                format: "“%@” (%.0f×%.0f mm) does not fit the %.0f×%.0f mm bed. On a TA-4 use A4 landscape (297×200), not ISO 297×210.",
                format.name, format.widthMm, format.heightMm, machine.travelX, machine.travelY
            )
            return
        }
        setPageFormat(format)
        if writeTravelToController {
            applyPaperSize(
                widthMm: format.widthMm,
                heightMm: format.heightMm,
                writeToController: true
            )
        } else {
            calibrationNote = String(
                format: "Paper set to %@ (%.0f×%.0f mm) for Compose.",
                format.name, format.widthMm, format.heightMm
            )
        }
    }

    /// Refresh `$` settings without soft-reset (safe inside the calibration wizard).
    /// It waits for the head to stop first, and shows as the running command meanwhile
    /// so nothing else is sent into the middle of the plotter's answer.
    func refreshControllerSettingsLight() {
        guard isConnected else { return }
        let coordinator = self.coordinator
        let label = "Reading the plotter's settings"
        let shown = controllerTask == nil
        if shown { controllerTask = label }
        Task.detached(priority: .userInitiated) {
            let settings: [String: Double]?
            let problem: String?
            var buildInfo: String?
            do {
                settings = try coordinator.readSettings()
                problem = nil
                // The build options say where the plotter's machine zero is.
                buildInfo = try? coordinator.readBuildInfo()
            } catch {
                settings = nil
                problem = error.localizedDescription
            }
            let info = buildInfo
            await MainActor.run {
                if shown, self.controllerTask == label { self.controllerTask = nil }
                if let settings {
                    if let info, let forcesOrigin = GRBLProbeResult(buildInfo: info).homingForcesOrigin {
                        self.machine.homingForcesOrigin = forcesOrigin
                    }
                    if let info, !info.isEmpty { self.machine.buildInfo = info }
                    self.controllerSettingsConfirmed(settings)
                    self.console.append("--- Settings refreshed (no soft-reset) ---")
                    // The plotter's own word on where it lets the head go, once per change.
                    let firmware = FirmwareReport(buildInfo: info, profile: self.machine).summary
                    if firmware != self.firmwareSummary {
                        self.firmwareSummary = firmware
                        self.console.append("--- Firmware: \(firmware) ---")
                    }
                } else {
                    // Non-fatal during wizard — avoid modal spam.
                    self.console.append("--- Settings refresh failed: \(problem ?? "") ---")
                }
            }
        }
    }

    /// The plotter reported these settings itself; the profile follows them.
    private func controllerSettingsConfirmed(_ settings: [String: Double]) {
        guard !settings.isEmpty else { return }
        machine.applyGRBLSettings(settings)
        controllerSettingsRead = true
        persistMachine()
    }

    /// Runs a command that waits for the plotter's answer, off the main thread.
    ///
    /// One runs at a time; `controllerTask` names it while it does. `done` and `failed`
    /// run on the main actor. Without `failed`, the reason is shown as an error.
    private func runOnController<T: Sendable>(
        _ label: String,
        _ work: @escaping @Sendable () throws -> T,
        done: @escaping @MainActor (T) -> Void,
        failed: (@MainActor (ControllerFailure) -> Void)? = nil
    ) {
        if let running = controllerTask {
            lastError = "Still busy: \(running.lowercased()). Try again when it has finished."
            return
        }
        controllerTask = label
        lastError = nil
        calibrationNote = nil
        Task.detached(priority: .userInitiated) {
            let value: T?
            let failure: ControllerFailure?
            do {
                value = try work()
                failure = nil
            } catch {
                value = nil
                failure = ControllerFailure(error)
            }
            await MainActor.run {
                self.controllerTask = nil
                if let value {
                    done(value)
                } else if let failure {
                    self.console.append("--- \(label) failed: \(failure.message) ---")
                    // A closed link is already reported as such.
                    guard self.isConnected else { return }
                    if let height = failure.refusedPenHeight {
                        self.penLiftWasRefused(height: height)
                    } else if let failed {
                        failed(failure)
                    } else {
                        self.lastError = failure.message
                    }
                }
            }
        }
    }

    /// Reverses one axis on the plotter (`inverted` nil), or sets it one way.
    ///
    /// The plotter's own direction setting is read, only this axis's bit is changed, and
    /// the result is read back. The profile changes only once the plotter confirms it, so
    /// the app never shows a direction the plotter does not have. Home keeps seeking the
    /// same end.
    func setAxisInverted(axisBit: Int, name: String, inverted: Bool? = nil) {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        let coordinator = self.coordinator
        let bit = 1 << axisBit
        runOnController("Reversing \(name) on the plotter") {
            try coordinator.setDirectionInverted(axisBit: axisBit, inverted: inverted)
        } done: { change in
            self.controllerSettingsConfirmed(change.settings)
            let mask = Int(change.settings["$3"] ?? 0)
            let reversed = mask & bit != 0
            self.console.append("--- Direction $3=\(mask) confirmed by the plotter ---")
            if change.changed {
                // What was framed or homed was measured with the old direction.
                self.frameGate.invalidate()
                self.calibrationNote = "Confirmed by the plotter: \(name) is now \(reversed ? "reversed" : "normal")."
                    + (change.homingDirectionFollowed ? " Home still seeks the same end." : "")
                    + " Jog again to check."
            } else {
                self.calibrationNote = "The plotter already had \(name) \(reversed ? "reversed" : "normal"). Nothing was changed."
            }
        } failed: { failure in
            self.lastError = "The plotter's direction for \(name) was not changed. \(failure.message)"
        }
    }

    func requestFactoryReset() {
        confirmFactoryReset = true
    }

    func performFactoryReset() {
        confirmFactoryReset = false
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        do {
            try coordinator.sendManualLine("$RST=*")
            console.append("--- Sent $RST=* (firmware defaults). Soft-reset and Probe to reload. ---")
            // Every setting may have changed, and the plotter restarts itself: what is
            // shown must be read from it again, and its position is no longer trusted.
            controllerSettingsRead = false
            xyHomedThisSession = false
            workZeroKnown = false
            frameGate.invalidate()
            softReset()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self.refreshControllerSettingsLight()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func goToOrigin() {
        do {
            try coordinator.goToOrigin(machine: machine)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Drive X and Y to the physical end switches (GRBL `$H`).
    /// Clear paper clips / obstacles first — the gantry will move until both switches click.
    /// Does not home Z (T-A4 has no Z end stop).
    func homeXY() {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        guard motorsPowerConfirmed else {
            lastError = "Confirm 12 V power and the POWER LED before homing. \(linkSubject) can show Connected while motors are unpowered — missed steps make calibration useless."
            return
        }
        guard allowsManualCommands else {
            lastError = "Stop or finish the current job before homing."
            return
        }
        guard controllerTask == nil else {
            lastError = "Still busy: \(controllerTask?.lowercased() ?? "another command"). Try again when it has finished."
            return
        }
        xyHomedThisSession = false
        awaitingHomeCompletion = true
        frameGate.invalidate()
        console.append("--- Homing X/Y only (pen raised; Z is not homed) — wait until motion stops ---")
        let coordinator = self.coordinator
        let machine = self.machine
        let timeout = Self.homingTimeout
        runOnController("Homing X and Y — keep clear") { () throws -> HomeResult in
            try coordinator.homeXY(machine: machine, timeout: timeout)
            // Compose emits bed coordinates from the homed corner. Sync G54 here so
            // WPos matches MPos — otherwise an old work offset drives jobs off the bed.
            do {
                return HomeResult(status: try coordinator.setWorkZero(), workZeroError: nil)
            } catch {
                return HomeResult(status: nil, workZeroError: error.localizedDescription)
            }
        } done: { result in
            self.awaitingHomeCompletion = false
            self.xyHomedThisSession = true
            self.frameGate.invalidate()
            self.console.append("--- Homing complete — machine position trusted for Start ---")
            if let fresh = result.status {
                self.status = fresh
                if fresh.sawMPos {
                    // Where the plotter puts the head after homing shows which machine
                    // positions its soft limits allow.
                    self.machine.homingForcesOrigin = MotionSafety.homingForcesOrigin(homedMachinePosition: fresh.mpos)
                    self.persistMachine()
                }
                self.workZeroKnown = true
                self.console.append("--- Work zero synced to homed corner (G10 L20) ---")
                self.calibrationNote = "Homed. Work zero is at the switch corner. Jog to the paper corner and tap “Paper corner is here” — do not shift G54 for Compose."
            } else {
                self.workZeroKnown = false
                self.lastError = "Homed, but work zero was not set. Tap “Sync work zero here” at the switch corner before Start. \(result.workZeroError ?? "")"
            }
            self.requestStatus()
        } failed: { failure in
            self.awaitingHomeCompletion = false
            self.xyHomedThisSession = false
            self.console.append("--- Homing did not complete — position not trusted for Start ---")
            if failure.stoppedByReset {
                // Emergency Stop ended it; that is not a fault to report.
                self.calibrationNote = nil
            } else if failure.code == 5 {
                self.lastError = "Homing is switched off on the plotter. Turn it on with “Enable homing” in the calibration wizard, then home again."
            } else {
                self.lastError = "Homing did not complete. \(failure.message)"
            }
            self.requestStatus()
        }
    }

    /// Enable GRBL homing (`$22=1`) before the homing test. Soft limits stay off until travel is measured.
    func enableHomingSetting() {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        let coordinator = self.coordinator
        runOnController("Switching homing on") {
            try coordinator.writeSettings([(key: "$22", value: 1)])
        } done: { settings in
            self.controllerSettingsConfirmed(settings)
            self.console.append("--- Homing enabled $22=1 ---")
            self.calibrationNote = "Homing is switched on, read back from the plotter."
        } failed: { failure in
            self.lastError = "Homing was not switched on. \(failure.message)"
        }
    }

    /// Flip which way `$H` seeks on one axis. Use when Home runs away from the end switch.
    /// The plotter's own `$23` is read, one bit is changed, and the result is read back.
    func flipHomingDirection(_ axis: CalibrationAxis) {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        let coordinator = self.coordinator
        let axisBit = axis.bit
        let name = axis.shortLabel
        runOnController("Changing which end \(name) homes to") {
            try coordinator.flipHomingDirection(axisBit: axisBit)
        } done: { settings in
            self.controllerSettingsConfirmed(settings)
            self.xyHomedThisSession = false
            self.console.append("--- Homing direction $23=\(self.machine.homingDirInvertMask) confirmed by the plotter ---")
            self.calibrationNote = "Home now seeks the other end on \(name), read back to confirm. Park the head near the middle before homing again."
        } failed: { failure in
            self.lastError = "The home direction for \(name) was not changed. \(failure.message)"
        }
    }

    /// Write measured safe travel and enable soft limits (`$20`). Optionally hard limits (`$21`).
    /// Call only after homing works — soft limits need a valid machine position.
    /// Homing (`$22`) is switched on with it: the plotter refuses soft limits without it.
    func applySafeTravelAndLimits(
        travelX: Double,
        travelY: Double,
        enableSoftLimits: Bool = true,
        enableHardLimits: Bool = false
    ) {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        guard travelX > 10, travelY > 10 else {
            lastError = "Safe travel must be larger than 10 mm."
            return
        }
        let coordinator = self.coordinator
        runOnController("Saving safe travel on the plotter") {
            // $20 and $21 are always written so the profile cannot drift from the controller.
            try coordinator.writeSettings([
                (key: "$22", value: 1),
                (key: "$130", value: travelX),
                (key: "$131", value: travelY),
                (key: "$20", value: enableSoftLimits ? 1 : 0),
                (key: "$21", value: enableHardLimits ? 1 : 0),
            ])
        } done: { settings in
            // Switching them on asks the plotter again: the next pen lift shows whether
            // it allows the pen with them.
            if enableSoftLimits { self.machine.softLimitsBlockPenLift = false }
            self.controllerSettingsConfirmed(settings)
            self.console.append(String(
                format: "--- Safe travel $130=%.1f $131=%.1f · $20=%d $21=%d ---",
                travelX, travelY,
                enableSoftLimits ? 1 : 0,
                enableHardLimits ? 1 : 0
            ))
            self.calibrationNote = String(
                format: "Safe travel %.0f × %.0f mm saved and read back. Soft limits %@. Home again after every power cycle.",
                travelX, travelY,
                enableSoftLimits ? "on" : "off"
            )
        } failed: { failure in
            self.lastError = "Safe travel was not fully saved. \(failure.message)"
            // Some of the settings may have been written before the failure.
            self.refreshControllerSettingsLight()
        }
    }

    func flipAxisInvert(_ axis: CalibrationAxis) {
        setAxisInverted(axisBit: axis.bit, name: axis.shortLabel)
    }

    /// Raised-pen boundary frame + oversize preflight check (must reject before streaming).
    func runCommissioningSafetyTests() -> (boundaryGCode: String, oversizeRejected: Bool) {
        let boundary = Commissioning.boundaryFrameGCode(profile: machine)
        let rejected = Commissioning.oversizeIsRejected(profile: machine)
        console.append("--- Boundary frame prepared (pen up) ---")
        console.append(rejected
            ? "--- Oversize test correctly rejected by preflight ---"
            : "--- Oversize test FAILED — preflight did not reject ---")
        return (boundary, rejected)
    }

    func finishCommissioningProfile() {
        machine.commissioningComplete = true
        persistMachine()
        calibrationNote = "Machine profile saved (head type, travel, direction, steps/mm, limits, pen heights, firmware)."
        console.append("--- Commissioning complete — profile persisted ---")
    }

    func probe() {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        let coordinator = self.coordinator
        Task.detached(priority: .userInitiated) {
            do {
                let result = try coordinator.probe()
                await MainActor.run {
                    self.machine.applyGRBLSettings(result.settings)
                    if !result.settings.isEmpty { self.controllerSettingsRead = true }
                    if !result.buildInfo.isEmpty {
                        self.machine.buildInfo = result.buildInfo
                    }
                    if let forcesOrigin = result.homingForcesOrigin {
                        self.machine.homingForcesOrigin = forcesOrigin
                    }
                    self.lastProbeBanner = result.banner
                    self.firmwareAssessment = FirmwareAssessment.assess(
                        buildInfo: result.buildInfo,
                        banner: result.banner,
                        settings: result.settings
                    )
                    self.persistMachine()
                    self.console.append("--- Probe complete ---")
                    self.console.append("Firmware: \(self.firmwareAssessment.summary)")
                    if !result.buildInfo.isEmpty { self.console.append(result.buildInfo) }
                    if !result.settingsText.isEmpty { self.console.append(result.settingsText) }
                }
            } catch {
                await MainActor.run { self.lastError = error.localizedDescription }
            }
        }
    }

    func jog(dx: Double, dy: Double, dz: Double = 0) {
        do {
            try coordinator.jog(dx: dx, dy: dy, dz: dz, feed: machine.jogFeed, machine: machine)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func penUp() {
        do {
            try coordinator.penUp(machine)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func penDown() {
        do {
            try coordinator.penDown(machine)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Bachin motor-pen manuals document Z heights in 0…8 mm.
    func clampPenHeightsToBachinRange() {
        machine.penUpZ = min(max(machine.penUpZ, 0), 8)
        machine.penDownZ = min(max(machine.penDownZ, 0), 8)
        // Keep up strictly above down for GRBL Z-up (higher lifts the pen).
        if machine.penUpZ <= machine.penDownZ {
            machine.penUpZ = min(machine.penDownZ + 1, 8)
        }
        machine.clampPressureRange()
        persistMachine()
    }

    /// Defaults matching Bachin “pen up gap ≤ 5 mm” guidance (Penlift GRBL: up 5, down 0).
    func applyRecommendedPenHeights() {
        machine.penUpZ = 5
        machine.penDownZ = 0
        machine.clampPressureRange()
        persistMachine()
        calibrationNote = "Pen heights set to up 5 mm · down 0 mm. Check the tip clears paper when raised, then touches lightly when down."
    }

    // MARK: - Axis scale calibration wizard

    func setCalibrationWizardOpen(_ open: Bool) {
        showCalibrationWizard = open
    }

    /// Dot the paper at the current XY (pen down briefly).
    func markCalibrationPoint() {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        do {
            try coordinator.markPoint(machine: machine)
            console.append("--- Calibration mark ---")
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Pen up, then jog a known distance along one axis for the ruler check.
    func runCalibrationMove(axis: CalibrationAxis, distanceMm: Double) {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        guard distanceMm >= 1 else {
            lastError = "Choose a move of at least 1 mm."
            return
        }
        // Only a homed plotter knows how far it is from the end of its travel.
        if xyHomedThisSession, status.sawMPos, let envelope = machine.travelEnvelope {
            let remaining: Double
            switch axis {
            case .x: remaining = envelope.maxX - status.mpos.x
            case .y: remaining = envelope.maxY - status.mpos.y
            }
            if distanceMm > remaining - 1 {
                lastError = String(
                    format: "Move %.1f mm would leave less than 1 mm of travel (%.1f mm remaining on %@).",
                    distanceMm, max(0, remaining), axis.shortLabel
                )
                return
            }
        }
        let coordinator = self.coordinator
        let machine = self.machine
        let dx = axis == .x ? distanceMm : 0
        let dy = axis == .y ? distanceMm : 0
        let label = axis.shortLabel
        // The plotter takes a jog only once the pen lift has finished, so the two are
        // sent as one command that waits in between.
        runOnController("Moving \(label) for the ruler check") { () throws -> Bool in
            try coordinator.liftPenThenJog(dx: dx, dy: dy, feed: machine.jogFeed, machine: machine)
            return true
        } done: { (_: Bool) in
            self.console.append(String(format: "--- Calibration move %@ %.1f mm ---", label, distanceMm))
        }
    }

    /// After marking two points and measuring, correct GRBL steps/mm so commanded mm ≈ real mm.
    func applyDistanceCalibration(axis: CalibrationAxis, commandedMm: Double, measuredMm: Double) {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        guard measuredMm > 0.1 else {
            lastError = "Enter the length you measured with a ruler (mm)."
            return
        }
        let current: Double?
        switch axis {
        case .x: current = machine.stepsPerMmX
        case .y: current = machine.stepsPerMmY
        }
        guard let current else {
            lastError = "Probe $$/$I first so Penlift knows current steps/mm."
            return
        }
        guard let corrected = MachineProfile.correctedStepsPerMm(
            current: current,
            commandedMm: commandedMm,
            measuredMm: measuredMm
        ) else {
            lastError = "Could not calculate a new scale from those numbers."
            return
        }
        let old = current
        let coordinator = self.coordinator
        let key = axis == .x ? "$100" : "$101"
        runOnController("Saving \(axis.shortLabel) steps per mm") { () throws -> [String: Double] in
            do {
                return try coordinator.writeSettings([(key: key, value: corrected)])
            } catch {
                // Leave the plotter on the old scale rather than an unconfirmed one.
                _ = try? coordinator.writeSettings([(key: key, value: old)])
                throw error
            }
        } done: { settings in
            self.controllerSettingsConfirmed(settings)
            let readback = settings[key] ?? corrected
            self.scaleCorrectionsConfirmed += 1
            self.console.append(String(
                format: "--- %@ steps/mm → %.4f (was %.4f, readback %.4f) ---",
                axis.shortLabel, corrected, old, readback
            ))
            self.calibrationNote = String(
                format: "%@ calibrated: commanded %.0f mm, measured %.1f mm → steps/mm %.3f (readback %.3f).",
                axis.label, commandedMm, measuredMm, corrected, readback
            )
        } failed: { failure in
            self.lastError = String(
                format: "%@ steps/mm was not changed (still %.3f). %@",
                axis.shortLabel, old, failure.message
            )
        }
    }

    func loadJob(url: URL) {
        do {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.lowercased()
            if ext == "ta4ink" || (ext == "json" && url.lastPathComponent.contains("ink")) {
                loadInkDocument(url: url)
                return
            }
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else {
                lastError = "Could not read file as UTF-8"
                return
            }
            // Heuristic: JSON ink documents
            if text.contains("\"strokes\"") && text.contains("\"pressure\"") {
                inkDocument = try InkDocument.load(from: data)
                showInkCanvas = true
                applyInkToJob()
                rememberRecent(url)
                return
            }
            jobName = url.lastPathComponent
            jobURL = url
            rememberRecent(url)
            applyJobText(text, isSVG: ext == "svg")
            startFileWatchIfNeeded()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func loadJob(text: String, name: String, isSVG: Bool) {
        jobName = name
        jobURL = nil
        stopFileWatch()
        applyJobText(text, isSVG: isSVG)
    }

    func exportInkscapeTemplate() {
        let svg = InkscapeTemplate.workspaceSVG(profile: machine)
        FileDialogs.save(
            name: "TA4-workspace.svg",
            types: [.svg],
            contents: { Data(svg.utf8) },
            failed: { lastError = $0.localizedDescription },
            saved: { [weak self] url in
                self?.console.append("--- Exported Inkscape template: \(url.lastPathComponent) ---")
            }
        )
    }

    func generateTextJob() {
        let gcode = SingleLineText.gcode(
            text: textInput,
            profile: machine,
            heightMm: textHeightMm,
            origin: PlotPoint(x: 10, y: machine.travelY * 0.5)
        )
        loadJob(text: gcode, name: "Text.gcode", isSVG: false)
    }

    // MARK: - Page & Batch Composer

    var currentProject: PenliftProject {
        PenliftProject(page: page, batch: batch)
    }

    /// Hard plot blocker — never bypassed by “allow warnings”.
    var hasBlockingTextOverflow: Bool {
        if let composed = composedPage, composed.hasBlockingOverflow { return true }
        return page.hasTextOverflow()
    }

    /// Page format must fit the machine bed (e.g. A4 portrait on a 200 mm bed is invalid).
    var pageFitsBed: Bool {
        page.format.fits(on: machine)
    }

    var pageFitBlockingMessage: String? {
        guard !pageFitsBed else { return nil }
        return String(
            format: "“%@” (%.0f×%.0f mm) does not fit the %.0f×%.0f mm bed.",
            page.format.name,
            page.format.widthMm,
            page.format.heightMm,
            machine.travelX,
            machine.travelY
        )
    }

    var suggestedLandscapeFormat: PageFormat? {
        guard !pageFitsBed else { return nil }
        let candidates = PageFormat.presets.filter { $0.fits(on: machine) }
        // Prefer same-family landscape when it fits; otherwise first bed-safe preset.
        let base = page.format.id
            .replacingOccurrences(of: "-portrait", with: "")
            .replacingOccurrences(of: "-landscape", with: "")
        if let match = candidates.first(where: { $0.id == base + "-landscape" }) {
            return match
        }
        if let a4 = candidates.first(where: { $0.id == "a4-on-ta4" }) {
            return a4
        }
        if let a5 = candidates.first(where: { $0.id == "a5-landscape" }) {
            return a5
        }
        return candidates.first
    }

    var canPreflightRun: Bool {
        composedPage != nil && !hasBlockingTextOverflow && pageFitsBed
    }

    /// True when Compose has at least one visible element on a visible layer.
    var pageHasVisiblePlotContent: Bool {
        let visibleLayers = Set(page.layers.filter(\.visible).map(\.id))
        return page.elements.contains { $0.visible && visibleLayers.contains($0.layerID) }
    }

    /// Draw-canvas strokes not yet placed as a page element via Add Ink.
    var hasPendingInkForCompose: Bool {
        !inkDocument.strokes.isEmpty
    }

    func beginEditTransaction() {
        guard !suppressHistory else { return }
        _ = documentHistory.beginTransaction(currentProject)
        refreshHistoryFlags()
    }

    func endEditTransaction() {
        documentHistory.endTransaction()
        textEditCheckpointTaken = false
        geometryCheckpointTaken = false
        refreshHistoryFlags()
    }

    /// Single-shot undo checkpoint (add/delete/one-shot actions).
    func checkpointDocument() {
        guard !suppressHistory else { return }
        if documentHistory.isTransactionOpen {
            // Already coalescing; do not push another entry.
            return
        }
        documentHistory.checkpoint(currentProject)
        refreshHistoryFlags()
    }

    func undoDocument() {
        endEditTransaction()
        guard let previous = documentHistory.undo(current: currentProject) else { return }
        applyProject(previous, recordHistory: false)
    }

    func redoDocument() {
        endEditTransaction()
        guard let next = documentHistory.redo(current: currentProject) else { return }
        applyProject(next, recordHistory: false)
    }

    private func refreshHistoryFlags() {
        canUndo = documentHistory.canUndo
        canRedo = documentHistory.canRedo
    }

    private func applyProject(_ project: PenliftProject, recordHistory: Bool) {
        suppressHistory = true
        var next = project
        next.page.migrateLegacyText()
        next.page.migrateFormatToFitBed(machine)
        next.page.applyTextBoxSizing()
        page = next.page
        batch = next.batch
        selectedLayerID = page.defaultLayerID
        if let id = selectedElementID, !page.elements.contains(where: { $0.id == id }) {
            selectedElementID = nil
            selectedElementIDs = []
        }
        suppressHistory = false
        if recordHistory { checkpointDocument() }
        refreshHistoryFlags()
        recomposePage()
    }

    func setPageFormat(_ format: PageFormat) {
        var format = format
        // Never accept ISO A4 297×210 on a 200 mm-deep TA-4 bed.
        if !format.fits(on: machine) {
            let isoLandscape = abs(format.widthMm - 297) < 0.6 && abs(format.heightMm - 210) < 0.6
            let isoPortrait = abs(format.widthMm - 210) < 0.6 && abs(format.heightMm - 297) < 0.6
            if isoLandscape || isoPortrait || format.id == PageFormat.a4Landscape.id
                || format.id == PageFormat.a4Portrait.id {
                format = .a4OnTA4Bed
                calibrationNote = "Using A4 landscape 297×200 mm — full ISO A4 (297×210) is taller than the TA-4 bed."
            } else {
                lastError = String(
                    format: "“%@” (%.0f×%.0f mm) does not fit the %.0f×%.0f mm bed.",
                    format.name, format.widthMm, format.heightMm, machine.travelX, machine.travelY
                )
                return
            }
        }
        beginEditTransaction()
        page.format = format
        // Keep page on bed if possible.
        page.bedOriginX = min(page.bedOriginX, max(0, machine.travelX - format.widthMm))
        page.bedOriginY = min(page.bedOriginY, max(0, machine.travelY - format.heightMm))
        endEditTransaction()
        recomposePage()
    }

    /// Fix saved/autosaved ISO A4 pages that cannot fit the live bed.
    @discardableResult
    func ensurePageFormatFitsBed() -> Bool {
        var page = self.page
        let changed = page.migrateFormatToFitBed(machine)
        guard changed else { return false }
        beginEditTransaction()
        self.page = page
        endEditTransaction()
        if lastError?.contains("does not fit") == true {
            lastError = nil
        }
        calibrationNote = "Page format adjusted to \(page.format.name) (\(Int(page.format.widthMm))×\(Int(page.format.heightMm)) mm) so it fits the bed."
        recomposePage()
        return true
    }

    func updatePageSetting(_ mutate: (inout PageDocument) -> Void) {
        beginEditTransaction()
        mutate(&page)
        endEditTransaction()
        recomposePage()
    }

    func updateLayer(_ id: UUID, coalesce: Bool = false, _ mutate: (inout PageLayer) -> Void) {
        guard let idx = page.layers.firstIndex(where: { $0.id == id }) else { return }
        if coalesce {
            beginEditTransaction()
        } else {
            checkpointDocument()
        }
        mutate(&page.layers[idx])
        if !coalesce {
            // one-shot already checkpointed
        }
        recomposePage()
    }

    func endLayerSliderEdit() {
        endEditTransaction()
    }

    func selectElement(_ id: UUID?, additive: Bool = false) {
        guard let id else {
            selectedElementID = nil
            selectedElementIDs = []
            return
        }
        if additive {
            if selectedElementIDs.contains(id) {
                selectedElementIDs.remove(id)
            } else {
                selectedElementIDs.insert(id)
            }
            selectedElementID = selectedElementIDs.first
        } else {
            selectedElementID = id
            selectedElementIDs = [id]
        }
    }

    /// Prevents re-entrant double insertion if ⌘↩ is delivered more than once.
    private var isAddingTextElement = false

    func addTextElement() {
        guard !isAddingTextElement else { return }
        let content = newTextContent
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lastError = "Enter paragraph text before adding"
            return
        }
        isAddingTextElement = true
        defer { isAddingTextElement = false }

        checkpointDocument()
        let layerID = selectedLayerID ?? page.defaultLayerID
        var style = TextBoxStyle(fontSizeMm: newTextHeight, heightMode: .automatic)
        style.overflowPolicy = .showOverflow
        let el = PageElement(
            name: String(content.prefix(40).replacingOccurrences(of: "\n", with: " ")),
            kind: .textBox(text: content, style: style),
            xMm: 15,
            yMm: page.format.heightMm * 0.45,
            widthMm: min(140, page.format.widthMm - 20),
            heightMm: max(newTextHeight * 4, 36),
            anchor: .bottomLeft,
            layerID: layerID,
            zOrder: (page.elements.map(\.zOrder).max() ?? 0) + 1
        )
        page.elements.append(el)
        page.applyTextBoxSizing()
        selectElement(el.id)
        newTextContent = ""
        recomposePage()
    }

    func addShape(_ kind: PageElement.ShapeKind) {
        checkpointDocument()
        let layerID = selectedLayerID ?? page.defaultLayerID
        let el = PageElement(
            name: kind.rawValue.capitalized,
            kind: .shape(kind),
            xMm: 20,
            yMm: 20,
            widthMm: 40,
            heightMm: kind == .line ? 2 : 30,
            layerID: layerID,
            zOrder: (page.elements.map(\.zOrder).max() ?? 0) + 1
        )
        page.elements.append(el)
        selectElement(el.id)
        recomposePage()
    }

    func addSVGToPage(url: URL) {
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            checkpointDocument()
            let layerID = selectedLayerID ?? page.defaultLayerID
            let el = PageElement(
                name: url.lastPathComponent,
                kind: .svg(text),
                xMm: 10,
                yMm: 10,
                widthMm: 80,
                heightMm: 60,
                layerID: layerID,
                zOrder: (page.elements.map(\.zOrder).max() ?? 0) + 1
            )
            page.elements.append(el)
            selectElement(el.id)
            recomposePage()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func addInkToPage() {
        guard !inkDocument.strokes.isEmpty else {
            lastError = "Draw handwriting first"
            return
        }
        let samples = inkDocument.strokes.flatMap(\.samples)
        guard let minX = samples.map(\.x).min(),
              let minY = samples.map(\.y).min(),
              let maxX = samples.map(\.x).max(),
              let maxY = samples.map(\.y).max() else {
            lastError = "Draw handwriting first"
            return
        }
        checkpointDocument()
        // Convert machine-space ink into paper-local geometry so compose/transform
        // does not double-apply bed coordinates (which looked like a 90° flip).
        var localInk = inkDocument
        localInk.strokes = inkDocument.strokes.map { stroke in
            InkDocument.Stroke(samples: stroke.samples.map { sample in
                InkDocument.Sample(
                    x: sample.x - minX,
                    y: sample.y - minY,
                    pressure: sample.pressure
                )
            })
        }
        let paperOrigin = page.bedToPaper(x: minX, y: minY)
        let layerID = selectedLayerID ?? page.defaultLayerID
        let el = PageElement(
            name: "Handwriting",
            kind: .ink(localInk),
            xMm: max(0, paperOrigin.x),
            yMm: max(0, paperOrigin.y),
            widthMm: max(maxX - minX, 1),
            heightMm: max(maxY - minY, 1),
            anchor: .bottomLeft,
            layerID: layerID,
            zOrder: (page.elements.map(\.zOrder).max() ?? 0) + 1
        )
        page.elements.append(el)
        selectElement(el.id)
        recomposePage()
    }

    func duplicateSelectedElement() {
        let ids = selectedElementIDs.isEmpty ? Set([selectedElementID].compactMap { $0 }) : selectedElementIDs
        guard !ids.isEmpty else { return }
        checkpointDocument()
        for id in ids { page.duplicateElement(id) }
        recomposePage()
    }

    func deleteSelectedElement() {
        let ids = selectedElementIDs.isEmpty ? Set([selectedElementID].compactMap { $0 }) : selectedElementIDs
        guard !ids.isEmpty else { return }
        checkpointDocument()
        page.elements.removeAll { ids.contains($0.id) }
        selectedElementID = nil
        selectedElementIDs = []
        recomposePage()
    }

    func copySelectedElements() {
        let ids = selectedElementIDs.isEmpty ? Set([selectedElementID].compactMap { $0 }) : selectedElementIDs
        clipboardElements = page.elements.filter { ids.contains($0.id) }
    }

    func pasteClipboardElements() {
        guard !clipboardElements.isEmpty else { return }
        checkpointDocument()
        var newIDs: Set<UUID> = []
        for el in clipboardElements {
            var copy = el
            copy.id = UUID()
            copy.name = el.name + " copy"
            copy.xMm += 5
            copy.yMm += 5
            copy.zOrder = (page.elements.map(\.zOrder).max() ?? 0) + 1
            page.elements.append(copy)
            newIDs.insert(copy.id)
        }
        selectedElementIDs = newIDs
        selectedElementID = newIDs.first
        recomposePage()
    }

    func nudgeSelected(dx: Double, dy: Double, disableSnap: Bool = false) {
        let ids = selectedElementIDs.isEmpty ? Set([selectedElementID].compactMap { $0 }) : selectedElementIDs
        guard !ids.isEmpty else { return }
        checkpointDocument()
        for i in page.elements.indices where ids.contains(page.elements[i].id) && !page.elements[i].locked {
            var x = page.elements[i].xMm + dx
            var y = page.elements[i].yMm + dy
            let snapped = SnapEngine.snapPosition(
                x: x,
                y: y,
                page: page,
                elementSize: (page.elements[i].widthMm, page.elements[i].heightMm),
                disableSnap: disableSnap
            )
            x = snapped.x
            y = snapped.y
            page.elements[i].xMm = x
            page.elements[i].yMm = y
        }
        recomposePage()
    }

    private var geometryCheckpointTaken = false

    func beginGeometryEdit() {
        guard !geometryCheckpointTaken else { return }
        beginEditTransaction()
        geometryCheckpointTaken = true
    }

    func endGeometryEdit() {
        endEditTransaction()
        geometryCheckpointTaken = false
    }

    func updateSelectedGeometry(
        x: Double? = nil,
        y: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        rotation: Double? = nil,
        scale: Double? = nil,
        anchor: PageAnchor? = nil,
        lockAspect: Bool? = nil,
        checkpoint: Bool = true
    ) {
        guard let id = selectedElementID,
              let idx = page.elements.firstIndex(where: { $0.id == id }),
              !page.elements[idx].locked else { return }
        if checkpoint { beginGeometryEdit() }
        if let x, let y {
            LayoutTools.setDisplayPosition(element: &page.elements[idx], page: page, x: x, y: y)
        } else {
            if let x { page.elements[idx].xMm = x }
            if let y { page.elements[idx].yMm = y }
        }
        if let width {
            if page.elements[idx].lockAspect {
                let ratio = page.elements[idx].heightMm / max(page.elements[idx].widthMm, 0.01)
                page.elements[idx].widthMm = max(1, width)
                page.elements[idx].heightMm = max(1, width * ratio)
            } else {
                page.elements[idx].widthMm = max(1, width)
            }
        }
        if let height, !(lockAspect ?? page.elements[idx].lockAspect) || width == nil {
            page.elements[idx].heightMm = max(1, height)
        }
        if let rotation { page.elements[idx].rotationDegrees = rotation }
        if let scale { page.elements[idx].scale = max(0.01, scale) }
        if let anchor { page.elements[idx].anchor = anchor }
        if let lockAspect { page.elements[idx].lockAspect = lockAspect }
        recomposePage()
    }

    func dragSelected(toPaperX x: Double, y: Double, disableSnap: Bool) {
        guard let id = selectedElementID,
              let idx = page.elements.firstIndex(where: { $0.id == id }),
              !page.elements[idx].locked else { return }
        let snapped = SnapEngine.snapPosition(
            x: x,
            y: y,
            page: page,
            elementSize: (page.elements[idx].widthMm, page.elements[idx].heightMm),
            disableSnap: disableSnap
        )
        page.elements[idx].xMm = snapped.x
        page.elements[idx].yMm = snapped.y
        recomposePage()
    }

    func beginDragGesture() {
        beginGeometryEdit()
    }

    func centreSelected(horizontal: Bool, vertical: Bool) {
        guard let id = selectedElementID,
              let idx = page.elements.firstIndex(where: { $0.id == id }) else { return }
        checkpointDocument()
        LayoutTools.centreOnPage(&page.elements[idx], page: page, horizontal: horizontal, vertical: vertical)
        recomposePage()
    }

    func alignSelection(horizontal: TextAlignment? = nil, vertical: LayoutTools.VerticalAlign? = nil) {
        let ids = Array(selectedElementIDs)
        guard ids.count >= 2 else { return }
        checkpointDocument()
        LayoutTools.align(&page.elements, ids: ids, page: page, horizontal: horizontal, vertical: vertical)
        recomposePage()
    }

    func distributeSelection(horizontal: Bool) {
        let ids = Array(selectedElementIDs)
        guard ids.count >= 3 else { return }
        checkpointDocument()
        LayoutTools.distribute(&page.elements, ids: ids, horizontal: horizontal)
        recomposePage()
    }

    func reorderSelected(action: (inout [PageElement], UUID) -> Void) {
        guard let id = selectedElementID else { return }
        checkpointDocument()
        action(&page.elements, id)
        recomposePage()
    }

    func toggleLockSelected() {
        guard let id = selectedElementID,
              let idx = page.elements.firstIndex(where: { $0.id == id }) else { return }
        checkpointDocument()
        page.elements[idx].locked.toggle()
    }

    func toggleHideSelected() {
        guard let id = selectedElementID,
              let idx = page.elements.firstIndex(where: { $0.id == id }) else { return }
        checkpointDocument()
        page.elements[idx].visible.toggle()
        recomposePage()
    }

    func renameSelected(_ name: String) {
        guard let id = selectedElementID,
              let idx = page.elements.firstIndex(where: { $0.id == id }) else { return }
        beginEditTransaction()
        page.elements[idx].name = name
    }

    func commitRename() {
        endEditTransaction()
    }

    private var textEditCheckpointTaken = false

    func beginTextEditing() {
        guard !textEditCheckpointTaken else { return }
        beginEditTransaction()
        textEditCheckpointTaken = true
    }

    func endTextEditing() {
        // Only close a transaction that beginTextEditing opened — never an unrelated
        // geometry/rename transaction that happens to be open.
        guard textEditCheckpointTaken else { return }
        page.applyTextBoxSizing()
        endEditTransaction()
        textEditCheckpointTaken = false
        recomposePage()
    }

    func updateTextBox(text: String? = nil, style: TextBoxStyle? = nil) {
        guard let id = selectedElementID,
              let idx = page.elements.firstIndex(where: { $0.id == id }),
              case .textBox(let current, let currentStyle) = page.elements[idx].kind else { return }
        let nextStyle = style ?? currentStyle
        // Never silently fall back — refuse unimplemented options outright.
        if let style, !style.fontKind.isImplemented {
            lastError = "Outline fonts are not implemented yet."
            return
        }
        if let style, !style.overflowPolicy.isImplemented {
            lastError = "Truncate is not implemented — choose Show overflow, Expand box, or Reduce font."
            return
        }
        beginTextEditing()
        page.elements[idx].kind = .textBox(text: text ?? current, style: nextStyle)
        if let text { page.elements[idx].name = String(text.prefix(40)) }
        page.applyTextBoxSizing()
        recomposePage()
    }

    func addPenLayer() {
        checkpointDocument()
        let n = page.layers.count + 1
        let pens = PenPreset.library
        let pen = pens[(n - 1) % pens.count]
        let id = page.addLayer(named: "Pen \(n)", pen: pen)
        selectedLayerID = id
        recomposePage()
    }

    func duplicateSelectedLayer() {
        guard let id = selectedLayerID, let layer = page.layer(for: id) else { return }
        checkpointDocument()
        var copy = layer
        copy.id = UUID()
        copy.name = layer.name + " copy"
        copy.order = (page.layers.map(\.order).max() ?? 0) + 1
        page.layers.append(copy)
        selectedLayerID = copy.id
        recomposePage()
    }

    func saveProject(to url: URL? = nil) {
        var project = currentProject
        project.touch()
        if let dest = url ?? projectURL {
            do {
                try project.save(to: dest)
                projectSaved(to: dest)
            } catch {
                lastError = error.localizedDescription
            }
            return
        }
        FileDialogs.save(
            name: (page.name.isEmpty ? "Untitled" : page.name) + ".penlift",
            types: [UTType(filenameExtension: "penlift") ?? .json],
            contents: { try project.jsonData() },
            failed: { lastError = $0.localizedDescription },
            saved: { [weak self] dest in self?.projectSaved(to: dest) }
        )
    }

    private func projectSaved(to dest: URL) {
        if Self.keepsDocumentLocations {
            projectURL = dest
            UserDefaults.standard.set(dest.path, forKey: Self.lastProjectPathKey)
            rememberRecentProject(dest)
        }
        try? FileManager.default.removeItem(at: autosaveURL())
        console.append("--- Saved project \(dest.lastPathComponent) ---")
    }

    /// On the Mac a saved project can be written again in place. On iPhone and iPad the
    /// Files picker hands back a copy, so every save asks where to put it.
    private static var keepsDocumentLocations: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    func openProject() {
        let projectTypes = Self.projectFileExtensions.compactMap { UTType(filenameExtension: $0) }
        FileDialogs.open(types: projectTypes.isEmpty ? [.json] : projectTypes) { [weak self] url in
            guard let self else { return }
            do {
                let project = try PenliftProject.load(from: url)
                self.documentHistory.clear()
                self.applyProject(project, recordHistory: false)
                if Self.keepsDocumentLocations {
                    self.projectURL = url
                    UserDefaults.standard.set(url.path, forKey: Self.lastProjectPathKey)
                    self.rememberRecentProject(url)
                }
                self.console.append("--- Opened \(url.lastPathComponent) ---")
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    func exportComposedSVG() {
        guard let job = composedPage?.job else { return }
        let svg = svgPreview(from: job)
        FileDialogs.save(
            name: "\(page.name).svg",
            types: [.svg],
            contents: { Data(svg.utf8) },
            failed: { lastError = $0.localizedDescription },
            saved: { _ in }
        )
    }

    private func svgPreview(from job: PlotJob) -> String {
        var d = ""
        for cmd in job.commands {
            switch cmd {
            case .move(let p): d += "M \(p.x) \(machine.travelY - p.y) "
            case .line(let p): d += "L \(p.x) \(machine.travelY - p.y) "
            case .penChange: break
            }
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(machine.travelX)mm" height="\(machine.travelY)mm" viewBox="0 0 \(machine.travelX) \(machine.travelY)">
        <path d="\(d)" fill="none" stroke="black" stroke-width="0.3"/>
        </svg>
        """
    }

    private func rememberRecentProject(_ url: URL) {
        var list = UserDefaults.standard.stringArray(forKey: Self.recentProjectsKey) ?? []
        list.removeAll { $0 == url.path }
        list.insert(url.path, at: 0)
        if list.count > 12 { list = Array(list.prefix(12)) }
        UserDefaults.standard.set(list, forKey: Self.recentProjectsKey)
    }

    private func autosaveURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = dir.appendingPathComponent("Penlift", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(Self.autosaveName)
    }

    private func startAutosave() {
        autosaveTimer?.invalidate()
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.performAutosave()
            }
        }
    }

    private func performAutosave() {
        var project = currentProject
        project.touch()
        try? project.save(to: autosaveURL())
    }

    private func recoverAutosaveIfNeeded() {
        let url = autosaveURL()
        guard FileManager.default.fileExists(atPath: url.path),
              let autosaved = try? PenliftProject.load(from: url),
              !autosaved.page.elements.isEmpty else { return }

        let autosaveDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))
            .flatMap(\.contentModificationDate) ?? autosaved.modifiedAt

        if let path = UserDefaults.standard.string(forKey: Self.lastProjectPathKey) {
            let projectURL = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: projectURL.path),
               let saved = try? PenliftProject.load(from: projectURL) {
                let savedDate = (try? projectURL.resourceValues(forKeys: [.contentModificationDateKey]))
                    .flatMap(\.contentModificationDate) ?? saved.modifiedAt
                // Only offer recovery when autosave is newer than the last saved project.
                guard autosaveDate > savedDate.addingTimeInterval(1) else { return }
                self.projectURL = projectURL
            }
        }

        pendingAutosaveRecovery = autosaved
        showAutosaveRecoveryAlert = true
    }

    func acceptAutosaveRecovery() {
        guard let project = pendingAutosaveRecovery else { return }
        documentHistory.clear()
        applyProject(project, recordHistory: false)
        pendingAutosaveRecovery = nil
        showAutosaveRecoveryAlert = false
        console.append("--- Recovered autosave ---")
    }

    func discardAutosaveRecovery() {
        pendingAutosaveRecovery = nil
        showAutosaveRecoveryAlert = false
        try? FileManager.default.removeItem(at: autosaveURL())
        console.append("--- Discarded autosave ---")
    }

    func recomposePage() {
        defer { refreshWorkspaceArtwork() }
        // Quietly replace ISO A4 297×210 (etc.) before compose so Start/preview are not blocked.
        var migrated = page
        if migrated.migrateFormatToFitBed(machine) {
            page = migrated
            if lastError?.contains("does not fit") == true {
                lastError = nil
            }
        }
        page.applyTextBoxSizing()
        // Empty Compose pages are normal — never raise a modal for that.
        // Also drop stale Draw-mode preview paths so ink doesn't look "on the page".
        guard pageHasVisiblePlotContent else {
            composedPage = nil
            if page.elements.isEmpty {
                previewJob = nil
            }
            if lastError == PageComposerError.emptyPage.errorDescription {
                lastError = nil
            }
            return
        }
        do {
            var composePage = page
            if plotOnlySelectedLayer, let lid = selectedLayerID {
                composePage.layers = composePage.layers.map { layer in
                    var copy = layer
                    copy.visible = layer.id == lid
                    return copy
                }
            }
            let composed = try PageComposer.compose(composePage, profile: machine, optimize: optimizePaths)
            composedPage = composed
            previewJob = composed.job.simplified()
            jobText = composed.gcode
            jobName = page.name
            // Never swap the streamer's lines under a job that is running.
            if !coordinator.isJobActive, !(run?.isActive ?? false) {
                runner.loadGCode(jobText)
            }
            preflightReport = assessJobPreflight(gcode: jobText)
            if composed.hasBlockingOverflow {
                lastError = composed.warnings.first ?? "Text overflow — resolve before plotting"
            } else if lastError == PageComposerError.emptyPage.errorDescription {
                lastError = nil
            }
        } catch let error as PageComposerError where error == .emptyPage {
            composedPage = nil
            // Footer already prompts for content; no modal.
        } catch PageComposerError.outOfPage {
            // Not an error to interrupt with: the workspace shows the overflow on the
            // sheet and keeps framing locked until the artwork fits.
            composedPage = nil
        } catch PageComposerError.pageDoesNotFitBed {
            composedPage = nil
        } catch {
            composedPage = nil
            lastError = error.localizedDescription
        }
    }

    private var emptyComposeRunHelp: String {
        if hasPendingInkForCompose {
            return "Handwriting is still only in Draw. Tap Add Ink to place it on the page, then Preflight & Run."
        }
        return "Add text, SVG, ink, or a shape to the page before running."
    }

    func applyPageToJob() {
        if let msg = pageFitBlockingMessage {
            lastError = msg
            return
        }
        recomposePage()
        guard let composed = composedPage else {
            lastError = emptyComposeRunHelp
            return
        }
        // Text overflow is never bypassed by allowStartDespiteWarnings.
        if composed.hasBlockingOverflow || page.hasTextOverflow() {
            lastError = "Resolve text overflow before plotting. This cannot be bypassed."
            return
        }
        // A finished run belongs to the previous sheet.
        if run?.isActive != true {
            run = nil
            runParse = nil
            runPreviewJob = nil
        }
        openCheck()
    }

    func importCSVForBatch() {
        var types: [UTType] = [.plainText]
        if let csv = UTType(filenameExtension: "csv") { types.insert(csv, at: 0) }
        FileDialogs.open(types: types) { [weak self] url in
            self?.importCSVForBatch(from: url)
        }
    }

    private func importCSVForBatch(from url: URL) {
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let parsed = VariableData.parseCSV(text)
            csvHeaders = parsed.headers
            var map: [UUID: String] = [:]
            for el in page.elements {
                switch el.kind {
                case .text(let raw, _) where raw.contains("{"):
                    map[el.id] = raw
                case .textBox(let raw, _) where raw.contains("{"):
                    map[el.id] = raw
                default:
                    break
                }
            }
            batch = VariableData.makeBatch(
                template: page,
                fieldMap: map,
                rows: parsed.rows,
                pauseBetweenPages: true
            )
            let overflowCount = batch.pages.filter(\.overflows).count
            console.append("--- Batch: \(parsed.rows.count) page(s) from \(url.lastPathComponent); \(overflowCount) overflow warning(s) ---")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func previewBatchPage(_ pageID: UUID) {
        guard let material = VariableData.materialize(batch: batch, pageID: pageID) else { return }
        page = material
        selectedLayerID = page.defaultLayerID
        recomposePage()
    }

    func skipBatchPage(_ pageID: UUID) {
        guard let idx = batch.pages.firstIndex(where: { $0.id == pageID }) else { return }
        batch.pages[idx].status = .skipped
    }

    func queueNextBatchPage() {
        guard let next = batch.pages.first(where: {
            $0.status == .ready || $0.status == .pending || $0.status == .pausedForPaper
        }) else {
            lastError = "Batch queue is empty"
            return
        }
        // Re-validate this record before entering plotting.
        batch.pages = VariableData.validateRecords(batch: batch)
        guard let idx = batch.pages.firstIndex(where: { $0.id == next.id }) else { return }
        let record = batch.pages[idx]
        if VariableData.isBlocked(record) {
            batch.pages[idx].status = .failed
            let reason = record.errorMessage ?? "Overflow or missing fields"
            batch.pages[idx].errorMessage = reason
            lastError = "Batch record #\(record.index + 1) blocked: \(reason)"
            previewBatchPage(record.id)
            return
        }
        previewBatchPage(record.id)
        // Block if the materialized page still overflows.
        if hasBlockingTextOverflow {
            batch.pages[idx].status = .failed
            batch.pages[idx].errorMessage = lastError ?? "Text overflow"
            lastError = "Batch record #\(record.index + 1) blocked: \(batch.pages[idx].errorMessage ?? "overflow")"
            return
        }
        batch.pages[idx].status = .plotting
        batch.currentIndex = idx
        applyPageToJob()
    }

    func markCurrentBatchPageCompleted() {
        guard !batch.pages.isEmpty,
              batch.pages.indices.contains(batch.currentIndex),
              batch.pages[batch.currentIndex].status == .plotting else { return }
        batch.pages[batch.currentIndex].status = .completed
        if batch.pauseBetweenPages,
           let next = batch.pages.first(where: { $0.status == .ready || $0.status == .pending }) {
            if let idx = batch.pages.firstIndex(where: { $0.id == next.id }) {
                batch.pages[idx].status = .pausedForPaper
            }
            penChangeMessage = "Page done — replace paper, then Queue next page"
        }
    }

    func applyInkToJob() {
        inkDocument.travelX = machine.travelX
        inkDocument.travelY = machine.travelY
        let job = inkDocument.plotJob()
        guard !job.commands.isEmpty else {
            lastError = "Draw at least one ink stroke first"
            return
        }
        previewJob = job.simplified()
        jobText = SVGToGCode.gcode(from: job, profile: machine)
        jobName = "Ink.gcode"
        jobURL = nil
        runner.loadGCode(jobText)
        streamProgress = 0
        streamState = .idle
        console.append("--- Ink job: \(inkDocument.strokes.count) stroke(s), pressure→Z ---")
    }

    func clearInk() {
        inkDocument = InkDocument(travelX: machine.travelX, travelY: machine.travelY)
    }

    func saveInkDocument() {
        var types: [UTType] = [.json]
        if let ink = UTType(filenameExtension: "ta4ink") { types.insert(ink, at: 0) }
        let document = inkDocument
        FileDialogs.save(
            name: "handwriting.ta4ink",
            types: types,
            contents: { try document.jsonData() },
            failed: { lastError = $0.localizedDescription },
            saved: { [weak self] url in
                self?.console.append("--- Saved ink: \(url.lastPathComponent) ---")
            }
        )
    }

    func exportInkSVG() {
        let svg = inkDocument.exportSVG()
        FileDialogs.save(
            name: "handwriting.svg",
            types: [.svg],
            contents: { Data(svg.utf8) },
            failed: { lastError = $0.localizedDescription },
            saved: { [weak self] url in
                self?.console.append("--- Exported ink SVG: \(url.lastPathComponent) ---")
            }
        )
    }

    func loadInkDocument(url: URL) {
        do {
            let data = try Data(contentsOf: url)
            inkDocument = try InkDocument.load(from: data)
            showInkCanvas = true
            applyInkToJob()
            rememberRecent(url)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Jog a short XY segment while stepping Z across the pressure range for calibration.
    func testPressureSweep() {
        guard isConnected else {
            lastError = "Connect first"
            return
        }
        machine.clampPressureRange()
        persistMachine()
        let light = machine.pressureMinZ
        let hard = machine.pressureMaxZ
        let steps = 5
        let coordinator = self.coordinator
        let machine = self.machine
        Task.detached(priority: .userInitiated) {
            do {
                // Each lift waits for the moves before it and for itself, so the drawing
                // moves are never sent into a lift and the pen is up when this returns.
                try coordinator.liftPen(machine)
                try coordinator.sendManualLine("G90 G0 X10 Y10")
                for i in 0...steps {
                    let t = Double(i) / Double(steps)
                    let z = light + (hard - light) * t
                    try coordinator.sendManualLine(String(format: "G1 Z%.3f F%.3f", z, machine.drawFeed))
                    try coordinator.sendManualLine(String(format: "G1 X%.3f Y10 F%.3f", 10 + Double(i) * 8, machine.drawFeed))
                    Thread.sleep(forTimeInterval: 0.15)
                }
                try coordinator.liftPen(machine)
                await MainActor.run {
                    self.console.append(String(
                        format: "--- Pressure sweep Z %.2f → %.2f complete ---",
                        light, hard
                    ))
                }
            } catch {
                let failure = ControllerFailure(error)
                await MainActor.run {
                    if let height = failure.refusedPenHeight {
                        self.penLiftWasRefused(height: height)
                    } else {
                        self.lastError = failure.message
                    }
                }
            }
        }
    }

    private func applyJobText(_ text: String, isSVG: Bool) {
        do {
            if isSVG {
                let job = try SVGToGCode.plotJob(
                    from: text,
                    profile: machine,
                    placement: svgPlacement,
                    offsetX: svgOffsetX,
                    offsetY: svgOffsetY
                )
                previewJob = job.simplified()
                jobText = SVGToGCode.gcode(from: job, profile: machine)
            } else {
                let normalized = GCodeNormalizer.normalizePenCommands(text, profile: machine)
                jobText = normalized.text
                if normalized.substitutions > 0 {
                    console.append("--- Normalized \(normalized.substitutions) pen M3/M5/SM03 → Z moves ---")
                }
                previewJob = GCodeParser.parse(
                    jobText,
                    defaultFeed: machine.drawFeed,
                    defaultRapid: machine.jogFeed
                ).plotJob.simplified()
            }
            runner.loadGCode(jobText)
            streamProgress = 0
            streamState = .idle
        } catch {
            lastError = error.localizedDescription
        }
    }

    func runPreflight() {
        try? coordinator.requestStatus()
        preflightReport = assessJobPreflight(gcode: jobText)
    }

    /// Start-grade preflight: homing, soft limits, and machine-space travel envelope.
    func assessJobPreflight(gcode: String) -> JobPreflightReport {
        JobPreflight.assess(
            gcode: gcode,
            profile: machine,
            machineState: status.state,
            workZeroKnown: workZeroKnown,
            isBusy: isBusyBlockingJob,
            requireHomed: true,
            isHomed: xyHomedThisSession,
            machinePosition: status.mpos,
            workPosition: status.wpos,
            status: status,
            requireSoftLimits: true
        )
    }

    /// Streams the loaded job. Used by the calibration wizard's boundary test; the
    /// workspace starts plots through `startPlot()`, which adds the frame-pass gate.
    @discardableResult
    func startJob() -> Bool {
        if run?.isActive == true {
            lastError = "Stop or finish the current job first."
            return false
        }
        run = nil
        return startStream(gcode: jobText)
    }

    /// Preflights and streams `gcode`. Returns false, with `lastError` set, when it did not start.
    func startStream(gcode: String) -> Bool {
        guard isConnected else {
            lastError = "Connect first"
            return false
        }
        if let msg = pageFitBlockingMessage {
            lastError = msg
            return false
        }
        // Text overflow is a hard blocker and cannot be bypassed by allowStartDespiteWarnings.
        if hasBlockingTextOverflow {
            lastError = "Resolve text overflow before plotting. This cannot be bypassed."
            return false
        }
        // Direction for streamed G0/G1 comes only from the plotter's own `$3`, the one the
        // jog test was made with. Nothing rewrites it here: a remembered value that
        // differed would reverse an axis at the moment the plot starts.
        guard controllerTask == nil else {
            lastError = "Still busy: \(controllerTask?.lowercased() ?? "another command"). Start when it has finished."
            return false
        }
        try? coordinator.requestStatus()
        let report = assessJobPreflight(gcode: gcode)
        preflightReport = report
        if !report.okToStart {
            lastError = report.issues.first(where: { $0.severity == .error })?.message
                ?? "Preflight failed"
            return false
        }
        // Soft preflight warnings may be allowed; text overflow never is.
        penChangeMessage = nil
        runner.loadGCode(gcode)
        runner.penLiftFeed = machine.penLiftFeed
        do {
            // Before the first line the plotter is put in the state the job was checked
            // against and the pen is raised as a test move (`GRBLClient.prepareForJob`).
            try runner.start()
            return true
        } catch {
            let failure = ControllerFailure(error)
            if let height = failure.refusedPenHeight {
                penLiftWasRefused(height: height)
                refreshJobCheck()
            } else {
                lastError = failure.message
            }
            return false
        }
    }

    func pauseJob() { runner.pause() }
    func resumeJob() {
        if streamState == .waitingForPenChange {
            penChangeMessage = nil
        }
        runner.resume()
    }

    func setWatchJobFile(_ enabled: Bool) {
        watchJobFile = enabled
        if watchJobFile {
            startFileWatchIfNeeded()
        } else {
            stopFileWatch()
        }
    }

    func rememberRecent(_ url: URL) {
        var list = recentJobs.filter { $0 != url.path }
        list.insert(url.path, at: 0)
        if list.count > 8 { list = Array(list.prefix(8)) }
        recentJobs = list
        UserDefaults.standard.set(list, forKey: Self.recentKey)
    }

    private func updateStatusPolling() {
        statusTimer?.invalidate()
        statusTimer = nil
        guard isConnected else { return }
        // Always poll while linked so Head position stays live after Completed / return-to-origin.
        statusTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isConnected else { return }
                self.requestStatus()
                self.workspaceTick()
            }
        }
    }

    private func startFileWatchIfNeeded() {
        stopFileWatch()
        guard watchJobFile, let url = jobURL else { return }
        let path = url.path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        fileWatchFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self, let url = self.jobURL else { return }
            self.loadJob(url: url)
            self.console.append("--- Reloaded \(url.lastPathComponent) after save ---")
        }
        source.setCancelHandler {
            close(fd)
        }
        fileWatchSource = source
        source.resume()
    }

    func stopFileWatch() {
        fileWatchSource?.cancel()
        fileWatchSource = nil
        fileWatchFD = -1
    }
}

/// Why a command that waits for the plotter's answer did not succeed.
struct ControllerFailure: Sendable {
    let message: String
    /// The number of the plotter's `error:N` or `ALARM:N`, when it gave one.
    let code: Int?
    /// A reset ended the command: Emergency Stop, or the plotter restarting.
    let stoppedByReset: Bool
    /// The height of a pen lift the plotter's soft limits refused.
    let refusedPenHeight: Double?

    init(_ error: Error) {
        message = error.localizedDescription
        if case .penLiftRefused(let height)? = error as? GRBLClientError {
            refusedPenHeight = height
        } else {
            refusedPenHeight = nil
        }
        if let client = error as? GRBLClientError {
            code = client.code
            switch client {
            case .interrupted:
                stoppedByReset = true
            case .alarm:
                // ALARM:6 is "homing stopped by a reset".
                stoppedByReset = client.code == 6
            default:
                stoppedByReset = false
            }
        } else {
            code = nil
            stoppedByReset = false
        }
    }
}

/// Homing finished; `status` is nil when work zero could not be set afterwards.
struct HomeResult: Sendable {
    let status: GRBLStatus?
    let workZeroError: String?
}

enum CalibrationAxis: String, CaseIterable, Identifiable {
    case x, y

    var id: String { rawValue }

    /// The axis's bit in GRBL's direction (`$3`) and homing direction (`$23`) masks.
    var bit: Int {
        switch self {
        case .x: return 0
        case .y: return 1
        }
    }

    var label: String {
        switch self {
        case .x: return "Left–right (X)"
        case .y: return "Front–back (Y)"
        }
    }

    var shortLabel: String {
        switch self {
        case .x: return "X"
        case .y: return "Y"
        }
    }

    var prompt: String {
        switch self {
        case .x: return "along the left–right axis"
        case .y: return "along the front–back axis"
        }
    }
}
