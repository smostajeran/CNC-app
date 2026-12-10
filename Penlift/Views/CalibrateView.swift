import CNCCore
import SwiftUI

/// The plotter's setup at a glance: what is done, what still needs doing, and the way
/// into the step-by-step setup.
struct CalibrateView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.workspaceCompact) private var compact
    var onContinue: () -> Void

    var body: some View {
        let facts = model.setupFacts
        let progress = model.setupProgress
        let rows = PlotterSetup.summary(facts, progress)
        let open = PlotterSetup.firstOpenStep(facts, progress)
        let ready = open == .finish && facts.completedBefore
        let busy = model.controllerTask != nil

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(headline(facts: facts, open: open, ready: ready))
                        .font(WS.font(19, .semibold))
                        .foregroundColor(WS.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail(facts: facts, open: open, ready: ready))
                        .font(WS.font(13))
                        .foregroundColor(WS.steel)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if facts.guardStopsPen, facts.guardOn {
                    VStack(alignment: .leading, spacing: 8) {
                        CalloutView(callout: Callout(
                            .warning,
                            "The edge guard is stopping the pen",
                            PlotterSetup.guardText(facts)
                        ))
                        Button("Turn the edge guard off") { model.turnSoftLimitsOff() }
                            .buttonStyle(WorkspaceButtonStyle(height: 34))
                            .disabled(!facts.connected || busy)
                    }
                }

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: row.done ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(row.done ? Tone.ok.foreground : WS.steel)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.step.name)
                                    .font(WS.font(13, .semibold))
                                    .foregroundColor(WS.ink)
                                Text(row.value)
                                    .font(WS.font(12))
                                    .foregroundColor(row.done ? WS.steel : Tone.warning.foreground)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            Button(row.done ? "Redo" : "Do this") { model.openSetup(at: row.step) }
                                .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
                                .disabled(!facts.connected || busy)
                                .accessibilityLabel("\(row.done ? "Redo" : "Do") \(row.step.name)")
                        }
                        .padding(.vertical, 10)
                        if row.step != .pen {
                            Rectangle().fill(WS.mist).frame(height: 1)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(WS.mist, lineWidth: 1))

                HStack(spacing: 10) {
                    Button(primaryTitle(facts: facts, open: open, ready: ready)) {
                        model.openSetup()
                    }
                    .buttonStyle(WorkspaceButtonStyle(kind: ready ? .secondary : .primary, height: 40, expands: compact))
                    .disabled(!facts.connected || busy)
                    if ready {
                        Button("Back to \(model.stage.title)") { onContinue() }
                            .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 40, expands: compact))
                    }
                }
            }
            .padding(compact ? 14 : 28)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func headline(facts: SetupFacts, open: SetupStep, ready: Bool) -> String {
        if !facts.connected { return "Connect the plotter to set it up" }
        if ready { return "The plotter is set up" }
        if facts.completedBefore, open == .home { return "Find home to get going" }
        return facts.completedBefore ? "One step needs doing again" : "Set up the plotter"
    }

    private func detail(facts: SetupFacts, open: SetupStep, ready: Bool) -> String {
        if !facts.connected {
            return "The setup talks to the plotter, so it needs the connection first."
        }
        if ready {
            return "Nothing more to do here. Run a step again whenever you change the pen or move the plotter."
        }
        if facts.completedBefore, open == .home {
            return "The plotter forgets where the pen is when it is switched off. Finding home takes a few seconds."
        }
        return "Penlift asks one thing at a time: power, which way the pen moves, home, the size of the bed, and the pen. No numbers to look up."
    }

    private func primaryTitle(facts: SetupFacts, open: SetupStep, ready: Bool) -> String {
        if ready { return "Go through the setup again" }
        if facts.completedBefore, open == .home { return "Find home" }
        return facts.completedBefore ? "Continue the setup" : "Start the setup"
    }
}
