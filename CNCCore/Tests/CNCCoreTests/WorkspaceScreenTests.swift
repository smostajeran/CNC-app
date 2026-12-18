import XCTest
@testable import CNCCore

final class WorkspaceScreenTests: XCTestCase {
    // MARK: Fixtures

    private func artwork(_ name: String = "Harbour chart.svg") -> ArtworkSummary {
        ArtworkSummary(fileName: name, layers: [PenLayerSummary(name: "Pen 1", penName: "Fineliner", passes: 1)])
    }

    private func readyMachine() -> WorkspaceInputs {
        var inputs = WorkspaceInputs()
        inputs.link = .connected
        inputs.controllerResponded = true
        inputs.motorPowerConfirmed = true
        inputs.homed = true
        inputs.softLimitsEnabled = true
        inputs.penRaised = true
        return inputs
    }

    private func readyJob() -> WorkspaceInputs {
        var inputs = readyMachine()
        inputs.artwork = artwork()
        inputs.fit = .fits
        return inputs
    }

    private func plotting(_ progress: Double = 0.62, _ mutate: (inout PlotRun) -> Void = { _ in }) -> WorkspaceInputs {
        var inputs = readyJob()
        inputs.framed = true
        var run = PlotRun(kind: .plot, estimatedTotal: 600, now: 0)
        run.streamerReported(.running, progress: progress, now: 372)
        run.tick(now: 372)
        mutate(&run)
        inputs.run = run
        return inputs
    }

    private func titles(_ bar: ActionBar) -> [String] { bar.buttons.map(\.title) }

    // MARK: Main flow

    func testWhilePreparingTheOperatorCanStopButCannotStartAnotherJob() {
        var inputs = readyJob()
        inputs.framed = true
        inputs.preparingStream = true
        XCTAssertEqual(Workspace.check(inputs).id, "check.preparing")
        XCTAssertEqual(Workspace.lockedStage(inputs), .check)
        XCTAssertFalse(Workspace.canStart(inputs))
        XCTAssertFalse(Workspace.canFrame(inputs))
        XCTAssertTrue(Workspace.chrome(inputs, selected: .check).emergencyStopEnabled)
    }

    func test01Offline() {
        let screen = Workspace.connect(WorkspaceInputs())
        XCTAssertEqual(screen.id, "connect.offline")
        XCTAssertEqual(screen.eyebrow, "01 / DEVICE")
        XCTAssertEqual(screen.title, "Connect your plotter")
        XCTAssertEqual(screen.subtitle, "Check USB and motor power before moving the pen.")
        XCTAssertEqual(screen.badge, Badge("Offline", .warning))
        XCTAssertEqual(screen.checklist.map(\.marker), ["1", "2", "3"])
        XCTAssertEqual(screen.checklist[0].detail, "Plug a USB data cable directly into your Mac.")
        XCTAssertEqual(screen.callout?.title, "USB is not motor power")
        XCTAssertEqual(screen.deviceRows.map(\.value), ["390 × 200 mm", "Not detected", "Not yet confirmed"])
        XCTAssertEqual(screen.bar.title, "Device offline")
        XCTAssertEqual(titles(screen.bar), ["Try without a plotter", "Scan for plotter"])

        let chrome = Workspace.chrome(WorkspaceInputs(), selected: .connect)
        XCTAssertEqual(chrome.connection, Badge("Offline", .neutral))
        XCTAssertFalse(chrome.emergencyStopEnabled, "nothing can be sent with no port open")
        XCTAssertEqual(chrome.rows.map(\.marker), ["01", "02", "03", "04"])
    }

    func test02Ready() {
        let screen = Workspace.connect(readyMachine())
        XCTAssertEqual(screen.id, "connect.ready")
        XCTAssertEqual(screen.title, "Plotter connected")
        XCTAssertEqual(screen.badge, Badge("Ready", .ok))
        XCTAssertTrue(screen.checklist.allSatisfy(\.isDone))
        XCTAssertEqual(screen.checklist[1].detail, "Power confirmed separately.")
        XCTAssertEqual(screen.callout?.title, "Ready for artwork")
        XCTAssertEqual(screen.bar.detail, "TA-4 connected · 12 V confirmed")
        XCTAssertEqual(titles(screen.bar), ["Check movement", "Choose artwork"])
        XCTAssertEqual(screen.bar.buttons.last?.role, .primary)
    }

    func testAMotorPowerIsNeverInferredFromUSB() {
        var inputs = readyMachine()
        inputs.motorPowerConfirmed = false
        let screen = Workspace.connect(inputs)
        XCTAssertEqual(screen.id, "connect.powerUnconfirmed")
        XCTAssertEqual(screen.title, "Confirm motor power")
        XCTAssertEqual(screen.badge, Badge("Power unconfirmed", .warning))
        XCTAssertEqual(screen.checklist.map(\.marker), ["✓", "!", "✓"])
        XCTAssertEqual(screen.checklist[1].tone, .warning)
        XCTAssertEqual(screen.deviceRows.map(\.value), ["390 × 200 mm", "Connected", "Not yet confirmed"])
        XCTAssertEqual(
            screen.callout?.body,
            "USB connection alone does not confirm motor power. Confirm only after checking the POWER light."
        )
        XCTAssertEqual(screen.bar.title, "Motion controls unavailable")
        XCTAssertEqual(titles(screen.bar), ["Choose artwork", "Confirm motor power"])

        XCTAssertFalse(inputs.deviceReady)
        XCTAssertEqual(Workspace.chrome(inputs, selected: .prepare).rows[0].marker, "01", "Connect is not ticked")

        // Nothing that moves the carriage is offered.
        inputs.artwork = artwork()
        inputs.fit = .fits
        inputs.framed = true
        XCTAssertFalse(Workspace.canFrame(inputs))
        XCTAssertFalse(Workspace.canStart(inputs))
        let origin = Workspace.prepare(inputs, tool: .paperOrigin)
        XCTAssertEqual(origin.bar.button(.homeXY)?.enabled, false)
        XCTAssertEqual(origin.bar.button(.setPaperOrigin)?.enabled, false)
        let check = Workspace.check(inputs)
        XCTAssertEqual(check.id, "check.machineNotReady")
        XCTAssertEqual(check.bar.button(.framePlotArea)?.enabled, false)
        XCTAssertNil(check.bar.button(.startPlot))
    }

