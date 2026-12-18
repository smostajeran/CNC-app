import CNCCore
import Foundation

/// Using Penlift with the simulated plotter in place of a real one.
extension AppModel {
    var isSimulated: Bool { linkMedium == .simulated }

    /// A fault a person can practise recovering from on the simulated plotter.
    enum SimulatedFault: String, CaseIterable, Identifiable {
        case alarm = "Lock the plotter (alarm)"
        case lostConnection = "Drop the connection"
        case switchedOff = "Switch the plotter off and on"

        var id: String { rawValue }
    }

    /// Switches to the simulated plotter. The real plotter's setup is put aside, unchanged.
    func useSimulatedPlotter() {
        guard !isSimulated, !isConnected, connectionState != .connecting else { return }
        realPlotterSetup = machine
        linkMedium = .simulated
        machine = .simulatedBachin3CTA4
        lastError = nil
        penSeatingLost()
        recomposePage()
    }

    /// Goes back to the real plotter and its own setup. Not during a plot.
    func useRealPlotter() {
        guard isSimulated, run?.isActive != true else { return }
        if isConnected || connectionState == .connecting { disconnect() }
        linkMedium = Platform.linkMedium
        machine = realPlotterSetup ?? MachineProfile.loadFromDefaults() ?? .ta4
        realPlotterSetup = nil
        connectionState = .disconnected
        lastError = nil
        simulatedInk = []
        penSeatingLost()
        refreshPorts()
        recomposePage()
    }

    func setSimulationSpeed(_ speed: Double) {
        simulationSpeed = speed
        simulator.speed = speed
    }

    /// A blank sheet on the simulated bed. Not while the pen may be drawing.
    func loadFreshSimulatedSheet() {
        guard isSimulated, run?.isActive != true else { return }
        simulator.loadFreshSheet()
        refreshSimulatedInk()
    }

    func simulate(_ fault: SimulatedFault) {
        guard isSimulated, isConnected else { return }
        switch fault {
        case .alarm:
            // As a plotter is after a reset while it moved: locked until it is unlocked.
            simulator.putInAlarm()
        case .lostConnection:
            simulator.dropLink()
        case .switchedOff:
            simulator.dropLink()
            simulator.powerCycle()
        }
    }

    /// The simulated pen was fitted with its tip on the paper at the lift's present
    /// height: that is where the paper is for it from now on.
    func seatSimulatedPen() {
        guard isSimulated else { return }
        simulator.seatPen()
    }

    /// Copies the simulated sheet into bed millimetres for the preview.
    func refreshSimulatedInk() {
        guard isSimulated else {
            if !simulatedInk.isEmpty { simulatedInk = [] }
            return
        }
        // The plotter's own axes are the other way round from the bed's.
        let swapped = machine.axesSwapped
        let strokes = simulator.ink.map { stroke in
            stroke.map { PlotPoint(x: swapped ? $0.y : $0.x, y: swapped ? $0.x : $0.y) }
        }
        if strokes != simulatedInk { simulatedInk = strokes }
    }
}
