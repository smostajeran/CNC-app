import CNCCore
import SwiftUI

/// Connection status shown in the toolbar on every stage.
struct ConnectionChip: View {
    let badge: Badge

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(dot)
                .frame(width: 8, height: 8)
            Text(badge.text)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundColor(WS.ink)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(fill))
        .overlay(Capsule().stroke(border, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Plotter \(badge.text)")
    }

    private var dot: Color {
        switch badge.tone {
        case .ok: return Color(hex: 0x3D7353)
        case .warning: return Color(hex: 0xA15F13)
        case .danger: return WS.danger
        default: return WS.steel
        }
    }

    private var fill: Color {
        switch badge.tone {
        case .ok: return Color(hex: 0xE9F4EE)
        case .warning: return Color(hex: 0xFFF1DB)
        case .danger: return Color(hex: 0xFBEDEC)
        default: return WS.mist
        }
    }

    private var border: Color {
        switch badge.tone {
        case .ok: return Color(hex: 0xBBD6C6)
        case .warning: return Color(hex: 0xE8CF9F)
        case .danger: return Color(hex: 0xE5B7B3)
        default: return WS.mist
        }
    }
}

/// Emergency Stop: feed hold and controller reset at once. Always in the toolbar.
struct WorkspaceEmergencyStop: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 11, weight: .bold))
                Text("Emergency Stop")
                    .font(WS.font(11, .bold))
            }
            .foregroundColor(enabled ? .white : Color(hex: 0x6B6E73))
            .padding(.horizontal, 16)
            .frame(minWidth: 172)
            .frame(height: 32)
            .background(Capsule().fill(enabled ? WS.danger : Color.black.opacity(0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .keyboardShortcut(".", modifiers: .command)
        .help(
            enabled
                ? "Emergency Stop — halt the plotter and reset the controller at once (⌘.)"
                : "Emergency Stop needs an open connection to the plotter"
        )
        .accessibilityLabel("Emergency Stop")
    }
}

struct WorkspaceSidebar: View {
    let chrome: WorkspaceChrome
    let activeTool: DeviceTool?
    let select: (WorkspaceStage) -> Void
    let openTool: (DeviceTool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    WS.eyebrow("WORKSPACE", color: WS.sidebarCaption)
                    Text("Plot workspace")
                        .font(WS.font(17, .semibold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)

                VStack(spacing: 11) {
                    ForEach(chrome.rows) { row in
                        stageRow(row)
                    }
                }
            }

            Spacer(minLength: 16)

            VStack(alignment: .leading, spacing: 9) {
                WS.eyebrow("DEVICE TOOLS", color: WS.sidebarCaption)
                toolButton("Move & calibrate", .moveCalibrate)
                toolButton("Advanced", .advanced)
                Rectangle()
                    .fill(WS.sidebarDivider)
                    .frame(height: 1)
                Text("TA-4 pen plotter")
                    .font(WS.font(11, .medium))
                    .foregroundColor(WS.sidebarSublabel)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 20)
        .frame(width: WS.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(WS.sidebar)
    }

    private func stageRow(_ row: SidebarRow) -> some View {
        let selected = row.selected && activeTool == nil
        let state: String = row.marker == "✓" ? "Done" : (selected ? "Current stage" : "")
        return Button {
            select(row.stage)
        } label: {
            HStack(spacing: 10) {
                Text(row.marker)
                    .font(WS.font(10, .semibold))
                    .foregroundColor(.white)
                    .frame(width: 25, height: 25)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(selected ? WS.sidebarSelectedMarker : WS.sidebarMarker)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.stage.title)
                        .font(WS.font(13, .semibold))
                        .foregroundColor(.white)
                    Text(row.stage.subtitle)
                        .font(WS.font(10, .medium))
                        .foregroundColor(selected ? WS.sidebarSelectedSublabel : WS.sidebarSublabel)
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? WS.sidebarSelected : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .opacity(row.enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!row.enabled)
        .help(row.enabled ? row.stage.subtitle : "Available when the current job has ended")
        .accessibilityLabel("\(row.stage.title), \(row.stage.subtitle)")
        .accessibilityValue(state)
    }

    private func toolButton(_ title: String, _ tool: DeviceTool) -> some View {
        Button {
            openTool(tool)
        } label: {
            Text(title)
                .font(WS.font(12, activeTool == tool ? .semibold : .medium))
                .foregroundColor(activeTool == tool ? .white : WS.sidebarTool)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .opacity(chrome.deviceToolsEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!chrome.deviceToolsEnabled)
        .help(chrome.deviceToolsEnabled ? title : "Available when the current job has ended")
    }
}

struct WorkspaceHeading: View {
    let screen: WorkspaceScreen

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WS.eyebrow(screen.eyebrow, color: WS.accent)
            Text(screen.title)
                .font(WS.font(32, .bold))
                .foregroundColor(WS.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(screen.subtitle)
                .font(WS.font(14))
                .foregroundColor(WS.steel)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The bottom bar: what state the job is in, and the actions that apply to it.
struct WorkspaceActionBar: View {
    let bar: ActionBar
    let perform: (WorkspaceAction) -> Void

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(bar.title)
                    .font(WS.font(12, .semibold))
                    .foregroundColor(WS.ink)
                    .lineLimit(1)
                Text(bar.detail)
                    .font(WS.font(11))
                    .foregroundColor(WS.steel)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(0)
            .accessibilityElement(children: .combine)

            HStack(spacing: 9) {
                ForEach(bar.buttons) { button in
                    Button(button.title) {
                        perform(button.action)
                    }
                    .buttonStyle(WorkspaceButtonStyle(kind: button.role.buttonKind))
                    .disabled(!button.enabled)
                    .fixedSize()
                }
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 58)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(WS.mist, lineWidth: 1))
    }
}

struct ChecklistView: View {
    let rows: [ChecklistRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: 10) {
                    Text(row.marker)
                        .font(WS.font(11, .semibold))
                        .foregroundColor(row.tone.foreground)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(row.tone.background))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title)
                            .font(WS.font(13, .semibold))
                            .foregroundColor(WS.ink)
                        Text(row.detail)
                            .font(WS.font(12))
                            .foregroundColor(WS.steel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct InspectorHeader: View {
    let eyebrow: String
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WS.eyebrow(eyebrow, color: WS.accent)
            Text(title)
                .font(WS.font(18, .semibold))
                .foregroundColor(WS.ink)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Asks before a held plot is ended. Sits over the workspace, below the toolbar.
struct StopConfirmationOverlay: View {
    let dialog: StopConfirmation
    let keep: () -> Void
    let stop: () -> Void

    var body: some View {
        ZStack {
            Color(hex: 0x161927, opacity: 0.48)
                .contentShape(Rectangle())
                .onTapGesture {}

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    WS.eyebrow(dialog.eyebrow, color: Tone.danger.foreground)
                    Text(dialog.title)
                        .font(WS.font(24, .bold))
                        .foregroundColor(WS.ink)
                }
                Text(dialog.body)
                    .font(WS.font(14))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(dialog.fileName)
                        .font(WS.font(12, .semibold))
                        .foregroundColor(WS.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(dialog.stateLine)
                        .font(WS.font(12))
                        .foregroundColor(WS.steel)
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 7).fill(WS.window))
                HStack(spacing: 9) {
                    Spacer()
                    Button(dialog.keepTitle, action: keep)
                        .buttonStyle(WorkspaceButtonStyle(kind: .secondary))
                        .keyboardShortcut(.cancelAction)
                    Button(dialog.stopTitle, action: stop)
                        .buttonStyle(WorkspaceButtonStyle(kind: .danger))
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            .frame(maxWidth: 460)
            .background(RoundedRectangle(cornerRadius: 15).fill(Color.white))
            .shadow(color: Color.black.opacity(0.18), radius: 24, y: 10)
            .padding(24)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }
}
