import Foundation

/// The four stages of the plot workspace, in order.
public enum WorkspaceStage: Int, CaseIterable, Equatable, Sendable, Identifiable {
    case connect = 1
    case prepare
    case check
    case plot

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .connect: return "Connect"
        case .prepare: return "Prepare"
        case .check: return "Check"
        case .plot: return "Plot"
        }
    }

    public var subtitle: String { subtitle(over: .usb) }

    public func subtitle(over medium: LinkMedium) -> String {
        switch self {
        case .connect:
            switch medium {
            case .usb: return "USB & motor power"
            case .network: return "Network & motor power"
            case .simulated: return "Simulated plotter"
            }
        case .prepare: return "Artwork & paper"
        case .check: return "Preflight & frame"
        case .plot: return "Monitor plot"
        }
    }

    public var number: String { String(format: "%02d", rawValue) }
}

/// Tools inside the Prepare stage.
public enum PrepareTool: String, Equatable, Sendable {
    case overview
    case placement
    case paperOrigin
    case penLayer
}

public enum Tone: String, Equatable, Sendable {
    case neutral, info, ok, warning, danger
}

/// How the plotter's controller is reached.
public enum LinkMedium: String, Equatable, Sendable {
    /// A USB serial cable plugged into this device.
    case usb
    /// A serial bridge on the local network. Phones and tablets have no serial port of their own.
    case network
    /// No plotter at all: the simulated one inside Penlift, for trying it without a plotter.
    case simulated
}

/// The device Penlift runs on, as the copy names it.
public struct HostDevice: Equatable, Sendable {
    /// Mid-sentence form: "the Mac", "this iPhone".
    public var name: String

    public init(name: String) {
        self.name = name
    }

    public static let mac = HostDevice(name: "the Mac")
    public static let iPhone = HostDevice(name: "this iPhone")
    public static let iPad = HostDevice(name: "this iPad")

    /// Form for the start of a sentence: "The Mac", "This iPhone".
    public var sentenceStart: String {
        name.prefix(1).uppercased() + name.dropFirst()
    }
}

/// The link to the controller as the workspace needs to describe it. Says nothing about motor power.
public enum LinkState: Equatable, Sendable {
    case offline
    case connecting
    case connected
    /// The port is open but the controller has stopped answering.
    case notResponding
    case fault(String)

    /// True while bytes can still be written, so Emergency Stop can at least be sent.
    public var portOpen: Bool {
        self == .connected || self == .notResponding
    }
}

public struct PenLayerSummary: Equatable, Sendable {
    public var name: String
    public var penName: String
    public var passes: Int

    public init(name: String, penName: String, passes: Int) {
        self.name = name
        self.penName = penName
        self.passes = passes
    }

    public var label: String { "\(name) · \(penName)" }
}

public struct ArtworkSummary: Equatable, Sendable {
    public var fileName: String
    /// A G-code file plots at its own coordinates and feeds; placement and pen settings do not apply.
    public var isGCodeFile: Bool
    public var layers: [PenLayerSummary]
    public var selectedLayerIndex: Int

    public init(fileName: String, isGCodeFile: Bool = false, layers: [PenLayerSummary] = [], selectedLayerIndex: Int = 0) {
        self.fileName = fileName
        self.isGCodeFile = isGCodeFile
        self.layers = layers
        self.selectedLayerIndex = selectedLayerIndex
    }

    /// File name without its extension, for use in sentences.
    public var displayName: String {
        guard let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else { return fileName }
        return String(fileName[..<dot])
    }

    public var selectedLayer: PenLayerSummary? {
        layers.indices.contains(selectedLayerIndex) ? layers[selectedLayerIndex] : layers.first
    }
}

public struct SheetSummary: Equatable, Sendable {
    public var name: String
    public var widthMm: Double
    public var heightMm: Double
    /// Where the sheet's lower-left corner sits on the machine bed.
    public var originX: Double
    public var originY: Double

    public init(name: String, widthMm: Double, heightMm: Double, originX: Double, originY: Double) {
        self.name = name
        self.widthMm = widthMm
        self.heightMm = heightMm
        self.originX = originX
        self.originY = originY
    }

    public var sizeLabel: String { String(format: "%.0f × %.0f mm", widthMm, heightMm) }
    public var originLabel: String { String(format: "X %.1f · Y %.1f mm", originX, originY) }
}

