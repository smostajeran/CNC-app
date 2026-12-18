import XCTest
@testable import CNCCore

/// The workspace when the plotter it talks to is the simulated one.
final class SimulatedWorkspaceTests: XCTestCase {
    private func simulated() -> WorkspaceInputs {
        var inputs = WorkspaceInputs()
        inputs.medium = .simulated
        inputs.portLabel = SimulatedLink.label
        return inputs
    }

    func testTheConnectScreenOffersTheSimulatedPlotterAndTheWayBack() {
        let screen = Workspace.connect(simulated())
        XCTAssertEqual(screen.id, "connect.simulated")
        XCTAssertEqual(screen.title, "Simulated plotter")
        XCTAssertEqual(screen.subtitle, "Try Penlift without a plotter. Nothing real moves.")
        XCTAssertEqual(screen.badge, Badge("Simulated", .info))
        XCTAssertEqual(screen.bar.title, "Simulated Bachin 3C TA4")
        XCTAssertEqual(screen.bar.buttons.map(\.title), ["Use a real plotter", "Connect"])
        XCTAssertEqual(screen.bar.button(.connect)?.enabled, true)
        XCTAssertEqual(screen.bar.button(.useRealPlotter)?.enabled, true)
        XCTAssertEqual(screen.callout?.title, "Nothing real moves")
    }

    func testNoCableAndNoMotorPowerAreAskedFor() {
        let screen = Workspace.connect(simulated())
        XCTAssertEqual(screen.checklist.map(\.title), ["Simulated plotter", "12 V motor power", "Controller check"])
        XCTAssertEqual(screen.checklist[0].detail, "No cable or network is needed. Choose Connect.")
        XCTAssertEqual(screen.checklist[1].tone, .ok)
        XCTAssertEqual(screen.checklist[1].detail, "Not needed: nothing real moves.")
        XCTAssertEqual(screen.deviceRows.map(\.label), ["Bed travel", "Plotter", "12 V motor power"])
        XCTAssertEqual(screen.deviceRows[2].value, "Not needed")
        // Nothing on the screen speaks of a cable.
        let words = ([screen.subtitle, screen.bar.title, screen.bar.detail, screen.callout?.body ?? ""]
            + screen.checklist.map(\.detail)).joined(separator: " ")
        XCTAssertFalse(words.contains("USB"), words)
    }

    func testAConnectedSimulatedPlotterIsNamedAsOne() {
        var inputs = simulated()
        inputs.link = .connected
        inputs.controllerResponded = true
        inputs.motorPowerConfirmed = true
        let screen = Workspace.connect(inputs)
        XCTAssertEqual(screen.id, "connect.ready")
        XCTAssertEqual(screen.subtitle, "The simulated plotter is ready. Choose what you want to plot.")
        XCTAssertEqual(screen.bar.detail, "Simulated plotter connected")
        XCTAssertEqual(screen.checklist[0].tone, .ok)
        XCTAssertNil(screen.bar.button(.useRealPlotter), "the way back is offered while offline")
        // The top bar never says a real plotter is connected.
        XCTAssertEqual(Workspace.chrome(inputs, selected: .connect).connection, Badge("Simulated", .ok))
        XCTAssertEqual(Workspace.chrome(inputs, selected: .connect).rows[0].subtitle, "Simulated plotter")
    }

    func testWhileItConnectsTheScreenNamesIt() {
        var inputs = simulated()
        inputs.link = .connecting
        let screen = Workspace.connect(inputs)
        XCTAssertEqual(screen.id, "connect.connecting")
        XCTAssertEqual(screen.bar.detail, "Opening Simulated Bachin 3C TA4 and waiting for the controller.")
    }

    func testWithNoPlotterConnectedTheSimulatedOneIsOffered() {
        // It is in the bar, which every size of window and screen shows.
        var usb = WorkspaceInputs()
        XCTAssertEqual(Workspace.connect(usb).id, "connect.offline")
        XCTAssertEqual(Workspace.connect(usb).bar.buttons.map(\.title), ["Try without a plotter", "Scan for plotter"])
        usb.portLabel = "usbserial-210"
        XCTAssertEqual(
            Workspace.connect(usb).bar.buttons.map(\.title),
            ["Try without a plotter", "Scan for plotter", "Connect"]
        )
        usb.link = .fault("The port is busy.")
        XCTAssertEqual(Workspace.connect(usb).bar.button(.useSimulatedPlotter)?.enabled, true)

        var network = WorkspaceInputs()
        network.medium = .network
        XCTAssertEqual(Workspace.connect(network).bar.buttons.map(\.title), ["Try without a plotter", "Connect"])

        // Not while a real plotter is being reached or is connected.
        usb.link = .connecting
        XCTAssertNil(Workspace.connect(usb).bar.button(.useSimulatedPlotter))
        usb.link = .connected
        XCTAssertNil(Workspace.connect(usb).bar.button(.useSimulatedPlotter))
        XCTAssertNil(Workspace.connect(usb).bar.button(.useRealPlotter))
        XCTAssertEqual(Workspace.chrome(usb, selected: .connect).connection, Badge("Connected", .ok))
    }
}
