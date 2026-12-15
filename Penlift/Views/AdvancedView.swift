import SwiftUI
import CNCCore

struct AdvancedView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.workspaceCompact) private var compact
    @State private var consoleInput = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Advanced")
                        .font(Theme.stepTitleFont)
                        .foregroundStyle(Theme.ink)
                    Text("Recovery tools and raw commands. Most people can ignore this once the plotter connects.")
                        .font(Theme.bodyFont)
                        .foregroundStyle(.secondary)
                    Text("Build \(BuildInfo.displayLabel)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                GlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Controller check")
                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        FirmwareFriendlyView(assessment: model.firmwareAssessment)
                        HStack(spacing: 10) {
                            Button("Check machine") { model.probe() }
                                .disabled(!model.isConnected || !model.allowsManualCommands)
                                .help("Ask the controller for its firmware version and settings")
                            Spacer()
                            // The serial speed belongs to the bridge on a network link.
                            if model.linkMedium == .usb {
                                Text("Baud rate")
                                    .font(Theme.captionFont)
                                    .foregroundStyle(.secondary)
                                TextField("", value: $model.baudRate, format: .number.grouping(.never))
                                    .frame(width: 90)
                                    .disabled(model.isConnected)
                                    .help("Serial speed used the next time you connect. Leave at 115200 unless the controller was reconfigured.")
                            }
                        }
                    }
                }

                GlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("If something goes wrong")
                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        Text("Unlock clears a locked (Alarm) state. Soft reset restarts the controller brain. Factory reset restores factory numbers — only if you know you need it.")
                            .font(Theme.captionFont)
                            .foregroundStyle(.secondary)
                        WrappingRow(spacing: 10) {
                            EmergencyStopButton(compact: true)
                            Button("Unlock") { model.unlock() }
                            Button("Soft reset") { model.softReset() }
                            Button("Factory reset…", role: .destructive) {
                                model.requestFactoryReset()
                            }
                        }
                        .disabled(!model.isConnected)
                    }
                }

                GlassPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Mirrored or backwards writing")
                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        Group {
                            Toggle("Flip left ↔ right (X)", isOn: invertBinding(axisBit: 0, name: "X", \.invertX))
                            Toggle("Flip front ↔ back (Y)", isOn: invertBinding(axisBit: 1, name: "Y", \.invertY))
                            Toggle("Flip pen lift (Z)", isOn: invertBinding(axisBit: 2, name: "the pen lift", \.invertZ))
                            Toggle("Swap rails: the long rail is the plotter's Y (X ↔ Y)", isOn: Binding(
                                get: { model.machine.axesSwapped },
                                set: { model.setRailsSwapped($0) }
                            ))
                            Toggle("Pen is up at switch-on (draws below that height)", isOn: Binding(
                                get: { model.machine.penUpAtPowerOn },
                                set: { model.setPenUpAtPowerOn($0) }
                            ))
                        }
                        .disabled(model.controllerTask != nil)
                        ControllerFeedback(showsErrors: false)
                        Button("Read from the plotter") {
                            model.refreshControllerSettingsLight()
                        }
                        .disabled(!model.isConnected || model.controllerTask != nil)
                        Text(model.controllerSettingsRead
                            ? "The switches show the plotter's own direction setting ($3). Each one waits for the head to stop, changes the plotter, reads it back, and only then moves. Home keeps seeking the same end."
                            : "The plotter's direction setting has not been read on this connection yet, so the switches show the last known values. It is read again before anything is changed.")
                            .font(Theme.captionFont)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!model.isConnected)

                GlassPanel(padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Console")
                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array(model.console.enumerated()), id: \.offset) { idx, line in
                                        Text(line)
                                            .font(.system(.caption, design: .monospaced))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .id(idx)
                                    }
                                }
                                .padding(8)
                            }
                            .frame(minHeight: 180, idealHeight: 240)
                            .onChange(of: model.console.count) { _ in
                                if let last = model.console.indices.last {
                                    proxy.scrollTo(last, anchor: .bottom)
                                }
                            }
                        }
                        HStack {
                            TextField("Send a command (G-code, $$, $I…)", text: $consoleInput)
                                .textFieldStyle(.roundedBorder)
                                .commandEntry()
                                .onSubmit { sendConsole() }
                            Button("Send") { sendConsole() }
                                .disabled(!model.isConnected || consoleInput.isEmpty)
                        }
                    }
                }
            }
            .padding(compact ? 14 : 28)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .touchControlDefaults()
    }

    private func sendConsole() {
        let line = consoleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        model.sendConsole(line)
        consoleInput = ""
    }

    /// The switch shows what the plotter last reported. Setting it asks the plotter to
    /// change; the switch moves when the plotter confirms, not before.
    private func invertBinding(
        axisBit: Int,
        name: String,
        _ keyPath: KeyPath<MachineProfile, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { model.machine[keyPath: keyPath] },
            set: { newValue in
                model.setAxisInverted(axisBit: axisBit, name: name, inverted: newValue)
            }
        )
    }
}
