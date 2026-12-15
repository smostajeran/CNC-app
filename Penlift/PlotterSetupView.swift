import CNCCore
import SwiftUI

/// Sets up a plotter one question at a time: power, direction, home, bed size, pen.
///
/// Which step is done, what stops one and what each says come from `PlotterSetup`;
/// the commands are the app model's. Nothing here decides anything about the plotter.
struct PlotterSetupView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var jogStep: Double = 10
    @State private var measuredX = ""
    @State private var measuredY = ""
    @State private var showRuler = false

    private var facts: SetupFacts { model.setupFacts }
    private var progress: SetupProgress { model.setupProgress }
    private var step: SetupStep { model.setupStep }
    private var busy: Bool { model.controllerTask != nil }

    /// An iPhone, or an iPad sharing its screen.
    private var narrow: Bool {
        #if os(macOS)
        return false
        #else
        return sizeClass == .compact
        #endif
    }

    private var blocker: String? { PlotterSetup.blocker(step, facts, progress) }
    private var stepDone: Bool { PlotterSetup.isDone(step, facts, progress) }
    /// The step's controls can be used: nothing stops it and no command is running.
    private var canAct: Bool { blocker == nil && !busy }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(WS.mist).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    stepStrip
                    VStack(alignment: .leading, spacing: 8) {
                        Text(PlotterSetup.title(step))
                            .font(WS.font(22, .semibold))
                            .foregroundColor(WS.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(PlotterSetup.lead(step, facts, progress))
                            .font(WS.font(14))
                            .foregroundColor(WS.steel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    notices
                    stepBody
                }
                .padding(narrow ? 16 : 28)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            Rectangle().fill(WS.mist).frame(height: 1)
            footer
        }
        .background(Color.white)
        .environment(\.colorScheme, .light)
        .interactiveDismissDisabled(busy || progress.measuring)
    }

    // MARK: - Frame

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                WS.eyebrow("SET UP PLOTTER", color: WS.accent)
                Text("Step \(step.rawValue + 1) of \(SetupStep.allCases.count)")
                    .font(WS.font(13, .medium))
                    .foregroundColor(WS.ink)
            }
            Spacer(minLength: 8)
            WorkspaceEmergencyStop(enabled: model.isConnected, compact: true) {
                model.halt()
            }
            Button("Close") {
                model.setCalibrationWizardOpen(false)
            }
            .buttonStyle(WorkspaceButtonStyle(height: 32, horizontalPadding: 14))
            .keyboardShortcut(.cancelAction)
            .disabled(busy)
        }
        .padding(.horizontal, narrow ? 16 : 20)
        .padding(.vertical, 12)
    }

    private var stepStrip: some View {
        HStack(spacing: narrow ? 4 : 8) {
            ForEach(SetupStep.allCases) { item in
                Button {
                    model.setupStep = item
                } label: {
                    HStack(spacing: 6) {
                        marker(for: item)
                        if !narrow || item == step {
                            Text(item.name)
                                .font(WS.font(12, item == step ? .semibold : .regular))
                                .foregroundColor(item == step ? WS.ink : WS.steel)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Step \(item.rawValue + 1), \(item.name)")
                .disabled(busy || progress.measuring)
                if item != .finish {
                    Rectangle()
                        .fill(WS.mist)
                        .frame(height: 1)
                        .frame(minWidth: 4, maxWidth: 24)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func marker(for item: SetupStep) -> some View {
        let done = item != .finish && PlotterSetup.isDone(item, facts, progress)
        let current = item == step
        let fill: Color = done ? Tone.ok.foreground : (current ? WS.accent : WS.mist)
        return ZStack {
            Circle().fill(fill).frame(width: 22, height: 22)
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.white)
            } else {
                Text("\(item.rawValue + 1)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(current ? .white : WS.steel)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Back") {
                if let previous = step.previous { model.setupStep = previous }
            }
            .buttonStyle(WorkspaceButtonStyle(height: 36, minWidth: 84))
            .disabled(step.previous == nil || busy || progress.measuring)
            Spacer(minLength: 8)
            if step == .finish {
                Button("Done") { model.finishSetup() }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 36, minWidth: 110))
                    .disabled(!PlotterSetup.readyToFinish(facts, progress) || busy)
            } else {
                if !stepDone, !narrow {
                    Text("Finish this step to go on")
                        .font(WS.font(12))
                        .foregroundColor(WS.steel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Button("Next") {
                    if let next = step.next { model.setupStep = next }
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 36, minWidth: 110))
                .disabled(!stepDone || busy)
            }
        }
        .padding(.horizontal, narrow ? 16 : 20)
        .padding(.vertical, 12)
    }

    // MARK: - What is going on

    @ViewBuilder
    private var notices: some View {
        if let task = model.controllerTask {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("\(task)…")
                    .font(WS.font(13, .semibold))
                    .foregroundColor(WS.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(Tone.info.calloutBackground))
        } else if let error = model.lastError {
            SetupNotice(tone: .danger, title: "That did not work", text: error, actionTitle: "OK") {
                model.lastError = nil
            }
        } else if let note = model.calibrationNote {
            SetupNotice(tone: .ok, title: "Done", text: note, actionTitle: "OK") {
                model.calibrationNote = nil
            }
        }
        if facts.guardStopsPen, facts.guardOn, !progress.measuring {
            SetupNotice(
                tone: .warning,
                title: "The edge guard is stopping the pen",
                text: PlotterSetup.guardText(facts),
                actionTitle: "Turn it off"
            ) {
                model.turnSoftLimitsOff()
            }
            .disabled(busy)
        }
        if let blocker {
            if facts.locked, step == .direction || step == .pen {
                SetupNotice(tone: .warning, title: "The plotter is locked", text: blocker, actionTitle: "Unlock") {
                    model.unlock()
                }
                .disabled(busy)
            } else {
                SetupNotice(tone: .warning, title: "Not yet", text: blocker)
            }
        }
    }

    // MARK: - Steps

    @ViewBuilder
    private var stepBody: some View {
        switch step {
        case .power: powerStep
        case .direction: directionStep
        case .home: homeStep
        case .bedSize: bedStep
        case .pen: penStep
        case .finish: finishStep
        }
    }

    @ViewBuilder
    private var powerStep: some View {
        if stepDone {
            SetupNotice(tone: .ok, title: "The power is on", text: "Go on to the next step.")
        } else {
            Button("Yes, the power light is on") {
                model.confirmMotorsPowered(true)
                model.setupStep = .direction
            }
            .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 40, expands: narrow))
            .disabled(!facts.connected)
        }
    }

    private var directionStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(SetupAxis.allCases) { axis in
                directionCard(axis)
            }
        }
    }

    private func directionCard(_ axis: SetupAxis) -> some View {
        let check = progress.direction(axis)
        let checkedBefore = check == .untested && facts.completedBefore
        return SetupCard {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(axis.title) rail")
                    .font(WS.font(14, .semibold))
                    .foregroundColor(WS.ink)
                Spacer(minLength: 8)
                if check == .confirmed || checkedBefore {
                    BadgeView(badge: Badge(checkedBefore ? "Checked earlier" : "Right way", .ok))
                }
            }
            Text(checkedBefore
                ? "Checked when the plotter was set up. Move the pen if you want to check again."
                : PlotterSetup.directionNote(check))
                .font(WS.font(13))
                .foregroundColor(check == .stuck ? Tone.danger.foreground : WS.steel)
                .fixedSize(horizontal: false, vertical: true)
            if check == .moved {
                WrappingRow(spacing: 8) {
                    Button("Away from the switch") { model.setupAnswer(axis, .awayFromSwitch) }
                        .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 36))
                    Button("Toward the switch") { model.setupAnswer(axis, .towardSwitch) }
                        .buttonStyle(WorkspaceButtonStyle(height: 36))
                    Button("It did not move") { model.setupAnswer(axis, .didNotMove) }
                        .buttonStyle(WorkspaceButtonStyle(height: 36))
                    Button("It moved \(axis.other.name)") { model.setupAnswer(axis, .otherRail) }
                        .buttonStyle(WorkspaceButtonStyle(height: 36))
                }
                .disabled(busy)
            }
            Button(check == .untested ? "Move the pen \(Int(PlotterSetup.testMove)) mm" : "Move the pen again") {
                model.setupTestMove(axis)
            }
            .buttonStyle(WorkspaceButtonStyle(
                kind: check == .moved || check == .confirmed || checkedBefore ? .secondary : .primary,
                height: 36
            ))
            .disabled(!canAct)
        }
    }

    @ViewBuilder
    private var homeStep: some View {
        if stepDone {
            SetupNotice(tone: .ok, title: "Home found", text: "The pen is at the home corner.")
        }
        if let turned = progress.homeTurned, !facts.homed {
            SetupNotice(
                tone: .info,
                title: "The \(turned.name) rail was turned around",
                text: "Find home again. It now runs the other way on that rail."
            )
        }
        if let problem = progress.homeProblem {
            SetupCard {
                Text("Home was not found")
                    .font(WS.font(14, .semibold))
                    .foregroundColor(Tone.danger.foreground)
                Text(problem.message)
                    .font(WS.font(13))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
                if problem.canReverseDirection {
                    WrappingRow(spacing: 8) {
                        ForEach(SetupAxis.allCases) { axis in
                            Button("\(axis.title) went the wrong way") { model.setupHomeWentWrongWay(axis) }
                                .buttonStyle(WorkspaceButtonStyle(height: 36))
                        }
                    }
                    .disabled(busy || !facts.connected || facts.switchPressed)
                }
            }
        }
        WrappingRow(spacing: 8) {
            Button(facts.homed ? "Find home again" : "Find home") {
                model.setupFindHome()
            }
            .buttonStyle(WorkspaceButtonStyle(kind: stepDone ? .secondary : .primary, height: 40, expands: narrow))
            .disabled(!canAct)
            Button("Check switches") { model.setupCheckHomeSwitches() }
                .buttonStyle(WorkspaceButtonStyle(height: 40, expands: narrow))
                .disabled(busy || !facts.connected || facts.jobRunning)
        }
    }

    @ViewBuilder
    private var bedStep: some View {
        if progress.measuring {
            measuringPad
        } else {
            let size = PlotterSetup.sizeText(facts.bedX, facts.bedY)
            if stepDone {
                SetupNotice(tone: .ok, title: "Saved: \(size)", text: PlotterSetup.guardText(facts))
            }
            WrappingRow(spacing: 8) {
                Button(stepDone ? "Measure again" : "Measure the bed") { model.setupBeginMeasuring() }
                    .buttonStyle(WorkspaceButtonStyle(kind: stepDone ? .secondary : .primary, height: 40))
                if stepDone {
                    Button("Show me the edge") { model.setupTraceEdge() }
                        .buttonStyle(WorkspaceButtonStyle(height: 40))
                } else {
                    Button("Keep \(size)") { model.setupSaveBed(x: facts.bedX, y: facts.bedY) }
                        .buttonStyle(WorkspaceButtonStyle(height: 40))
                }
            }
            .disabled(!canAct)
            if stepDone {
                Text("Show me the edge moves the raised pen once around the bed, so you can see that the size is right.")
                    .font(WS.font(12))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var measuringPad: some View {
        let measured = PlotterSetup.measuredBed(facts)
        SetupCard {
            Picker("Distance for each tap", selection: $jogStep) {
                Text("1 mm").tag(1.0)
                Text("10 mm").tag(10.0)
                Text("50 mm").tag(50.0)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 280)
            ForEach(SetupAxis.allCases) { axis in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(axis.title) rail")
                        .font(WS.font(12, .semibold))
                        .foregroundColor(WS.ink)
                    HStack(spacing: 8) {
                        Button("← Toward home") { nudge(axis, -jogStep) }
                            .buttonStyle(WorkspaceButtonStyle(height: 40, expands: true))
                        Button("Away from home →") { nudge(axis, jogStep) }
                            .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 40, expands: true))
                    }
                }
            }
            .disabled(!canAct)
        }
        switch measured {
        case .ready(let x, let y):
            SetupNotice(
                tone: .info,
                title: "The pen is \(PlotterSetup.sizeText(x, y)) from home",
                text: "When it is at the far corner, save this as the bed size. The pen then goes back home."
            )
        case .notYet(let why):
            SetupNotice(tone: .neutral, title: "Keep going", text: why)
        }
        WrappingRow(spacing: 8) {
            Button("The pen is at the far corner") {
                if case .ready(let x, let y) = measured { model.setupSaveBed(x: x, y: y) }
            }
            .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 40))
            .disabled(!canAct || !isReady(measured))
            Button("Cancel") { model.setupCancelMeasuring() }
                .buttonStyle(WorkspaceButtonStyle(height: 40))
                .disabled(busy)
        }
    }

    private func isReady(_ measured: BedMeasurement) -> Bool {
        if case .ready = measured { return true }
        return false
    }

    private func nudge(_ axis: SetupAxis, _ distance: Double) {
        model.setupJog(dx: axis == .x ? distance : 0, dy: axis == .y ? distance : 0)
    }

    @ViewBuilder
    private var penStep: some View {
        if stepDone {
            SetupNotice(tone: .ok, title: "The pen is set", text: "Do this again whenever you change the pen.")
        }
        WrappingRow(spacing: 8) {
            Button("Lower the pen") { model.penDown() }
                .buttonStyle(WorkspaceButtonStyle(height: 40))
            Button("Raise the pen") { model.penUp() }
                .buttonStyle(WorkspaceButtonStyle(height: 40))
        }
        .disabled(!canAct)
        Button("It touches the paper and lifts clear") {
            model.setupPenIsSet()
            if model.setupProgress.penSet { model.setupStep = .finish }
        }
        .buttonStyle(WorkspaceButtonStyle(kind: stepDone ? .secondary : .primary, height: 40, expands: narrow))
        .disabled(!canAct)
    }

    @ViewBuilder
    private var finishStep: some View {
        SetupCard {
            ForEach(PlotterSetup.summary(facts, progress)) { row in
                Button {
                    model.setupStep = row.step
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: row.done ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(row.done ? Tone.ok.foreground : WS.steel)
                        Text(row.step.name)
                            .font(WS.font(13, .semibold))
                            .foregroundColor(WS.ink)
                        Spacer(minLength: 8)
                        Text(row.value)
                            .font(WS.font(13))
                            .foregroundColor(row.done ? WS.steel : Tone.warning.foreground)
                            .multilineTextAlignment(.trailing)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        Button(showRuler ? "Hide the size check" : "Drawings come out the wrong size?") {
            showRuler.toggle()
        }
        .buttonStyle(WorkspaceButtonStyle(height: 34, fontSize: 12))
        if showRuler {
            rulerCheck
        }
    }

    private var rulerCheck: some View {
        let length = Int(PlotterSetup.rulerLine)
        let ready = PlotterSetup.blocker(.bedSize, facts, progress) == nil && !busy
        return SetupCard {
            Text("Check the size with a ruler")
                .font(WS.font(14, .semibold))
                .foregroundColor(WS.ink)
            Text("Put paper near the home corner. Penlift draws two lines of \(length) mm, one along each rail. Measure both and type what you find.")
                .font(WS.font(13))
                .foregroundColor(WS.steel)
                .fixedSize(horizontal: false, vertical: true)
            Button(progress.linesDrawn ? "Draw the two lines again" : "Draw the two lines") {
                model.setupDrawRulerLines()
            }
            .buttonStyle(WorkspaceButtonStyle(kind: progress.linesDrawn ? .secondary : .primary, height: 36))
            .disabled(!ready)
            if progress.linesDrawn {
                WrappingRow(spacing: 12) {
                    lengthField("Left–right line, mm", text: $measuredX)
                    lengthField("Front–back line, mm", text: $measuredY)
                }
                Button("Correct the size") {
                    model.setupApplyRuler(measuredX: number(measuredX), measuredY: number(measuredY))
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 36))
                .disabled(!ready)
            }
            if progress.sizeCorrected {
                Text("The size was corrected and the bed saved again. Draw the two lines once more to check.")
                    .font(WS.font(12))
                    .foregroundColor(Tone.ok.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func lengthField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            TextField("\(Int(PlotterSetup.rulerLine))", text: text)
                .textFieldStyle(.roundedBorder)
                .numberEntry()
                .frame(width: 130)
                .accessibilityLabel(label)
        }
    }

    /// What was typed as a length. Zero when it is not a number, which the rules refuse.
    private func number(_ text: String) -> Double {
        let cleaned = text
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)
        return Double(cleaned) ?? 0
    }
}

/// A bordered group of controls that belong together.
private struct SetupCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(WS.mist, lineWidth: 1))
    }
}

/// A tinted message, with one button when there is something to do about it.
private struct SetupNotice: View {
    let tone: Tone
    let title: String
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?

    init(tone: Tone, title: String, text: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.tone = tone
        self.title = title
        self.text = text
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(WS.font(13, .semibold))
                    .foregroundColor(tone.foreground)
                Text(text)
                    .font(WS.font(13))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(WorkspaceButtonStyle(height: 32, horizontalPadding: 12, fontSize: 12))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(tone.calloutBackground))
    }
}