    // MARK: Network link (iPhone and iPad)

    private func overNetwork(_ inputs: WorkspaceInputs = WorkspaceInputs(), host: HostDevice = .iPhone) -> WorkspaceInputs {
        var inputs = inputs
        inputs.medium = .network
        inputs.host = host
        return inputs
    }

    func testNetworkOfflineAsksForABridgeAddressNotACable() {
        var inputs = overNetwork()
        var screen = Workspace.connect(inputs)
        XCTAssertEqual(screen.id, "connect.offline")
        XCTAssertEqual(screen.subtitle, "Check the network link and motor power before moving the pen.")
        XCTAssertEqual(screen.checklist[0].title, "Network link")
        XCTAssertEqual(screen.callout?.title, "A network link is not motor power")
        XCTAssertEqual(screen.callout?.body, "This iPhone can reach a plotter even when the motors have no power.")
        XCTAssertEqual(screen.deviceRows.map(\.label), ["Bed travel", "Network link", "12 V motor power"])
        XCTAssertEqual(screen.deviceRows[1].value, "No address set")
        XCTAssertEqual(titles(screen.bar), ["Try without a plotter", "Connect"])
        XCTAssertEqual(screen.bar.button(.connect)?.enabled, false, "there is nothing to connect to yet")
        XCTAssertNil(screen.bar.button(.refreshCables), "there are no cables to scan for")

        inputs.portLabel = "192.168.4.1:23"
        screen = Workspace.connect(inputs)
        XCTAssertEqual(screen.id, "connect.found")
        XCTAssertEqual(screen.bar.title, "Bridge address set")
        XCTAssertEqual(screen.bar.detail, "192.168.4.1:23 · Connect to check the controller.")
        XCTAssertEqual(screen.bar.button(.connect)?.enabled, true)
        XCTAssertEqual(screen.deviceRows[1].value, "Not connected")

        inputs.link = .fault("Could not connect to 192.168.4.1:23: Connection refused.")
        screen = Workspace.connect(inputs)
        XCTAssertEqual(screen.id, "connect.failed")
        XCTAssertEqual(titles(screen.bar), ["Try without a plotter", "Connect"])

        XCTAssertEqual(Workspace.chrome(inputs, selected: .connect).rows[0].subtitle, "Network & motor power")
        XCTAssertEqual(Workspace.chrome(WorkspaceInputs(), selected: .connect).rows[0].subtitle, "USB & motor power")
    }

    func testMotorPowerIsNeverInferredFromANetworkLink() {
        var inputs = overNetwork(readyMachine(), host: .iPad)
        inputs.motorPowerConfirmed = false
        let screen = Workspace.connect(inputs)
        XCTAssertEqual(screen.id, "connect.powerUnconfirmed")
        XCTAssertEqual(
            screen.subtitle,
            "This iPad reaches the TA-4. Confirm the separate 12 V supply before moving the pen."
        )
        XCTAssertEqual(screen.checklist.map(\.marker), ["✓", "!", "✓"])
        XCTAssertEqual(screen.checklist[0].detail, "This iPad reaches the plotter's bridge.")
        XCTAssertEqual(
            screen.callout?.body,
            "A network link alone does not confirm motor power. Confirm only after checking the POWER light."
        )
        XCTAssertFalse(inputs.deviceReady)

        inputs.artwork = artwork()
        inputs.fit = .fits
        XCTAssertFalse(Workspace.canFrame(inputs))
        let check = Workspace.check(inputs)
        XCTAssertEqual(check.id, "check.machineNotReady")
        XCTAssertEqual(check.bar.detail, "A network link alone does not confirm motor power. Confirm it in Connect.")
    }

    func testNetworkCopyNeverMentionsUSBOrTheMac() {
        var states: [WorkspaceInputs] = []
        var inputs = overNetwork()
        states.append(inputs)
        inputs.portLabel = "plotter.local:23"
        states.append(inputs)
        for link in [LinkState.connecting, .notResponding, .fault("The network link to the plotter closed."), .connected] {
            inputs.link = link
            states.append(inputs)
        }
        inputs.controllerResponded = true
        states.append(inputs)
        inputs.alarm = true
        states.append(inputs)
        inputs.alarm = false
        inputs.motorPowerConfirmed = true
        states.append(inputs)

        for state in states {
            let screen = Workspace.connect(state)
            var text = [screen.title, screen.subtitle, screen.bar.title, screen.bar.detail]
            text += screen.bar.buttons.map(\.title)
            text += screen.checklist.flatMap { [$0.title, $0.detail] }
            text += screen.deviceRows.flatMap { [$0.label, $0.value] }
            text += [screen.callout?.title ?? "", screen.callout?.body ?? ""]
            for line in text {
                XCTAssertFalse(line.contains("USB"), "\(screen.id): \(line)")
                XCTAssertFalse(line.contains("Mac"), "\(screen.id): \(line)")
                XCTAssertFalse(line.lowercased().contains("cable"), "\(screen.id): \(line)")
            }
        }
    }

    func test03ArtworkLoaded() {
        let screen = Workspace.prepare(readyJob(), tool: .overview)
        XCTAssertEqual(screen.id, "prepare.artworkLoaded")
        XCTAssertEqual(screen.eyebrow, "02 / ARTWORK")
        XCTAssertEqual(screen.title, "Prepare your artwork")
        XCTAssertEqual(screen.badge, Badge("Artwork loaded", .info))
        XCTAssertEqual(screen.legend.map(\.label), ["Pen path"])
        XCTAssertEqual(screen.callout?.title, "A4 on the TA-4")
        XCTAssertEqual(screen.bar.detail, "Harbour chart.svg · 1 pen layer")
        XCTAssertEqual(titles(screen.bar), ["Remove", "Replace…", "Run preflight"])
        XCTAssertEqual(screen.bar.buttons.map(\.action), [.removeArtwork, .replaceArtwork, .runPreflight])
        XCTAssertEqual(screen.bar.buttons.first?.role, .destructive)
    }

