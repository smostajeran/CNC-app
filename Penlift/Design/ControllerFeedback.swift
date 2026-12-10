import SwiftUI

/// What the plotter is being asked to do, and how the last such command ended.
///
/// Settings, homing and work zero wait for the plotter's answer in the background.
/// This shows that wait, then the confirmation or the reason it failed, next to the
/// controls that sent the command.
struct ControllerFeedback: View {
    @EnvironmentObject private var model: AppModel
    /// Show a failure here. Off where the window's alert already shows it.
    var showsErrors = true
    /// Show the confirmation here. Off where the screen has its own card for it.
    var showsNotes = true

    var body: some View {
        if let task = model.controllerTask {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("\(task)…")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(14)
            .penliftGlass(tint: Theme.steel.opacity(0.25), shape: .rect(cornerRadius: 16))
        } else if showsErrors, let error = model.lastError {
            HelpCard(
                title: "That did not work",
                message: error,
                tone: .danger,
                onDismiss: { model.lastError = nil }
            )
        } else if showsNotes, let note = model.calibrationNote {
            HelpCard(
                title: "Done",
                message: note,
                tone: .ok,
                onDismiss: { model.calibrationNote = nil }
            )
        }
    }
}
