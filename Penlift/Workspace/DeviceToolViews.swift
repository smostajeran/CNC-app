import CNCCore
import SwiftUI

/// Hosts a device tool or an artwork editor inside the workspace, between the
/// sidebar and the toolbar, so Emergency Stop and the connection status stay in view.
struct DeviceToolHost: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.workspaceCompact) private var compact
    let tool: DeviceTool

    private enum MovePane: String, CaseIterable, Identifiable {
        case move = "Move"
        case calibrate = "Set up"

        var id: String { rawValue }
    }

    @State private var movePane: MovePane = .move

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, compact ? 14 : 26)
                .padding(.top, compact ? 12 : 18)
                .padding(.bottom, compact ? 10 : 12)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            // A plotter that has not been set up yet opens on the setup.
            if tool == .moveCalibrate, !model.machine.commissioningComplete {
                movePane = .calibrate
            }
        }
    }

    @ViewBuilder
    private var header: some View {
        if compact, tool == .design {
            // One row, so the paper keeps the height: the title gives way first.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 9) {
                    titleBlock
                    Spacer(minLength: 8)
                    StudioHeaderButtons()
                    studioCloseButton
                }
                HStack(alignment: .center, spacing: 9) {
                    if model.pageHasVisiblePlotContent {
                        Text(title)
                            .font(WS.font(17, .semibold))
                            .foregroundColor(WS.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else {
                        closeButton
                    }
                    Spacer(minLength: 8)
                    StudioHeaderButtons()
                }
            }
        } else if compact {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    titleBlock
                    Spacer(minLength: 8)
                    closeButton
                }
                if tool == .moveCalibrate {
                    panePicker
                } else if tool == .inkCanvas {
                    HStack(spacing: 9) {
                        Spacer(minLength: 0)
                        inkButtons
                    }
                    inkHint
                }
            }
        } else {
            HStack(alignment: .center, spacing: 12) {
                titleBlock
                if tool == .moveCalibrate {
                    panePicker
                        .frame(width: 200)
                        .padding(.leading, 8)
                }
                Spacer(minLength: 8)
                if tool == .inkCanvas {
                    inkButtons
                    closeButton
                } else if tool == .design {
                    StudioHeaderButtons()
                    studioCloseButton
                } else {
                    closeButton
                }
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            WS.eyebrow(eyebrow, color: WS.accent)
            Text(title)
                .font(WS.font(19, .semibold))
                .foregroundColor(WS.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var panePicker: some View {
        Picker("Tool", selection: $movePane) {
            ForEach(MovePane.allCases) { pane in
                Text(pane.rawValue).tag(pane)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    @ViewBuilder
    private var inkButtons: some View {
        Button("Clear") { model.clearInk() }
            .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
            .disabled(model.inkDocument.strokes.isEmpty)
        Button("Use sketch") { model.useInkSketch() }
            .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 30, horizontalPadding: 12, fontSize: 12))
            .disabled(model.inkDocument.strokes.isEmpty)
            .help("Put this sketch on the paper and get it ready to plot")
    }

    /// What the canvas shows and where the sketch goes next.
    private var inkHint: some View {
        Text(
            model.canEditInkSketch
                ? "This sketch is on the paper. Change it here, then choose Use sketch to update the artwork."
                : "Draw on the white sheet. The darker area is the rest of the bed. "
                    + "Use sketch puts the drawing on the paper, ready to place and plot."
        )
        .font(WS.font(12))
        .foregroundColor(WS.steel)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The studio's design is already on the paper, so "Use design" is the way out.
    /// With nothing on the paper there is nothing to use, and this button leaves instead.
    @ViewBuilder
    private var studioCloseButton: some View {
        if !model.pageHasVisiblePlotContent {
            closeButton
        }
    }

    private var closeButton: some View {
        Button(closeTitle) { model.deviceTool = nil }
            .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
            .keyboardShortcut(.cancelAction)
    }

    private var eyebrow: String {
        switch tool {
        case .moveCalibrate, .advanced: return "DEVICE TOOLS"
        // These make the artwork, which is the Prepare stage's job.
        case .compose, .inkCanvas, .design: return "PREPARE · ARTWORK"
        }
    }

    private var title: String {
        switch tool {
        case .moveCalibrate: return "Move & calibrate"
        case .advanced: return "Advanced"
        case .compose: return "Compose a page"
        case .inkCanvas: return "Ink canvas"
        case .design: return "Design studio"
        }
    }

    private var closeTitle: String {
        // The studio's one-row header on a phone has no room for the stage's name.
        compact && tool == .design ? "Close" : "Back to \(model.stage.title)"
    }

    @ViewBuilder
    private var content: some View {
        switch tool {
        case .moveCalibrate:
            switch movePane {
            case .move:
                MoveView { movePane = .calibrate }
            case .calibrate:
                CalibrateView { model.deviceTool = nil }
            }
        case .advanced:
            AdvancedView()
        case .compose:
            // The composer's three panes need about 1040 pt; scroll sideways below that.
            GeometryReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    ComposeGlassView()
                        .frame(width: max(proxy.size.width, 1040), height: proxy.size.height)
                }
            }
        case .inkCanvas:
            VStack(alignment: .leading, spacing: 10) {
                if !compact {
                    inkHint
                }
                InkCanvasView(
                    document: $model.inkDocument,
                    workspace: model.machine,
                    sheet: model.sheetOnBed,
                    onStrokeEnd: nil
                )
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(WS.mist, lineWidth: 1))
            }
            .padding(.horizontal, compact ? 12 : 26)
            .padding(.bottom, compact ? 12 : 22)
        case .design:
            // A small screen gives the paper every point it has: no frame around the studio.
            if compact {
                DesignStudioView()
                    .overlay(alignment: .top) { Rectangle().fill(WS.mist).frame(height: 1) }
            } else {
                DesignStudioView()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(WS.mist, lineWidth: 1))
                    .padding(.horizontal, 26)
                    .padding(.bottom, 22)
            }
        }
    }
}

/// A notice from the device layer: a failed move, an emergency stop, a finished batch page.
struct WorkspaceNotice: View {
    let title: String
    let message: String
    let tone: Tone
    var actionTitle: String?
    var action: (() -> Void)?
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(WS.font(12, .semibold))
                    .foregroundColor(tone.foreground)
                Text(message)
                    .font(WS.font(12))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(WorkspaceButtonStyle(height: 26, horizontalPadding: 10, cornerRadius: 6, fontSize: 11))
            }
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(WS.steel)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss notice")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(tone.calloutBackground))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tone.foreground.opacity(0.18), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)
        .frame(maxWidth: 380)
    }
}