    func test04FrameRequired() {
        let inputs = readyJob()
        let screen = Workspace.check(inputs)
        XCTAssertEqual(screen.id, "check.frameRequired")
        XCTAssertEqual(screen.eyebrow, "03 / PREFLIGHT")
        XCTAssertEqual(screen.title, "Check the plot area")
        XCTAssertEqual(screen.badge, Badge("Frame required", .warning))
        XCTAssertEqual(screen.checklist.map(\.marker), ["✓", "✓", "✓", "4"])
        XCTAssertEqual(screen.checklist[2].detail, "Pen 1 · Fineliner · 1 pass.")
        XCTAssertEqual(screen.checklist[3].detail, "Frame the path with the pen raised.")
        XCTAssertEqual(screen.legend.map(\.label), ["Pen path", "Frame path"])
        XCTAssertEqual(screen.bar.title, "Frame required")
        XCTAssertEqual(titles(screen.bar), ["Back to artwork", "Frame plot area"])
        XCTAssertEqual(screen.bar.button(.framePlotArea)?.enabled, true)
        XCTAssertNil(screen.bar.button(.startPlot), "Start is not offered before the frame pass")
        XCTAssertFalse(Workspace.canStart(inputs))
    }

    func test05ReadyToPlotOnlyAfterTheFramePass() {
        var inputs = readyJob()
        inputs.framed = true
        let screen = Workspace.check(inputs)
        XCTAssertEqual(screen.id, "check.ready")
        XCTAssertEqual(screen.title, "Ready to plot")
        XCTAssertEqual(screen.badge, Badge("Framed", .ok))
        XCTAssertTrue(screen.checklist.allSatisfy(\.isDone))
        XCTAssertEqual(screen.checklist[3].detail, "Frame path was traced with the pen raised.")
        XCTAssertEqual(screen.bar.detail, "Preflight passed · frame pass complete")
        XCTAssertEqual(titles(screen.bar), ["Frame again", "Start plot"])
        XCTAssertEqual(screen.bar.button(.startPlot)?.enabled, true)

        // A frame pass that is still running, or that ended early, does not unlock Start.
        var framing = readyJob()
        framing.run = PlotRun(kind: .frame, now: 0)
        let during = Workspace.check(framing)
        XCTAssertEqual(during.id, "check.framing")
        XCTAssertEqual(titles(during.bar), ["Stop frame pass"])
        XCTAssertFalse(Workspace.canStart(framing))
        XCTAssertEqual(Workspace.lockedStage(framing), .check)

        var stoppedRun = PlotRun(kind: .frame, now: 0)
        stoppedRun.stopRequested(now: 1)
        stoppedRun.stopResolved(.acknowledged(alarm: false), now: 2)
        framing.run = stoppedRun
        let after = Workspace.check(framing)
        XCTAssertEqual(after.id, "check.frameRequired")
        XCTAssertNil(after.bar.button(.startPlot))
        XCTAssertEqual(after.callout?.title, "Frame pass did not finish")
    }

    func test06InProgress() {
        let inputs = plotting()
        let screen = Workspace.plot(inputs)
        XCTAssertEqual(screen.id, "plot.running")
        XCTAssertEqual(screen.eyebrow, "04 / PLOT")
        XCTAssertEqual(screen.title, "Plotting Harbour chart")
        XCTAssertEqual(screen.badge, Badge("Plotting", .info))
        XCTAssertEqual(screen.legend.map(\.label), ["Plotted", "Remaining"])
        XCTAssertEqual(screen.progress?.eyebrow, "PLOT PROGRESS")
        XCTAssertEqual(screen.progress?.percentLabel, "62%")
        XCTAssertEqual(screen.progress?.line, "Pen 1 of 1 · Fineliner")
        XCTAssertEqual(screen.progress?.rows.map(\.label), ["Elapsed", "Remaining", "Paper"])
        XCTAssertEqual(screen.progress?.rows[0].value, "06:12")
        XCTAssertEqual(screen.progress?.rows[1].value, "≈ 03:48")
        XCTAssertEqual(screen.progress?.rows[2].value, "297 × 200 mm")
        XCTAssertEqual(titles(screen.bar), ["Stop plot…", "Pause plot"])
        XCTAssertEqual(screen.bar.button(.requestStop)?.role, .destructive)

        let chrome = Workspace.chrome(inputs, selected: .plot)
        XCTAssertEqual(chrome.rows.map(\.marker), ["✓", "✓", "✓", "04"])
        XCTAssertEqual(chrome.rows.map(\.enabled), [false, false, false, true], "navigation is locked to the run")
        XCTAssertFalse(chrome.deviceToolsEnabled)
        XCTAssertTrue(chrome.emergencyStopEnabled)
    }

    func test07PausedIsShownOnceTheControllerHolds() {
        var inputs = plotting { $0.streamerReported(.paused, progress: 0.62, now: 373) }
        let pausing = Workspace.plot(inputs)
        XCTAssertEqual(pausing.id, "plot.pausing")
        XCTAssertEqual(pausing.badge, Badge("Pausing", .warning))
        XCTAssertEqual(pausing.bar.button(.resumePlot)?.enabled, false)
        inputs.run?.controllerReported(state: "Hold:1")
        XCTAssertEqual(Workspace.plot(inputs).progress?.rows[1].value, "Pausing")
        XCTAssertEqual(Workspace.plot(inputs).bar.button(.resumePlot)?.enabled, false)

        inputs.run?.controllerReported(state: "Hold:0")
        let screen = Workspace.plot(inputs)
        XCTAssertEqual(screen.id, "plot.paused")
        XCTAssertEqual(screen.title, "Plot paused")
        XCTAssertEqual(screen.subtitle, "The plot is paused. Resume when the plot area is clear.")
        XCTAssertEqual(screen.badge, Badge("Paused", .warning))
        XCTAssertEqual(screen.progress?.rows[1].value, "Paused")
        XCTAssertEqual(screen.callout?.title, "Plot is paused")
        XCTAssertEqual(screen.bar.title, "Plot paused")
        XCTAssertEqual(titles(screen.bar), ["Stop plot…", "Resume plot"])
        XCTAssertEqual(screen.bar.button(.resumePlot)?.enabled, true)
    }

