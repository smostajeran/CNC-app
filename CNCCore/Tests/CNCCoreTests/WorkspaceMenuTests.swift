import XCTest
@testable import CNCCore

/// The Mac's Plot and View menus: every command is always listed, and one is live only
/// when the screen on show offers the same action as a button.
final class WorkspaceMenuTests: XCTestCase {
    private func screen(_ buttons: [BarButton]) -> WorkspaceScreen {
        WorkspaceScreen(
            id: "test", layout: .plot, eyebrow: "", title: "", subtitle: "",
            bar: ActionBar("", "", buttons)
        )
    }

    private func command(_ title: String, in menu: [[MenuCommand]]) -> MenuCommand? {
        menu.joined().first { $0.title == title }
    }

    func testEveryCommandIsListedEvenWhenNothingCanBeDone() {
        let menu = Workspace.plotMenu(screen([]))
        XCTAssertEqual(menu.map { $0.map(\.title) }, [
            ["Run Preflight", "Align Pen", "Frame Plot Area", "Start Plot"],
            ["Pause Plot", "Stop Plot…"],
            ["Find Home…"],
        ])
        XCTAssertTrue(menu.joined().allSatisfy { !$0.enabled })
    }

    func testAlignPenIsLiveOnlyWhileThePenWaitsToBeAligned() {
        let waiting = Workspace.plotMenu(screen([
            BarButton(.penAlreadySeated, "Already seated"), BarButton(.alignPen, "Align pen", role: .primary),
        ]))
        XCTAssertEqual(command("Align Pen", in: waiting)?.enabled, true)
        XCTAssertEqual(command("Align Pen", in: waiting)?.action, .alignPen)
        // While the lift holds the pen, the answer is given at the plotter, not from a menu.
        let holding = Workspace.plotMenu(screen([
            BarButton(.cancelPenSeating, "Cancel"), BarButton(.penIsSeated, "Pen is seated", role: .primary),
        ]))
        XCTAssertEqual(command("Align Pen", in: holding)?.enabled, false)
    }

    func testACommandIsLiveWhenTheScreenOffersItsAction() {
        let menu = Workspace.plotMenu(screen([
            BarButton(.backToArtwork, "Back to artwork"),
            BarButton(.framePlotArea, "Frame plot area", role: .primary),
        ]))
        XCTAssertEqual(command("Frame Plot Area", in: menu)?.enabled, true)
        XCTAssertEqual(command("Frame Plot Area", in: menu)?.action, .framePlotArea)
        XCTAssertEqual(command("Start Plot", in: menu)?.enabled, false)
        XCTAssertEqual(command("Run Preflight", in: menu)?.enabled, false)
    }

    func testAButtonThatIsOffKeepsItsCommandOff() {
        let menu = Workspace.plotMenu(screen([BarButton(.startPlot, "Start plot", role: .primary, enabled: false)]))
        XCTAssertEqual(command("Start Plot", in: menu)?.enabled, false)
    }

    func testPauseTurnsIntoResumeWhileThePlotIsHeld() {
        let running = Workspace.plotMenu(screen([
            BarButton(.requestStop, "Stop plot…", role: .destructive),
            BarButton(.holdPlot, "Pause plot", role: .primary),
        ]))
        XCTAssertEqual(command("Pause Plot", in: running)?.action, .holdPlot)
        XCTAssertEqual(command("Pause Plot", in: running)?.enabled, true)
        XCTAssertEqual(command("Stop Plot…", in: running)?.action, .requestStop)
        XCTAssertNil(command("Resume Plot", in: running))

        let held = Workspace.plotMenu(screen([
            BarButton(.requestStop, "Stop plot…", role: .destructive),
            BarButton(.resumePlot, "Resume plot", role: .primary),
        ]))
        XCTAssertEqual(command("Resume Plot", in: held)?.action, .resumePlot)
        XCTAssertNil(command("Pause Plot", in: held))
    }

    func testAnInterruptedPlotIsResumedFromTheMenuToo() {
        let menu = Workspace.plotMenu(screen([
            BarButton(.returnToPreflight, "Start over"),
            BarButton(.resumeInterruptedPlot, "Resume plot", role: .primary),
        ]))
        XCTAssertEqual(command("Resume Plot", in: menu)?.action, .resumeInterruptedPlot)
        XCTAssertEqual(command("Resume Plot", in: menu)?.enabled, true)
    }

    func testAFramePassIsStoppedByTheSameCommand() {
        let menu = Workspace.plotMenu(screen([BarButton(.stopFramePass, "Stop frame pass", role: .destructive)]))
        // A frame pass stops at once; there is no question, so no ellipsis.
        XCTAssertEqual(command("Stop Frame Pass", in: menu)?.action, .stopFramePass)
        XCTAssertNil(command("Stop Plot…", in: menu))
    }

    func testFindHomeAsksFirstExceptWhenAResumeNeedsIt() {
        let asks = Workspace.plotMenu(screen([BarButton(.homeXY, "Home X/Y")]))
        XCTAssertEqual(command("Find Home…", in: asks)?.action, .homeXY)
        let resume = Workspace.plotMenu(screen([BarButton(.homeForResume, "Find home", role: .primary)]))
        XCTAssertEqual(command("Find Home", in: resume)?.action, .homeForResume)
    }

    func testPreflightIsReachedFromPrepareAndFromAFinishedPlot() {
        let prepare = Workspace.plotMenu(screen([BarButton(.runPreflight, "Run preflight", role: .primary)]))
        XCTAssertEqual(command("Run Preflight", in: prepare)?.action, .runPreflight)
        let after = Workspace.plotMenu(screen([BarButton(.returnToPreflight, "Return to preflight")]))
        XCTAssertEqual(command("Run Preflight", in: after)?.action, .returnToPreflight)
    }

    // MARK: View menu

    func testTheViewMenuListsTheFourStepsAndMarksTheOneOnShow() {
        let chrome = Workspace.chrome(WorkspaceInputs(), selected: .prepare)
        let steps = Workspace.stageMenu(chrome)
        XCTAssertEqual(steps.map(\.title), ["Connect", "Prepare", "Check", "Plot"])
        XCTAssertEqual(steps.map(\.shortcut), ["1", "2", "3", "4"])
        XCTAssertEqual(steps.map(\.selected), [false, true, false, false])
        XCTAssertTrue(steps.allSatisfy(\.enabled))
    }

    func testStepsAreOffWhileARunLocksTheWorkspace() {
        var locked = Workspace.chrome(WorkspaceInputs(), selected: .plot)
        for index in locked.rows.indices { locked.rows[index].enabled = locked.rows[index].stage == .plot }
        XCTAssertEqual(Workspace.stageMenu(locked).map(\.enabled), [false, false, false, true])
    }
}
