import CNCCore
import SwiftUI

#if os(macOS)
/// The plot workspace: sidebar, the current stage or tool, and the overlays above them.
/// Connection status and Emergency Stop live in the window toolbar on every screen.
struct WorkspaceRootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let inputs = model.workspaceInputs
        let tool = model.activeDeviceTool
        let chrome = Workspace.chrome(inputs, selected: model.sidebarStage)

        WorkspaceBody(
            chrome: chrome,
            tool: tool,
            screen: model.workspaceScreen,
            stopDialog: model.showStopConfirmation ? Workspace.stopConfirmation(inputs) : nil
        )
            .preferredColorScheme(.light)
            .toolbarBackground(Color.white, for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    ProjectControls(model: model, showsName: false)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    SimulatorMenu(model: model)
                    ConnectionChip(badge: chrome.connection)
                    WorkspaceEmergencyStop(enabled: chrome.emergencyStopEnabled) { model.halt() }
                }
            }
            .onAppear { model.refreshPorts() }
            // The window already open takes the file; without this each one opens another.
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onOpenURL { model.openArtwork(url: $0) }
            .workspaceDialogs(model)
            .environment(\.openPenliftSettings, { openWindow(id: SettingsWindow.id) })
    }
}
#endif

/// Alerts, confirmations and the calibration wizard, shared by the Mac window and the
/// iPhone and iPad root.
private struct WorkspaceDialogs: ViewModifier {
    @ObservedObject var model: AppModel

    func body(content: Content) -> some View {
        content
            .alert("Something went wrong", isPresented: Binding(
                // The calibration wizard shows errors itself, beside the control that
                // caused them; an alert cannot appear over its sheet.
                get: { model.lastError != nil && !model.showCalibrationWizard },
                set: { if !$0 { model.lastError = nil } }
            )) {
                Button("OK", role: .cancel) { model.lastError = nil }
            } message: {
                Text(model.lastError ?? "")
            }
            .alert("Reset machine settings?", isPresented: $model.confirmFactoryReset) {
                Button("Cancel", role: .cancel) {}
                Button("Reset to Factory", role: .destructive) { model.performFactoryReset() }
            } message: {
                Text("This restores the controller’s factory numbers. Drawing size and speed may change — run Check machine afterward.")
            }
            .alert("Recover unsaved work?", isPresented: $model.showAutosaveRecoveryAlert) {
                Button("Recover") { model.acceptAutosaveRecovery() }
                Button("Discard", role: .destructive) { model.discardAutosaveRecovery() }
            } message: {
                Text("Penlift closed before this work was saved. Recover it, or discard it for good?")
            }
            .alert(
                "Save changes to “\(model.projectTitle)”?",
                isPresented: Binding(
                    get: { model.pendingProjectChange != nil },
                    set: { if !$0 { model.pendingProjectChange = nil } }
                ),
                presenting: model.pendingProjectChange
            ) { change in
                Button("Save") {
                    afterDialog { model.continueProjectChange(change, savingFirst: true) }
                }
                Button("Don’t Save", role: .destructive) {
                    afterDialog { model.continueProjectChange(change, savingFirst: false) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Your changes will be lost if you don’t save them.")
            }
            .confirmationDialog(
                "Home X and Y to the end switches?",
                isPresented: $model.confirmHomeXY,
                titleVisibility: .visible
            ) {
                Button("Home X/Y") { model.homeXY() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The gantry will move until both end buttons click. Keep hands clear and remove anything that could snag the rails.")
            }
            .sheet(isPresented: $model.showCalibrationWizard) {
                PlotterSetupView()
                    .environmentObject(model)
                    .macMinimumSize(width: 760, height: 600)
            }
    }
}

/// A file dialog cannot open while the question that led to it is still closing.
@MainActor
private func afterDialog(_ work: @escaping @MainActor () -> Void) {
    #if os(macOS)
    let delay = 0.05
    #else
    let delay = 0.5
    #endif
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() }
}

extension View {
    func workspaceDialogs(_ model: AppModel) -> some View {
        modifier(WorkspaceDialogs(model: model))
    }
}

/// Sidebar plus content, or on a compact screen a stage strip above the content.
/// Separate from the root so it can be drawn without a window.
struct WorkspaceBody: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.workspaceCompact) private var compact
    let chrome: WorkspaceChrome
    let tool: DeviceTool?
    let screen: WorkspaceScreen
    let stopDialog: StopConfirmation?

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 0) {
                    // On a small screen the studio's paper needs the room the stage strip takes.
                    if tool != .design {
                        WorkspaceStageStrip(
                            chrome: chrome,
                            activeTool: tool,
                            select: { model.select(stage: $0) }
                        )
                    }
                    content
                        .overlay(alignment: .top) {
                            notice
                                .padding(.top, 10)
                                .padding(.horizontal, 12)
                        }
                }
            } else {
                HStack(spacing: 0) {
                    // Compose needs the full width for its three panes, the studio for its paper.
                    if tool != .compose, tool != .design {
                        WorkspaceSidebar(
                            chrome: chrome,
                            activeTool: tool,
                            select: { model.select(stage: $0) },
                            openTool: { model.openTool($0) }
                        )
                    }
                    content
                        .overlay(alignment: .topTrailing) {
                            notice
                                .padding(.top, 16)
                                .padding(.trailing, 26)
                        }
                }
            }
        }
        .background(WS.window)
        // The system's alert: Cancel is what Return and Escape choose, and Stop is marked
        // as the action that cannot be taken back.
        .alert(
            stopDialog?.title ?? "",
            isPresented: Binding(
                get: { stopDialog != nil },
                set: { if !$0 { model.showStopConfirmation = false } }
            ),
            presenting: stopDialog
        ) { dialog in
            Button(dialog.stopTitle, role: .destructive) { model.stopRun() }
            Button(dialog.cancelTitle, role: .cancel) { model.showStopConfirmation = false }
        } message: { dialog in
            Text(dialog.message)
        }
    }

    private var content: some View {
        ZStack {
            WS.window
            if let tool {
                DeviceToolHost(tool: tool)
            } else {
                WorkspaceStageView(screen: screen)
            }
        }
    }

    @ViewBuilder
    private var notice: some View {
        if let warning = model.motionWarning {
            let title = model.noticeTitle.isEmpty ? "Notice" : model.noticeTitle
            let serious = title == "Emergency stop" || title == "Machine locked"
            WorkspaceNotice(
                title: title,
                message: warning,
                tone: serious ? .danger : .warning,
                actionTitle: model.isAlarm && !model.isUnlocking ? "Unlock" : nil,
                action: model.isAlarm && !model.isUnlocking ? { model.unlock() } : nil,
                dismiss: { model.motionWarning = nil }
            )
        } else if let message = model.penChangeMessage, !(model.run?.isActive ?? false) {
            let canQueue = model.batch.remainingCount > 0 && model.allowsManualCommands
            WorkspaceNotice(
                title: model.batch.pages.isEmpty ? "Pen change" : "Batch",
                message: message,
                tone: .info,
                actionTitle: canQueue ? "Queue next page" : nil,
                action: canQueue ? { model.queueNextBatchPage() } : nil,
                dismiss: { model.penChangeMessage = nil }
            )
        } else if let removed = model.removedArtwork, tool == nil {
            WorkspaceNotice(
                title: "Artwork removed",
                message: "“\(removed.name)” is off the page. Paper and pen settings are unchanged.",
                tone: .info,
                actionTitle: "Undo",
                action: { model.restoreRemovedArtwork() },
                dismiss: { model.removedArtwork = nil }
            )
        }
    }
}