    func test08Complete() {
        let inputs = plotting { $0.streamerReported(.completed, progress: 1, now: 600) }
        let screen = Workspace.plot(inputs)
        XCTAssertEqual(screen.id, "plot.complete")
        XCTAssertEqual(screen.title, "Plot complete")
        XCTAssertEqual(screen.subtitle, "Harbour chart is finished. Remove the sheet when the carriage has stopped.")
        XCTAssertEqual(screen.badge, Badge("Complete", .ok))
        XCTAssertEqual(screen.progress?.percentLabel, "100%")
        XCTAssertEqual(screen.progress?.fillTone, .ok)
        XCTAssertEqual(screen.progress?.line, "1 of 1 pen layers finished")
        XCTAssertEqual(screen.progress?.rows[1].value, "00:00")
        XCTAssertEqual(screen.bar.detail, "Harbour chart.svg · 100% complete")
        XCTAssertEqual(titles(screen.bar), ["Back to artwork", "Prepare another plot"])
        XCTAssertEqual(Workspace.chrome(inputs, selected: nil).rows.map(\.marker), ["✓", "✓", "✓", "✓"])
        XCTAssertNil(Workspace.lockedStage(inputs))
    }

    // MARK: Prepare tools

    func testPrepare01ChooseArtworkNeedsNoPlotter() {
        let screen = Workspace.prepare(WorkspaceInputs(), tool: .overview)
        XCTAssertEqual(screen.id, "prepare.chooseArtwork")
        XCTAssertEqual(screen.title, "Create or open artwork")
        XCTAssertEqual(screen.checklistTitle, "More ways to start")
        XCTAssertEqual(screen.callout?.title, "Next: place on paper")
        XCTAssertEqual(screen.bar.title, "No artwork loaded")
        XCTAssertEqual(screen.bar.detail, "You can prepare artwork without a connected plotter.")
        XCTAssertTrue(screen.bar.buttons.isEmpty)
        // Placement and pen tools fall back to the chooser until there is artwork.
        XCTAssertEqual(Workspace.prepare(WorkspaceInputs(), tool: .placement).id, "prepare.chooseArtwork")
    }

    func testPrepare02Placement() {
        var inputs = readyJob()
        let screen = Workspace.prepare(inputs, tool: .placement)
        XCTAssertEqual(screen.id, "prepare.placement")
        XCTAssertEqual(screen.title, "Adjust artwork placement")
        XCTAssertEqual(screen.badge, Badge("Fits on sheet", .ok))
        XCTAssertEqual(screen.checklistTitle, "Placement")
        XCTAssertEqual(screen.preview, .selection)
        XCTAssertEqual(screen.bar.title, "Artwork fits inside the sheet")
        XCTAssertEqual(screen.bar.detail, "Position shown relative to the paper origin.")
        XCTAssertEqual(titles(screen.bar), ["Pen settings", "Run preflight"])

        inputs.fit = .outsideSheet([.right, .top])
        let outside = Workspace.prepare(inputs, tool: .placement)
        XCTAssertEqual(outside.badge, Badge("Outside sheet", .danger))
        XCTAssertEqual(outside.bar.title, "Artwork crosses the right and top edges of the sheet")
        XCTAssertEqual(outside.preview, .outsideSheet)
    }

    func testPrepare03PaperOrigin() {
        var inputs = readyJob()
        let screen = Workspace.prepare(inputs, tool: .paperOrigin)
        XCTAssertEqual(screen.id, "prepare.paperOrigin")
        XCTAssertEqual(screen.eyebrow, "02 / PAPER SETUP")
        XCTAssertEqual(screen.title, "Set the paper origin")
        XCTAssertEqual(screen.badge, Badge("Pen raised", .info))
        XCTAssertEqual(screen.checklistTitle, "Jog the pen")
        XCTAssertEqual(screen.legend.map(\.label), ["Paper-origin target"])
        XCTAssertEqual(screen.callout?.title, "Before moving")
        XCTAssertEqual(screen.bar.title, "Paper origin not confirmed for this plot")
        XCTAssertEqual(screen.bar.detail, "Set the corner before returning to placement.")
        XCTAssertEqual(titles(screen.bar), ["Home X/Y", "Set paper origin"])
        XCTAssertEqual(screen.bar.button(.setPaperOrigin)?.enabled, true)

        // The machine position is only meaningful after homing.
        inputs.homed = false
        let unhomed = Workspace.prepare(inputs, tool: .paperOrigin)
        XCTAssertEqual(unhomed.bar.button(.homeXY)?.enabled, true)
        XCTAssertEqual(unhomed.bar.button(.setPaperOrigin)?.enabled, false)

        inputs.homed = true
        inputs.paperOriginConfirmed = true
        inputs.sheet.originX = 32.5
        let confirmed = Workspace.prepare(inputs, tool: .paperOrigin)
        XCTAssertEqual(confirmed.bar.title, "Paper origin set")
        XCTAssertEqual(confirmed.bar.detail, "X 32.5 · Y 0.0 mm on the bed.")
        XCTAssertEqual(titles(confirmed.bar), ["Home X/Y", "Set paper origin", "Back to placement"])

        // The tool opens without artwork, and stays honest when offline.
        var offline = WorkspaceInputs()
        offline.penRaised = true
        let noPlotter = Workspace.prepare(offline, tool: .paperOrigin)
        XCTAssertEqual(noPlotter.id, "prepare.paperOrigin")
        XCTAssertNil(noPlotter.badge, "pen height is unknown without a connection")
        XCTAssertEqual(noPlotter.bar.button(.homeXY)?.enabled, false)
    }

    func testPrepare04PenLayer() {
        let screen = Workspace.prepare(readyJob(), tool: .penLayer)
        XCTAssertEqual(screen.id, "prepare.penLayer")
        XCTAssertEqual(screen.title, "Set up the pen layer")
        XCTAssertEqual(screen.badge, Badge("Pen 1 selected", .info))
        XCTAssertEqual(screen.checklistTitle, "Pen settings")
        XCTAssertEqual(screen.callout?.title, "Match preset to physical pen")
        XCTAssertEqual(screen.bar.title, "One pen layer ready to review")
        XCTAssertEqual(screen.bar.detail, "Harbour chart.svg · Pen 1 · 1 pass.")
        XCTAssertEqual(titles(screen.bar), ["Back to placement", "Run preflight"])
    }

