import CNCCore
import SwiftUI

/// What only a simulated plotter offers: its speed, a fresh sheet, and faults to practise on.
/// The items of a menu, so the Mac toolbar, the iPad bar and the iPhone tools menu can
/// each hold them.
struct SimulatorMenuItems: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Picker("Speed", selection: Binding(
            get: { model.simulationSpeed },
            set: { model.setSimulationSpeed($0) }
        )) {
            ForEach(SimulatedLink.speeds, id: \.self) { speed in
                Text(SimulatorMenuItems.label(for: speed)).tag(speed)
            }
        }
        .pickerStyle(.inline)
        Divider()
        Button("Load a Fresh Sheet") { model.loadFreshSimulatedSheet() }
            .disabled(model.run?.isActive == true || model.simulatedInk.isEmpty)
        Menu("Practise a Fault") {
            ForEach(AppModel.SimulatedFault.allCases) { fault in
                Button(fault.rawValue) { model.simulate(fault) }
            }
        }
        .disabled(!model.isConnected)
    }

    static func label(for speed: Double) -> String {
        speed == 1 ? "Real time" : String(format: "%.0f× faster", speed)
    }
}

/// The simulator's menu as a control of its own, beside the connection chip. Draws
/// nothing while a real plotter is in use.
struct SimulatorMenu: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if model.isSimulated {
            Menu {
                SimulatorMenuItems(model: model)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "gauge.with.dots.needle.50percent")
                        .font(.system(size: WS.textSize(11), weight: .semibold))
                    Text(String(format: "%.0f×", model.simulationSpeed))
                        .font(.system(size: WS.textSize(10), weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundColor(WS.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Simulator")
            .accessibilityValue(SimulatorMenuItems.label(for: model.simulationSpeed))
            .help("Simulated plotter: speed, a fresh sheet, and faults to practise on")
        }
    }
}
