import CNCCore
import SwiftUI
import UIKit

/// The workspace on iPhone and iPad: a top bar with the connection status and
/// Emergency Stop, then the same stages and tools as the Mac window.
struct MobileRootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var compact = UIDevice.current.userInterfaceIdiom == .phone
    @State private var short = false

    var body: some View {
        let busy = model.run?.isActive ?? false

        MobileWorkspace(model: model, compact: compact, short: short)
            // Measured without the keyboard: an iPad must not swap its sidebar for the
            // stage strip, and lose the field being typed in, when the keyboard opens.
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { measured(proxy.size) }
                        .onChange(of: proxy.size) { measured($0) }
                }
                .ignoresSafeArea(.keyboard)
            }
            .background(WS.window)
            .preferredColorScheme(.light)
            .onAppear {
                model.refreshPorts()
                UIApplication.shared.isIdleTimerDisabled = busy
            }
            // A plot can run for an hour. If the screen locked, the job would be held.
            .onChange(of: busy) { UIApplication.shared.isIdleTimerDisabled = $0 }
            .onOpenURL { model.openArtwork(url: $0) }
            .workspaceDialogs(model)
            .environment(\.openPenliftSettings, { model.showSettings = true })
            .sheet(isPresented: $model.showSettings) {
                MobileSettingsSheet(model: model)
            }
    }

    private func measured(_ size: CGSize) {
        compact = WS.isCompact(size)
        short = WS.isShort(size)
    }
}

/// Top bar and workspace for a given layout. Separate from the root so it can be
/// drawn at any size without a device of that size.
struct MobileWorkspace: View {
    @ObservedObject var model: AppModel
    let compact: Bool
    var short = false

    var body: some View {
        let inputs = model.workspaceInputs
        let tool = model.activeDeviceTool
        let chrome = Workspace.chrome(inputs, selected: model.sidebarStage)

        VStack(spacing: 0) {
            MobileTopBar(
                model: model,
                chrome: chrome,
                compact: compact,
                openTool: { model.openTool($0) },
                stop: { model.halt() }
            )
            WorkspaceBody(
                chrome: chrome,
                tool: tool,
                screen: model.workspaceScreen,
                stopDialog: model.showStopConfirmation ? Workspace.stopConfirmation(inputs) : nil
            )
        }
        .environment(\.workspaceCompact, compact)
        .environment(\.workspaceShort, short)
        .environmentObject(model)
    }
}

/// Connection status and Emergency Stop, on every screen. A compact screen has no
/// sidebar, so the device tools open from a menu here.
struct MobileTopBar: View {
    @ObservedObject var model: AppModel
    let chrome: WorkspaceChrome
    let compact: Bool
    let openTool: (DeviceTool) -> Void
    let stop: () -> Void

    var body: some View {
        HStack(spacing: compact ? 6 : 12) {
            if compact {
                ConnectionChip(badge: chrome.connection)
                Spacer(minLength: 4)
                ProjectControls(model: model, compact: true)
                toolsMenu
            } else {
                Text("Penlift")
                    .font(WS.font(17, .semibold))
                    .foregroundColor(WS.ink)
                ProjectControls(model: model)
                Spacer(minLength: 8)
                SimulatorMenu(model: model)
                ConnectionChip(badge: chrome.connection)
            }
            WorkspaceEmergencyStop(enabled: chrome.emergencyStopEnabled, compact: compact, action: stop)
        }
        .padding(.horizontal, compact ? 12 : 18)
        .frame(height: WS.toolbarHeight)
        .frame(maxWidth: .infinity)
        .background(Color.white)
        .overlay(alignment: .bottom) {
            Rectangle().fill(WS.mist).frame(height: 1)
        }
    }

    private var toolsMenu: some View {
        Menu {
            // The device tools wait for the current job to end. Settings does not: it
            // holds the optional account and touches nothing on the plotter.
            Button("Move & calibrate") { openTool(.moveCalibrate) }
                .disabled(!chrome.deviceToolsEnabled)
            Button("Advanced") { openTool(.advanced) }
                .disabled(!chrome.deviceToolsEnabled)
            // A phone's bar has no room for the simulator's own control.
            if compact, model.isSimulated {
                Menu("Simulator") { SimulatorMenuItems(model: model) }
            }
            Divider()
            Button("Settings") { model.showSettings = true }
        } label: {
            Image(systemName: "wrench.and.screwdriver")
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(WS.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Tools and settings")
        .accessibilityHint(chrome.deviceToolsEnabled ? "" : "The device tools are available when the current job has ended")
    }
}

/// Settings on iPhone and iPad: a sheet over the workspace. A wide sheet shows the list
/// of sections beside the open pane; a narrow one shows them in turn.
struct MobileSettingsSheet: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GeometryReader { proxy in
            PenliftSettingsView(
                account: model.account, machine: model.machine,
                compact: proxy.size.width < 640,
                close: { model.showSettings = false }
            )
        }
        .roomySheet()
    }
}

private extension View {
    /// On iPad a sheet is by default a narrow column; Settings reads better at page size.
    @ViewBuilder
    func roomySheet() -> some View {
        if #available(iOS 18.0, *) {
            presentationSizing(.page)
        } else {
            self
        }
    }
}