    // MARK: Recovery states

    func testBFramingIsBlockedUntilTheArtworkFits() {
        var inputs = readyJob()
        inputs.fit = .outsideSheet([.right])
        inputs.framed = true // stale: must not matter
        let screen = Workspace.check(inputs)
        XCTAssertEqual(screen.id, "check.outsidePaper")
        XCTAssertEqual(screen.title, "Artwork extends past the paper")
        XCTAssertEqual(
            screen.subtitle,
            "Preflight found part of Harbour chart outside the selected sheet. Adjust the placement before framing."
        )
        XCTAssertEqual(screen.badge, Badge("Outside paper", .danger))
        XCTAssertEqual(screen.checklist.map(\.marker), ["✓", "!", "✓", "–"])
        XCTAssertEqual(screen.checklist[1].title, "Artwork outside paper")
        XCTAssertEqual(screen.checklist[1].detail, "Part of the path crosses the right edge of the sheet.")
        XCTAssertEqual(screen.checklist[3].title, "Frame pass unavailable")
        XCTAssertEqual(screen.legend.map(\.label), ["Pen path", "Outside sheet"])
        XCTAssertEqual(
            screen.callout?.body,
            "In Prepare, move the artwork left or reduce its size so the entire path is inside the paper."
        )
        XCTAssertEqual(screen.bar.title, "Preflight blocked")
        XCTAssertEqual(titles(screen.bar), ["Frame plot area", "Adjust artwork"])
        XCTAssertEqual(screen.bar.button(.framePlotArea)?.enabled, false)
        XCTAssertNil(screen.bar.button(.startPlot))
        XCTAssertFalse(Workspace.canFrame(inputs))
        XCTAssertFalse(Workspace.canStart(inputs))

        // Other blockers behave the same way.
        var blocked = readyJob()
        blocked.jobIssues = ["Pen-down height is below the calibrated limit."]
        XCTAssertEqual(Workspace.check(blocked).bar.button(.framePlotArea)?.enabled, false)
        blocked = readyJob()
        blocked.fit = .sheetOutsideBed
        XCTAssertEqual(Workspace.check(blocked).id, "check.paperOutsideBed")
        XCTAssertFalse(Workspace.canFrame(blocked))
        blocked = readyJob()
        blocked.homed = false
        XCTAssertEqual(Workspace.check(blocked).bar.buttons.last?.action, .openMoveCalibrate)
        XCTAssertFalse(Workspace.canFrame(blocked))
    }

    func testMachineFindingBlocksFramingWithoutBlamingTheArtwork() {
        var inputs = readyJob()
        inputs.machineIssues = ["The plotter has not reported its work offset yet."]
        let screen = Workspace.check(inputs)
        XCTAssertEqual(screen.id, "check.machineNotReady")
        XCTAssertEqual(screen.badge, Badge("Plotter not ready", .warning))
        XCTAssertEqual(screen.checklist.first?.title, "Machine position")
        XCTAssertEqual(screen.checklist.first?.detail, "The plotter has not reported its work offset yet.")
        XCTAssertEqual(screen.bar.title, "Plotter not ready")
        XCTAssertEqual(titles(screen.bar), ["Frame plot area", "Move & calibrate"])
        XCTAssertEqual(screen.bar.button(.framePlotArea)?.enabled, false)
        XCTAssertNil(screen.bar.button(.backToArtwork))
        XCTAssertFalse(Workspace.canFrame(inputs))
        XCTAssertFalse(Workspace.canStart(inputs))

        // A problem with the drawing itself still takes the user back to the artwork.
        inputs.jobIssues = ["Z reaches 9.00 mm above travel limit 8 mm."]
        XCTAssertEqual(Workspace.check(inputs).id, "check.jobBlocked")
    }

    // MARK: A plot that lost its link and can go on

    private func interrupted(_ offer: ResumeOffer?, online: Bool = true) -> WorkspaceScreen {
        var inputs = plotting(0.47) { $0.linkLost(portOpen: false, now: 380) }
        inputs.link = online ? .connected : .offline
        inputs.controllerResponded = online
        inputs.motorPowerConfirmed = false
        inputs.resume = offer
        return Workspace.plot(inputs)
    }

    func testWhileTheLinkIsDownTheScreenSaysItIsTryingAgain() {
        let screen = interrupted(.reconnecting, online: false)
        XCTAssertEqual(screen.id, "plot.connectionLost")
        XCTAssertEqual(screen.badge, Badge("Reconnecting", .danger))
        XCTAssertEqual(screen.callout?.tone, .danger, "the keep-clear warning stays")
        XCTAssertEqual(screen.bar.title, "Trying to reconnect")
        XCTAssertEqual(screen.bar.detail, "Penlift will offer to resume once the plotter answers.")
        XCTAssertEqual(titles(screen.bar), ["Resume plot", "Check connection"])
        XCTAssertEqual(screen.bar.button(.resumeInterruptedPlot)?.enabled, false)
    }

    func testAPlotterThatIsBackButStillMovingIsWaitedFor() {
        let screen = interrupted(.settling)
        XCTAssertEqual(screen.id, "plot.connectionLost")
        XCTAssertEqual(screen.badge, Badge("Plotter is back", .warning))
        XCTAssertEqual(screen.bar.title, "The plotter is back")
        XCTAssertEqual(screen.bar.detail, "Waiting for it to stop, then raising the pen.")
        XCTAssertEqual(titles(screen.bar), ["Start over", "Resume plot"])
        XCTAssertEqual(screen.bar.button(.resumeInterruptedPlot)?.enabled, false)
    }