/// Everything the workspace needs to know to describe itself. Built from live device
/// and job state; nothing here is sample data.
public struct WorkspaceInputs: Equatable, Sendable {
    public var link: LinkState = .offline
    public var medium: LinkMedium = .usb
    public var host: HostDevice = .mac
    /// Name of a detected serial port, or the saved address of a network bridge, that is not connected yet.
    public var portLabel: String?
    /// A status report has arrived on this connection.
    public var controllerResponded = false
    /// The user confirmed the separate 12 V supply. No link, USB or network, ever sets this.
    public var motorPowerConfirmed = false
    public var alarm = false
    public var unlocking = false
    public var homed = false
    public var softLimitsEnabled = false
    /// The plotter refused a pen lift because of its soft limits: they must be off to plot.
    public var softLimitsBlockPen = false
    /// Calibration or a probe owns the port.
    public var busyElsewhere = false
    public var preparingStream = false
    public var penRaised: Bool?
    public var bedWidthMm: Double = 390
    public var bedHeightMm: Double = 200

    public var artwork: ArtworkSummary?
    public var sheet = SheetSummary(name: "A4 landscape", widthMm: 297, heightMm: 200, originX: 20, originY: 0)
    public var fit: ArtworkFit = .noArtwork
    /// Blocking preflight findings about the job itself (Z range, unsupported commands, text overflow).
    public var jobIssues: [String] = []
    /// Blocking preflight findings about the plotter's reported state (no work offset yet, busy).
    /// These are fixed at the machine, so they never send the user back to the artwork.
    public var machineIssues: [String] = []
    public var preflightWarnings: [String] = []
    /// The pen-raised frame pass finished for the job as it is now.
    public var framed = false
    public var paperOriginConfirmed = false
    public var run: PlotRun?
    /// Where seating the pen in the clamp stands. A plot does not start until it is seated.
    public var penSeat: PenSeating.Phase = .seated
    /// Why the pen is being seated a second time.
    public var penSeatNote: String?
    /// Pens are seated before a plot here, so a seated one can be aligned again.
    public var penSeatingInUse = false
    /// The tool being seated is a knife: the words change, and no test mark is cut.
    public var seatingKnife = false
    /// The label of the pause the job is waiting at: the pen to load, or a plain pause.
    public var pauseLabel: String?
    /// At a pen change the lift waits at the seating height in the sheet's margin.
    public var pauseSeatsPen = false
    /// What can be done about a plot that lost its link. Nil when nothing can: a frame
    /// pass, or a job that cannot be picked up part-way.
    public var resume: ResumeOffer?

    public init() {}

    public var deviceReady: Bool {
        link == .connected && controllerResponded && motorPowerConfirmed && !alarm
    }
}

/// Where a plot that lost its link stands on the way to going on.
public enum ResumeOffer: Equatable, Sendable {
    /// The link is still down.
    case reconnecting
    /// The plotter answers, but is still moving or its pen is being raised.
    case settling
    /// The plotter is where the plot stopped, or has found home again.
    case ready
    /// The plotter restarted or was moved: its position has to be found again.
    case needsHome
    case unavailable(String)
}

public enum WorkspaceAction: String, Equatable, Sendable {
    case refreshCables, connect, checkMachine, confirmMotorPower, unlock
    /// Switch to the simulated plotter, and back to a real one.
    case useSimulatedPlotter, useRealPlotter
    case openArtwork, checkMovement
    case chooseFile, replaceArtwork, removeArtwork, runPreflight, adjustPlacement, penSettings, backToPlacement
    case homeXY, setPaperOrigin
    case chooseArtwork, backToArtwork, framePlotArea, stopFramePass, startPlot
    case alignPen, penAlreadySeated, penIsSeated, cancelPenSeating
    case markTooFaint, markTooHeavy, markLooksGood
    case goToConnect, openMoveCalibrate
    case requestStop, holdPlot, resumePlot, retryStop
    case returnToPreflight, checkConnection, prepareAnotherPlot, goToCheck
    case resumeInterruptedPlot, homeForResume
}

public struct BarButton: Equatable, Sendable, Identifiable {
    public enum Role: String, Equatable, Sendable {
        case primary, secondary, destructive
    }

    public var action: WorkspaceAction
    public var title: String
    public var role: Role
    public var enabled: Bool

    public var id: String { action.rawValue }

    public init(_ action: WorkspaceAction, _ title: String, role: Role = .secondary, enabled: Bool = true) {
        self.action = action
        self.title = title
        self.role = role
        self.enabled = enabled
    }
}

public struct ActionBar: Equatable, Sendable {
    public var title: String
    public var detail: String
    public var buttons: [BarButton]

