import CNCCore
import SwiftUI

/// Hosts a device tool or an artwork editor inside the workspace, between the
/// sidebar and the toolbar, so Emergency Stop and the connection status stay in view.
struct DeviceToolHost: View {
    @EnvironmentObject private var model: AppModel
    let tool: DeviceTool

    private enum MovePane: String, CaseIterable, Identifiable {
        case move = "Move"
        case calibrate = "Calibrate"

        var id: String { rawValue }
    }

    @State private var movePane: MovePane = .move

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 26)
                .padding(.top, 18)
                .padding(.bottom, 12)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                WS.eyebrow(eyebrow, color: WS.accent)
                Text(title)
                    .font(WS.font(19, .semibold))
                    .foregroundColor(WS.ink)
                    .lineLimit(1)
            }
            if tool == .moveCalibrate {
                Picker("Tool", selection: $movePane) {
                    ForEach(MovePane.allCases) { pane in
                        Text(pane.rawValue).tag(pane)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                .padding(.leading, 8)
            }
            Spacer(minLength: 8)
            if tool == .inkCanvas {
                Button("Clear") { model.clearInk() }
                    .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
                    .disabled(model.inkDocument.strokes.isEmpty)
                Button("Use sketch") { model.useInkSketch() }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 30, horizontalPadding: 12, fontSize: 12))
                    .disabled(model.inkDocument.strokes.isEmpty)
                    .help("Use this sketch as the artwork to plot")
            }
            Button(closeTitle) { model.deviceTool = nil }
                .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
                .keyboardShortcut(.cancelAction)
        }
    }

    private var eyebrow: String {
        switch tool {
        case .moveCalibrate, .advanced: return "DEVICE TOOLS"
        case .compose, .inkCanvas: return "ARTWORK TOOLS"
        }
    }

    private var title: String {
        switch tool {
        case .moveCalibrate: return "Move & calibrate"
        case .advanced: return "Advanced"
        case .compose: return "Compose a page"
        case .inkCanvas: return "Ink canvas"
        }
    }

    private var closeTitle: String {
        "Back to \(model.stage.title)"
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
            InkCanvasView(document: $model.inkDocument, workspace: model.machine, onStrokeEnd: nil)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(WS.mist, lineWidth: 1))
                .padding(.horizontal, 26)
                .padding(.bottom, 22)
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