    func testAPlotThatCanGoOnOffersResume() {
        let screen = interrupted(.ready)
        XCTAssertEqual(screen.id, "plot.interrupted")
        XCTAssertEqual(screen.title, "Plot interrupted at 47%")
        XCTAssertEqual(screen.subtitle, "Harbour chart stopped when the connection dropped. The pen is raised.")
        XCTAssertEqual(screen.badge, Badge("Interrupted", .warning))
        XCTAssertEqual(screen.legend.map(\.label), ["Plotted", "Drawn again", "Remaining"])
        XCTAssertEqual(screen.legend.map(\.swatch), [.plotted, .redraw, .remaining])
        XCTAssertEqual(screen.preview, .frozen)
        XCTAssertEqual(screen.callout?.tone, .warning)
        XCTAssertEqual(screen.callout?.title, "Before you resume")
        XCTAssertEqual(
            screen.callout?.body,
            "Check that the plotter's power light is on and the paper has not moved. "
                + "Resume draws the interrupted stroke again, then carries on."
        )
        XCTAssertEqual(screen.progress?.eyebrow, "PROGRESS WHEN IT STOPPED")
        XCTAssertEqual(screen.progress?.percentLabel, "47%")
        XCTAssertEqual(screen.progress?.badge, Badge("Ready to resume", .warning))
        XCTAssertEqual(screen.bar.title, "Ready to resume")
        XCTAssertEqual(titles(screen.bar), ["Start over", "Resume plot"])
        XCTAssertEqual(screen.bar.button(.resumeInterruptedPlot)?.enabled, true)
        XCTAssertEqual(screen.bar.button(.resumeInterruptedPlot)?.role, .primary)
        XCTAssertNil(screen.bar.button(.resumePlot), "Resume here is not the resume of a held plot")
    }

    func testAPlotterThatRestartedHasToFindHomeFirst() {
        let screen = interrupted(.needsHome)
        XCTAssertEqual(screen.id, "plot.interrupted.needsHome")
        XCTAssertEqual(screen.title, "Plot interrupted at 47%")
        XCTAssertEqual(screen.callout?.title, "Find home first")
        XCTAssertEqual(
            screen.callout?.body,
            "The plotter restarted or was moved, so it no longer knows where the pen is. "
                + "Check that its power light is on and the paper has not moved, then find home."
        )
        XCTAssertEqual(screen.bar.title, "Find home to resume")
        XCTAssertEqual(titles(screen.bar), ["Start over", "Find home"])
        XCTAssertEqual(screen.bar.button(.homeForResume)?.role, .primary)
        XCTAssertNil(screen.bar.button(.resumeInterruptedPlot))
    }

    func testAPlotThatCannotGoOnSaysWhy() {
        let screen = interrupted(.unavailable("This plotter has no home switches, so its position cannot be found again."))
        XCTAssertEqual(screen.id, "plot.connectionLost")
        XCTAssertEqual(screen.bar.title, "Resume unavailable")
        XCTAssertEqual(screen.bar.detail, "This plotter has no home switches, so its position cannot be found again.")
        XCTAssertEqual(titles(screen.bar), ["Return to preflight"])
    }

    func testAFramePassThatLostItsLinkIsNeverOfferedResume() {
        var inputs = plotting(0.3) { $0.linkLost(portOpen: false, now: 380) }
        inputs.resume = nil
        inputs.link = .connected
        inputs.controllerResponded = true
        XCTAssertEqual(Workspace.plot(inputs).bar.title, "Resume unavailable")
    }

    func testCConnectionLostShowsLastProgressAndDisablesResume() {
        var inputs = plotting(0.47) { $0.linkLost(portOpen: false, now: 380) }
        inputs.link = .offline
        inputs.controllerResponded = false
        inputs.motorPowerConfirmed = false
        let screen = Workspace.plot(inputs)
        XCTAssertEqual(screen.id, "plot.connectionLost")
        XCTAssertEqual(screen.title, "Plotter connection lost")
        XCTAssertEqual(
            screen.subtitle,
            "Harbour chart was in progress when the plotter stopped responding. Its current state is unknown."
        )
        XCTAssertEqual(screen.badge, Badge("Connection lost", .danger))
        XCTAssertEqual(screen.legend.map(\.label), ["Plotted", "Unconfirmed"])
        XCTAssertEqual(screen.preview, .frozen, "no live head position is drawn")
        XCTAssertEqual(screen.progress?.eyebrow, "LAST REPORTED PROGRESS")
        XCTAssertEqual(screen.progress?.percentLabel, "47%")
        XCTAssertEqual(screen.progress?.badge, Badge("Offline", .danger))
        XCTAssertEqual(screen.progress?.line, "No live position available")
        XCTAssertEqual(screen.progress?.rows.map(\.label), ["Last elapsed", "Remaining", "Paper"])
        XCTAssertEqual(screen.progress?.rows[1].value, "Unknown")
        XCTAssertEqual(
            screen.callout?.body,
            "Penlift cannot confirm motion has stopped. The on-screen Emergency Stop cannot reach the plotter while it is offline."
        )
        XCTAssertEqual(screen.bar.title, "Resume unavailable")
        XCTAssertEqual(titles(screen.bar), ["Resume plot", "Check connection"])
        XCTAssertEqual(screen.bar.button(.resumePlot)?.enabled, false)
        XCTAssertEqual(screen.bar.button(.checkConnection)?.enabled, true)

        let chrome = Workspace.chrome(inputs, selected: .plot)
        XCTAssertEqual(chrome.connection, Badge("Offline", .neutral))
        XCTAssertFalse(chrome.emergencyStopEnabled)
        XCTAssertEqual(chrome.rows[0].marker, "01", "a lost plotter is not shown as connected")

        // Reconnecting does not make the run resumable.
        var back = plotting(0.47) { $0.linkLost(portOpen: false, now: 380) }
        back.motorPowerConfirmed = false
        let afterReconnect = Workspace.plot(back)
        XCTAssertEqual(afterReconnect.bar.button(.resumePlot)?.enabled, false)
        XCTAssertEqual(afterReconnect.bar.buttons.last?.action, .returnToPreflight)

        // A silent controller on an open port: Emergency Stop is still sent, with a caveat.
        var quiet = plotting(0.47) { $0.linkLost(portOpen: true, now: 380) }
        quiet.link = .notResponding
        XCTAssertEqual(Workspace.plot(quiet).progress?.badge, Badge("Not responding", .danger))
        XCTAssertEqual(Workspace.plot(quiet).bar.button(.resumePlot)?.enabled, false)
        XCTAssertTrue(Workspace.chrome(quiet, selected: .plot).emergencyStopEnabled)
        XCTAssertEqual(Workspace.chrome(quiet, selected: .plot).connection, Badge("Not responding", .warning))
    }