    public init(_ title: String, _ detail: String, _ buttons: [BarButton] = []) {
        self.title = title
        self.detail = detail
        self.buttons = buttons
    }

    public func button(_ action: WorkspaceAction) -> BarButton? {
        buttons.first { $0.action == action }
    }
}

public struct Badge: Equatable, Sendable {
    public var text: String
    public var tone: Tone

    public init(_ text: String, _ tone: Tone) {
        self.text = text
        self.tone = tone
    }
}

public struct Callout: Equatable, Sendable {
    public var tone: Tone
    public var title: String
    public var body: String

    public init(_ tone: Tone, _ title: String, _ body: String) {
        self.tone = tone
        self.title = title
        self.body = body
    }
}

public struct ChecklistRow: Equatable, Sendable, Identifiable {
    public var marker: String
    public var tone: Tone
    public var title: String
    public var detail: String

    public var id: String { title }

    public init(_ marker: String, _ tone: Tone, _ title: String, _ detail: String) {
        self.marker = marker
        self.tone = tone
        self.title = title
        self.detail = detail
    }

    public static func done(_ title: String, _ detail: String) -> ChecklistRow {
        ChecklistRow("✓", .ok, title, detail)
    }

    public var isDone: Bool { marker == "✓" }
}

public struct InfoRow: Equatable, Sendable, Identifiable {
    public var label: String
    public var value: String

    public var id: String { label }

    public init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

public enum LegendSwatch: String, Equatable, Sendable {
    case penPath, framePath, framedPath, outside, plotted, remaining
    /// The stroke a resumed plot draws a second time.
    case redraw
}

public struct LegendItem: Equatable, Sendable, Identifiable {
    public var label: String
    public var swatch: LegendSwatch

    public var id: String { label }

    public init(_ label: String, _ swatch: LegendSwatch) {
        self.label = label
        self.swatch = swatch
    }
}

public struct ProgressPanel: Equatable, Sendable {
    public var eyebrow: String
    public var fraction: Double
    public var badge: Badge
    public var fillTone: Tone
    public var line: String
    public var rows: [InfoRow]

    public var percentLabel: String { "\(Int((fraction * 100).rounded(.down)))%" }
}

/// How the bed preview should draw the path for a screen.
public enum PreviewStyle: String, Equatable, Sendable {
    case path
    case selection
    case originTarget
    case frameRequired
    case framed
    case outsideSheet
    /// Plotted and remaining parts, with the head marker while the plotter reports a position.
    case progress
    /// Plotted and remaining parts with no live position.
    case frozen
}

public enum WorkspaceLayout: String, Equatable, Sendable {
    case device, chooseArtwork, prepareOverview, placement, paperOrigin, penLayer, check, plot
}

/// The question asked before a plot is ended, as a system alert shows it.
public struct StopConfirmation: Equatable, Sendable {
    public var title: String
    /// What the plot is doing now and what stopping costs.
    public var message: String
    public var stopTitle: String
    public var cancelTitle: String
}

/// One screen of the workspace: what to say and which controls are live.
public struct WorkspaceScreen: Equatable, Sendable {
    /// Stable name, e.g. `plot.connectionLost`.
    public var id: String
    public var layout: WorkspaceLayout
    public var eyebrow: String
    public var title: String
    public var subtitle: String
    public var badge: Badge?
    public var checklistEyebrow = ""
    public var checklistTitle = ""
    public var checklist: [ChecklistRow] = []
    public var deviceRows: [InfoRow] = []
    public var callout: Callout?
    public var legend: [LegendItem] = []
    public var preview: PreviewStyle = .path
    public var progress: ProgressPanel?
    public var bar: ActionBar

    public init(
        id: String,
        layout: WorkspaceLayout,
        eyebrow: String,
        title: String,
        subtitle: String,
        bar: ActionBar
    ) {
        self.id = id
        self.layout = layout
        self.eyebrow = eyebrow
        self.title = title
        self.subtitle = subtitle
        self.bar = bar
    }
}

public struct SidebarRow: Equatable, Sendable, Identifiable {
    public var stage: WorkspaceStage
    public var subtitle: String
    public var marker: String
    public var selected: Bool
    public var enabled: Bool

    public var id: Int { stage.rawValue }
}

/// The parts that stay on screen across every stage.
public struct WorkspaceChrome: Equatable, Sendable {
    public var connection: Badge
    public var emergencyStopEnabled: Bool
    public var rows: [SidebarRow]
    public var deviceToolsEnabled: Bool
}