    func testTheStopQuestionForAMovingPlotSaysItIsPausing() {
        // Stop holds a moving plot while the question is on screen. The alert is written
        // the instant Stop is pressed, before the plotter has reported the hold.
        XCTAssertEqual(
            Workspace.stopConfirmation(plotting())?.message.components(separatedBy: ". ").first,
            "Harbour chart.svg is pausing at 62%"
        )
    }

    func testTheStopQuestionSaysWhatThePlotIsDoing() {
        let waiting = plotting { $0.streamerReported(.waitingForPenChange, progress: 0.62, now: 373) }
        XCTAssertEqual(
            Workspace.stopConfirmation(waiting)?.message.components(separatedBy: ". ").first,
            "Harbour chart.svg is waiting for a pen change at 62%"
        )
        let pausing = plotting { $0.streamerReported(.paused, progress: 0.62, now: 373) }
        XCTAssertEqual(
            Workspace.stopConfirmation(pausing)?.message.components(separatedBy: ". ").first,
            "Harbour chart.svg is pausing at 62%"
        )
    }

    func testAStopThatLeftThePlotterLockedWarnsThatThePenMayBeDown() {
        // A stop holds and resets the plotter with the pen where it was. The app raises it
        // afterwards, but a locked plotter takes no move, so the pen may rest on the sheet.
        let locked = plotting {
            $0.stopRequested(now: 381)
            $0.stopResolved(.acknowledged(alarm: true), now: 382)
        }
        XCTAssertEqual(
            Workspace.plot(locked).callout?.body,
            "The controller came back locked, so the pen may still be on the paper. Unlock it in Connect and "
                + "home X/Y, then run preflight and frame the sheet again."
        )
        let free = plotting {
            $0.stopRequested(now: 381)
            $0.stopResolved(.acknowledged(alarm: false), now: 382)
        }
        XCTAssertEqual(
            Workspace.plot(free).callout?.body,
            "The pen is raised. Check the paper and pen, then run preflight and frame the sheet again."
        )
    }

    func testDStopConfirmationKeepsTheJobPausedUntilConfirmed() {
        let inputs = plotting {
            $0.streamerReported(.paused, progress: 0.62, now: 373)
            $0.controllerReported(state: "Hold:0")
        }
        let dialog = try! XCTUnwrap(Workspace.stopConfirmation(inputs))
        // A system alert: a question, what stopping costs, a named action and Cancel.
        XCTAssertEqual(dialog.title, "Stop this plot?")
        XCTAssertEqual(
            dialog.message,
            "Harbour chart.svg is paused at 62%. Stopping ends this run. Your artwork stays open, but you'll "
                + "need to run preflight and frame the sheet before starting again."
        )
        XCTAssertEqual(dialog.stopTitle, "Stop Plot")
        XCTAssertEqual(dialog.cancelTitle, "Cancel")
        // The screen underneath is still the paused plot.
        XCTAssertEqual(Workspace.plot(inputs).id, "plot.paused")

        XCTAssertNil(Workspace.stopConfirmation(readyJob()))
        XCTAssertNil(Workspace.stopConfirmation(plotting { $0.linkLost(portOpen: false, now: 1) }))
    }

    func testEStoppedIsShownOnlyAfterTheControllerAcknowledges() {
        var inputs = plotting { $0.stopRequested(now: 373) }
        let stopping = Workspace.plot(inputs)
        XCTAssertEqual(stopping.id, "plot.stopping")
        XCTAssertNotEqual(stopping.title, "Plot stopped")
        XCTAssertNotEqual(stopping.badge?.text, "Stopped")
        XCTAssertNotEqual(stopping.progress?.badge.text, "Stopped")
        XCTAssertTrue(stopping.bar.buttons.allSatisfy { !$0.enabled })
        XCTAssertEqual(Workspace.lockedStage(inputs), .plot)

        inputs.run?.stopResolved(.unconfirmed, now: 380)
        let unconfirmed = Workspace.plot(inputs)
        XCTAssertEqual(unconfirmed.id, "plot.stopUnconfirmed")
        XCTAssertNotEqual(unconfirmed.badge?.text, "Stopped")
        XCTAssertEqual(unconfirmed.bar.button(.resumePlot)?.enabled, false)
        XCTAssertEqual(unconfirmed.bar.button(.retryStop)?.enabled, true)
        XCTAssertEqual(Workspace.lockedStage(inputs), .plot)

        inputs.run?.stopRequested(now: 381)
        inputs.run?.stopResolved(.acknowledged(alarm: false), now: 382)
        inputs.framed = false
        let screen = Workspace.plot(inputs)
        XCTAssertEqual(screen.id, "plot.stopped")
        XCTAssertEqual(screen.title, "Plot stopped")
        XCTAssertEqual(screen.subtitle, "The plotter acknowledged the stop. Harbour chart is still open.")
        XCTAssertEqual(screen.badge, Badge("Stopped", .warning))
        XCTAssertEqual(screen.legend.map(\.label), ["Plotted", "Unplotted"])
        XCTAssertEqual(screen.progress?.eyebrow, "FINAL PLOT PROGRESS")
        XCTAssertEqual(screen.progress?.badge, Badge("Stopped", .warning))
        XCTAssertEqual(screen.progress?.line, "Run ended before completion")
        XCTAssertEqual(screen.progress?.rows.map(\.label), ["Elapsed", "Paper"])
        XCTAssertEqual(screen.callout?.title, "Before plotting again")
        XCTAssertEqual(screen.bar.title, "Run ended at 62%")
        XCTAssertEqual(screen.bar.detail, "This run can't be resumed. Start a new run from preflight.")
        XCTAssertEqual(titles(screen.bar), ["Return to preflight"])
        XCTAssertNil(Workspace.lockedStage(inputs))
        // Starting again needs a fresh frame pass.
        XCTAssertFalse(Workspace.canStart(inputs))
        XCTAssertEqual(Workspace.check(inputs).id, "check.frameRequired")
    }

    // MARK: Hold, Stop and Emergency Stop stay distinct

    func testHoldStopAndEmergencyStopLeadToDifferentStates() {
        let held = plotting {
            $0.streamerReported(.paused, progress: 0.62, now: 373)
            $0.controllerReported(state: "Hold:0")
        }
        let stopped = plotting {
            $0.stopRequested(now: 373)
            $0.stopResolved(.acknowledged(alarm: false), now: 374)
        }
        let halted = plotting { $0.emergencyStopped(now: 373) }

        let screens = [held, stopped, halted].map(Workspace.plot)
        XCTAssertEqual(screens.map(\.id), ["plot.paused", "plot.stopped", "plot.emergencyStopped"])
        XCTAssertEqual(Set(screens.map(\.title)).count, 3)
        XCTAssertEqual(screens[0].bar.button(.resumePlot)?.enabled, true, "only a hold can resume")
        XCTAssertNil(screens[1].bar.button(.resumePlot))
        XCTAssertNil(screens[2].bar.button(.resumePlot))
        XCTAssertNotEqual(screens[2].badge?.text, "Stopped", "an emergency stop is not an acknowledged stop")
        XCTAssertNotEqual(screens[2].progress?.badge.text, "Stopped")
    }

    // MARK: Live data only

    func testCopyUsesTheLoadedJobNotSampleData() {
        var inputs = plotting(0.08)
        inputs.artwork = ArtworkSummary(
            fileName: "invite-back.gcode",
            isGCodeFile: true
        )
        inputs.sheet = SheetSummary(name: "A5 landscape", widthMm: 210, heightMm: 148, originX: 12, originY: 4)
        let screen = Workspace.plot(inputs)
        XCTAssertEqual(screen.title, "Plotting invite-back")
        XCTAssertEqual(screen.progress?.percentLabel, "8%")
        XCTAssertEqual(screen.progress?.line, "G-code file")
        XCTAssertEqual(screen.progress?.rows.last?.value, "210 × 148 mm")
        let overview = Workspace.prepare(inputs, tool: .overview)
        XCTAssertEqual(overview.bar.detail, "invite-back.gcode · G-code file")
        XCTAssertEqual(overview.callout?.title, "A5 landscape on the TA-4")
        XCTAssertEqual(Workspace.check(inputs).checklist[2].detail, "Feeds and pen moves come from the G-code file.")

        var fresh = PlotRun(kind: .plot, now: 0)
        fresh.tick(now: 2)
        inputs.run = fresh
        XCTAssertEqual(Workspace.plot(inputs).progress?.rows[1].value, "Estimating…", "no invented timings")
        XCTAssertEqual(Workspace.clock(4000), "1:06:40")
    }

    // MARK: Connect edge states

    func testConnectStatesBetweenOfflineAndReady() {
        var inputs = WorkspaceInputs()
        inputs.portLabel = "usbserial-1420"
        XCTAssertEqual(titles(Workspace.connect(inputs).bar), ["Try without a plotter", "Scan for plotter", "Connect"])
        XCTAssertEqual(Workspace.connect(inputs).deviceRows[1].value, "Found, not connected")

        inputs.link = .connecting
        XCTAssertEqual(Workspace.connect(inputs).bar.button(.connect)?.enabled, false)

        inputs.link = .connected
        let unchecked = Workspace.connect(inputs)
        XCTAssertEqual(unchecked.id, "connect.awaitingController")
        XCTAssertEqual(titles(unchecked.bar), ["Check machine"])
        XCTAssertEqual(unchecked.checklist.map(\.isDone), [true, false, false])

        inputs.controllerResponded = true
        inputs.motorPowerConfirmed = true
        inputs.alarm = true
        let locked = Workspace.connect(inputs)
        XCTAssertEqual(locked.id, "connect.locked")
        XCTAssertEqual(locked.bar.buttons.last?.action, .unlock)
        XCTAssertFalse(inputs.deviceReady)

        inputs.link = .fault("Device not configured")
        XCTAssertEqual(Workspace.connect(inputs).bar.detail, "Device not configured")
        XCTAssertEqual(Workspace.connect(inputs).checklist.map(\.isDone), [false, false, false])
    }

    // MARK: Pen change

    private func waitingForPen(label: String?) -> WorkspaceScreen {
        var inputs = plotting { $0.streamerReported(.waitingForPenChange, progress: 0.4, now: 373) }
        inputs.pauseLabel = label
        return Workspace.plot(inputs)
    }

    func testPenChangeScreenNamesThePenToLoad() {
        let screen = waitingForPen(label: "Fineliner 0.3 mm, black")
        XCTAssertEqual(screen.id, "plot.penChange")
        XCTAssertEqual(screen.title, "Load Fineliner 0.3 mm, black")
        XCTAssertEqual(screen.callout?.title, "Plot is waiting for Fineliner 0.3 mm, black")
        XCTAssertEqual(screen.progress?.rows.first, InfoRow("Pen to load", "Fineliner 0.3 mm, black"))
        XCTAssertEqual(screen.bar.button(.resumePlot)?.enabled, true)
    }

    func testPenChangeScreenNamesAColourFromAnImportedDrawing() {
        XCTAssertEqual(waitingForPen(label: "#ff0000").title, "Load the red pen")
    }

    func testPenChangeScreenWithoutALabelStaysGeneric() {
        let screen = waitingForPen(label: nil)
        XCTAssertEqual(screen.title, "Change the pen")
        XCTAssertEqual(screen.progress?.rows.count, 3)
    }

    func testPlainPauseDoesNotAskForAPen() {
        let screen = waitingForPen(label: "Pause before Outline")
        XCTAssertEqual(screen.title, "Paused before Outline")
        XCTAssertEqual(screen.callout?.title, "Plot is paused")
        XCTAssertEqual(screen.bar.button(.resumePlot)?.title, "Continue plot")
    }
}
