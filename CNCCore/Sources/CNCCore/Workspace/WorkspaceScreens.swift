import Foundation

/// Turns live device and job state into the screens of the plot workspace.
///
/// All gating lives here so it can be tested without a window: what blocks framing,
/// when Start unlocks, and what a lost connection or a stop is allowed to claim.
public enum Workspace {
    // MARK: Navigation

    /// While a run owns the machine the workspace stays on the stage that controls it.
    public static func lockedStage(_ inputs: WorkspaceInputs) -> WorkspaceStage? {
        if inputs.preparingStream { return .check }
        // The lift is down with a pen being seated: nothing else may move the plotter.
        if inputs.penSeat.isActive, !(inputs.run?.isActive ?? false) { return .check }
        guard let run = inputs.run, run.isActive else { return nil }
        return run.kind == .frame ? .check : .plot
    }

    public static func chrome(_ inputs: WorkspaceInputs, selected: WorkspaceStage?) -> WorkspaceChrome {
        let locked = lockedStage(inputs)
        let plotRun = inputs.run.flatMap { $0.kind == .plot ? $0 : nil }
        let rows = WorkspaceStage.allCases.map { stage -> SidebarRow in
            let done: Bool
            switch stage {
            case .connect: done = inputs.deviceReady
            case .prepare: done = inputs.artwork != nil
            case .check: done = inputs.artwork != nil && (inputs.framed || plotRun != nil)
            case .plot: done = plotRun?.phase == .completed
            }
            let isSelected = stage == selected
            return SidebarRow(
                stage: stage,
                subtitle: stage.subtitle(over: inputs.medium),
                marker: !isSelected && done ? "✓" : stage.number,
                selected: isSelected,
                enabled: locked == nil || locked == stage
            )
        }
        let connection: Badge
        switch inputs.link {
        case .offline, .fault: connection = Badge("Offline", .neutral)
        case .connecting: connection = Badge("Connecting…", .neutral)
        // A simulated plotter is never called connected: nothing real is.
        case .connected: connection = Badge(inputs.medium == .simulated ? "Simulated" : "Connected", .ok)
        case .notResponding: connection = Badge("Not responding", .warning)
        }
        return WorkspaceChrome(
            connection: connection,
            // Emergency Stop is offered whenever a byte can still reach the controller.
            emergencyStopEnabled: inputs.link.portOpen,
            rows: rows,
            deviceToolsEnabled: locked == nil
        )
    }

    // MARK: Connect

    public static func connect(_ inputs: WorkspaceInputs) -> WorkspaceScreen {
        let linkOK = inputs.link == .connected
        let controllerOK = linkOK && inputs.controllerResponded
        let powerOK = linkOK && inputs.motorPowerConfirmed
        let network = inputs.medium == .network
        let simulated = inputs.medium == .simulated
        let host = inputs.host

        var screen = WorkspaceScreen(
            id: "connect.offline",
            layout: .device,
            eyebrow: "01 / DEVICE",
            title: "Connect your plotter",
            subtitle: network
                ? "Check the network link and motor power before moving the pen."
                : "Check USB and motor power before moving the pen.",
            bar: network
                ? ActionBar(
                    "Device offline",
                    "Enter the address of the plotter's network bridge, then connect.",
                    [BarButton(.connect, "Connect", role: .primary, enabled: false)]
                )
                : ActionBar(
                    "Device offline",
                    "Plug in a USB data cable, then scan for the plotter.",
                    [BarButton(.refreshCables, "Scan for plotter", role: .primary)]
                )
        )
        screen.checklistEyebrow = "BEFORE MOVING THE PEN"
        screen.checklistTitle = "Device checklist"
        screen.badge = Badge("Offline", .warning)
        screen.checklist = [
            network
                ? (linkOK
                    ? .done("Network link", "\(host.sentenceStart) reaches the plotter's bridge.")
                    : ChecklistRow(
                        "1", .neutral, "Network link",
                        "Join the Wi-Fi network the plotter's serial bridge is on, then enter its address."
                    ))
                : (linkOK
                    ? .done("USB connection", "\(host.sentenceStart) sees the plotter.")
                    : ChecklistRow(
                        "1", .neutral, "USB connection",
                        "Plug a USB data cable directly into \(host == .mac ? "your Mac" : host.name)."
                    )),
            powerOK
                ? .done("12 V motor power", "Power confirmed separately.")
                : ChecklistRow(
                    linkOK ? "!" : "2",
                    linkOK ? .warning : .neutral,
                    "12 V motor power",
                    linkOK
                        ? "Switch on the 12 V adapter and check the controller's POWER light."
                        : "Switch on the 12 V adapter and check the POWER light."
                ),
            controllerOK
                ? .done("Controller check", "The controller responded.")
                : ChecklistRow("3", .neutral, "Controller check", "After connecting, choose Check machine."),
        ]
        screen.deviceRows = [
            InfoRow("Bed travel", String(format: "%.0f × %.0f mm", inputs.bedWidthMm, inputs.bedHeightMm)),
            InfoRow(simulated ? "Plotter" : (network ? "Network link" : "USB serial"), linkLabel(inputs)),
            InfoRow("12 V motor power", simulated ? "Not needed" : (powerOK ? "Confirmed" : "Not yet confirmed")),
        ]
        if simulated {
            screen.checklist[0] = linkOK
                ? .done("Simulated plotter", "Penlift is talking to the simulated plotter.")
                : ChecklistRow("1", .neutral, "Simulated plotter", "No cable or network is needed. Choose Connect.")
            screen.checklist[1] = .done("12 V motor power", "Not needed: nothing real moves.")
        }
        screen.callout = network
            ? Callout(
                .warning,
                "A network link is not motor power",
                "\(host.sentenceStart) can reach a plotter even when the motors have no power."
            )
            : Callout(
                .warning,
                "USB is not motor power",
                "\(host.sentenceStart) can see a plotter even when the motors have no power."
            )

        if simulated {
            screen.callout = Callout(
                .info,
                "Nothing real moves",
                "This is a simulated Bachin 3C TA4. It answers as the plotter does, its moves take the time "
                    + "they would, and the preview shows what its pen draws."
            )
        }

        switch inputs.link {
        case .offline where simulated:
            screen.id = "connect.simulated"
            screen.title = "Simulated plotter"
            screen.subtitle = "Try Penlift without a plotter. Nothing real moves."
            screen.badge = Badge("Simulated", .info)
            screen.bar = ActionBar(
                SimulatedLink.label,
                "Connect to use it in place of a plotter.",
                [BarButton(.useRealPlotter, "Use a real plotter"), BarButton(.connect, "Connect", role: .primary)]
            )
        case .offline:
            if let port = inputs.portLabel {
                screen.id = "connect.found"
                screen.bar = network
                    ? ActionBar(
                        "Bridge address set",
                        "\(port) · Connect to check the controller.",
                        [BarButton(.connect, "Connect", role: .primary)]
                    )
                    : ActionBar(
                        "Plotter cable found",
                        "\(port) · Connect to check the controller.",
                        [BarButton(.refreshCables, "Scan for plotter"), BarButton(.connect, "Connect", role: .primary)]
                    )
            }
        case .fault(let message):
            screen.id = "connect.failed"
            screen.bar = ActionBar(
                "Connection failed",
                message,
                (simulated
                    ? [BarButton(.useRealPlotter, "Use a real plotter")]
                    : (network ? [] : [BarButton(.refreshCables, "Scan for plotter")]))
                    + [BarButton(.connect, "Connect", role: .primary, enabled: inputs.portLabel != nil)]
            )
        default:
            break
        }
        // With no plotter connected, the simulated one is always within reach.
        if !simulated, screen.id == "connect.offline" || screen.id == "connect.found" || screen.id == "connect.failed" {
            screen.bar.buttons.insert(BarButton(.useSimulatedPlotter, "Try without a plotter"), at: 0)
        }

        switch inputs.link {
        case .offline, .fault:
            break
        case .connecting:
            screen.id = "connect.connecting"
            screen.badge = Badge("Connecting", .info)
            screen.bar = ActionBar(
                "Connecting…",
                "Opening \(inputs.portLabel ?? (network ? "the network link" : "the serial port")) and waiting for the controller.",
                [BarButton(.connect, "Connect", role: .primary, enabled: false)]
            )
        case .notResponding:
            screen.id = "connect.notResponding"
            screen.title = "Plotter not responding"
            screen.subtitle = simulated
                ? "The simulated plotter has stopped answering."
                : (network
                    ? "The network link is open, but the controller has stopped answering."
                    : "The USB port is open, but the controller has stopped answering.")
            screen.badge = Badge("Not responding", .danger)
            screen.callout = Callout(
                .danger,
                "Keep clear of the carriage",
                simulated
                    ? "Penlift cannot confirm the simulated plotter's state. Reconnect to it."
                    : (network
                        ? "Penlift cannot confirm the plotter's state. Check the bridge, the Wi-Fi network and the 12 V supply."
                        : "Penlift cannot confirm the plotter's state. Check the cable and the 12 V supply.")
            )
            screen.bar = ActionBar(
                "Controller not responding",
                "Reconnect to confirm the plotter state.",
                [BarButton(.checkConnection, "Check connection", role: .primary)]
            )
        case .connected:
            if !inputs.controllerResponded {
                screen.id = "connect.awaitingController"
                screen.title = "Check the controller"
                screen.subtitle = simulated
                    ? "The simulated plotter is open. Check that its controller answers."
                    : (network
                        ? "\(host.sentenceStart) reached the bridge. Check that the plotter's controller answers."
                        : "\(host.sentenceStart) sees a serial device. Check that the plotter's controller answers.")
                screen.badge = Badge("Not checked", .warning)
                screen.bar = ActionBar(
                    "Controller not checked",
                    "Choose Check machine to confirm the controller responds.",
                    [BarButton(.checkMachine, "Check machine", role: .primary, enabled: !inputs.busyElsewhere)]
                )
            } else if inputs.alarm {
                screen.id = "connect.locked"
                screen.title = "Plotter is locked"
                screen.subtitle = "The controller is in an alarm state and will not move until it is unlocked."
                screen.badge = Badge("Locked", .warning)
                screen.checklist[2] = ChecklistRow(
                    "!", .warning, "Controller check", "The controller responded with an alarm."
                )
                screen.callout = Callout(
                    .warning,
                    "After unlocking",
                    "The plotter may have lost its position. Home X/Y in Move & calibrate before plotting."
                )
                screen.bar = ActionBar(
                    "Controller alarm",
                    "Motion is locked until the alarm is cleared.",
                    [
                        BarButton(.chooseArtwork, "Choose artwork"),
                        BarButton(
                            .unlock,
                            inputs.unlocking ? "Unlocking…" : "Unlock",
                            role: .primary,
                            enabled: !inputs.unlocking
                        ),
                    ]
                )
            } else if !inputs.motorPowerConfirmed {
                screen.id = "connect.powerUnconfirmed"
                screen.title = "Confirm motor power"
                screen.subtitle = "\(host.sentenceStart) \(network ? "reaches" : "sees") the TA-4. "
                    + "Confirm the separate 12 V supply before moving the pen."
                screen.badge = Badge("Power unconfirmed", .warning)
                screen.callout = Callout(
                    .warning,
                    "Check the plotter in person",
                    "\(network ? "A network link" : "USB connection") alone does not confirm motor power. "
                        + "Confirm only after checking the POWER light."
                )
                screen.bar = ActionBar(
                    "Motion controls unavailable",
                    "You can prepare artwork while motor power is unconfirmed.",
                    [
                        BarButton(.chooseArtwork, "Choose artwork"),
                        BarButton(.confirmMotorPower, "Confirm motor power", role: .primary),
                    ]
                )
            } else {
                screen.id = "connect.ready"
                screen.title = "Plotter connected"
                screen.subtitle = simulated
                    ? "The simulated plotter is ready. Choose what you want to plot."
                    : (network
                        ? "The network link and motor power are confirmed. Choose what you want to plot."
                        : "USB and motor power are confirmed. Choose what you want to plot.")
                screen.badge = Badge("Ready", .ok)
                screen.callout = Callout(
                    .info,
                    "Ready for artwork",
                    "Use Move & calibrate if this is a new machine or the paper origin has changed."
                )
                screen.bar = ActionBar(
                    "Device ready",
                    simulated ? "Simulated plotter connected" : "TA-4 connected · 12 V confirmed",
                    [
                        BarButton(.checkMovement, "Check movement"),
                        BarButton(.chooseArtwork, "Choose artwork", role: .primary),
                    ]
                )
            }
        }
        return screen
    }

    private static func linkLabel(_ inputs: WorkspaceInputs) -> String {
        switch inputs.link {
        case .offline, .fault:
            if inputs.medium == .network {
                return inputs.portLabel == nil ? "No address set" : "Not connected"
            }
            if inputs.medium == .simulated { return "Simulated, not connected" }
            return inputs.portLabel == nil ? "Not detected" : "Found, not connected"
        case .connecting: return "Connecting…"
        case .connected: return inputs.medium == .simulated ? "Simulated" : "Connected"
        case .notResponding: return "Not responding"
        }
    }

    // MARK: Prepare

    public static func prepare(_ inputs: WorkspaceInputs, tool: PrepareTool) -> WorkspaceScreen {
        if tool == .paperOrigin { return paperOrigin(inputs) }
        guard let artwork = inputs.artwork else { return chooseArtwork() }
        switch tool {
        case .overview: return prepareOverview(inputs, artwork)
        case .placement: return placement(inputs, artwork)
        case .penLayer: return penLayer(inputs, artwork)
        case .paperOrigin: return paperOrigin(inputs)
        }
    }

    private static func chooseArtwork() -> WorkspaceScreen {
        var screen = WorkspaceScreen(
            id: "prepare.chooseArtwork",
            layout: .chooseArtwork,
            eyebrow: "02 / ARTWORK",
            title: "Create or open artwork",
            subtitle: "Design a card, a sign or a label here, or open a drawing you already have.",
            bar: ActionBar("No artwork loaded", "You can prepare artwork without a connected plotter.")
        )
        screen.checklistEyebrow = "OTHER WAYS TO START"
        screen.checklistTitle = "More ways to start"
        screen.callout = Callout(
            .info,
            "Next: place on paper",
            "Once there is artwork, adjust its size and position, then check it before plotting."
        )
        return screen
    }

    private static func prepareOverview(_ inputs: WorkspaceInputs, _ artwork: ArtworkSummary) -> WorkspaceScreen {
        var screen = WorkspaceScreen(
            id: "prepare.artworkLoaded",
            layout: .prepareOverview,
            eyebrow: "02 / ARTWORK",
            title: "Prepare your artwork",
            subtitle: "Review the page, pen, and placement before sending it to the plotter.",
            bar: ActionBar(
                "Artwork loaded",
                "\(artwork.fileName) · \(layerCount(artwork))",
                // Short titles: the bar names the artwork, and three buttons share a phone's width.
                [
                    BarButton(.removeArtwork, "Remove", role: .destructive),
                    BarButton(.replaceArtwork, "Replace…"),
                    BarButton(.runPreflight, "Run preflight", role: .primary),
                ]
            )
        )
        screen.checklistEyebrow = "PLOT SETTINGS"
        screen.checklistTitle = "Paper & pen"
        screen.badge = fitBadge(inputs.fit, fitting: Badge("Artwork loaded", .info))
        screen.legend = legend(for: inputs.fit)
        screen.preview = isOutside(inputs.fit) ? .outsideSheet : .path
        screen.callout = sheetCallout(inputs)
        return screen
    }

    private static func placement(_ inputs: WorkspaceInputs, _ artwork: ArtworkSummary) -> WorkspaceScreen {
        var bar = ActionBar(
            "Artwork fits inside the sheet",
            "Position shown relative to the paper origin.",
            [BarButton(.penSettings, "Pen settings"), BarButton(.runPreflight, "Run preflight", role: .primary)]
        )
        var callout = Callout(
            .info,
            "Keep the path on the sheet",
            "If the path crosses a paper edge, move or scale it here before running preflight."
        )
        var badge = Badge("Fits on sheet", .ok)
        switch inputs.fit {
        case .fits, .noArtwork:
            break
        case .outsideSheet(let edges):
            badge = Badge("Outside sheet", .danger)
            bar.title = "Artwork crosses the \(edgeList(edges)) of the sheet"
            bar.detail = "Move or scale it until the whole path is on the paper."
        case .sheetOutsideBed:
            badge = Badge("Paper off bed", .danger)
            bar.title = "The sheet does not fit on the bed here"
            bar.detail = "Choose a smaller paper or check the paper origin."
        }
        if artwork.isGCodeFile {
            badge = fitBadge(inputs.fit, fitting: Badge("Fixed placement", .neutral))
            callout = Callout(
                .info,
                "G-code keeps its own coordinates",
                "This file plots at the machine positions written in it. To move it, change the file or the paper origin."
            )
            if inputs.fit == .fits {
                bar.detail = "Positions come from the G-code file."
            }
        }
        var screen = WorkspaceScreen(
            id: "prepare.placement",
            layout: .placement,
            eyebrow: "02 / ARTWORK",
            title: "Adjust artwork placement",
            subtitle: "Set the size and position on the selected sheet before you run preflight.",
            bar: bar
        )
        screen.checklistEyebrow = "ARTWORK TRANSFORM"
        screen.checklistTitle = "Placement"
        screen.badge = badge
        screen.legend = legend(for: inputs.fit)
        screen.preview = isOutside(inputs.fit) ? .outsideSheet : .selection
        screen.callout = callout
        return screen
    }

    private static func paperOrigin(_ inputs: WorkspaceInputs) -> WorkspaceScreen {
        let canMove = inputs.deviceReady && !inputs.busyElsewhere && !(inputs.run?.isActive ?? false)
        let canSet = canMove && inputs.homed
        var bar: ActionBar
        if inputs.paperOriginConfirmed {
            bar = ActionBar(
                "Paper origin set",
                "\(inputs.sheet.originLabel) on the bed.",
                [
                    BarButton(.homeXY, "Home X/Y", enabled: canMove),
                    BarButton(.setPaperOrigin, "Set paper origin", enabled: canSet),
                    BarButton(.backToPlacement, "Back to placement", role: .primary),
                ]
            )
        } else {
            bar = ActionBar(
                "Paper origin not confirmed for this plot",
                "Set the corner before returning to placement.",
                [
                    BarButton(.homeXY, "Home X/Y", enabled: canMove),
                    BarButton(.setPaperOrigin, "Set paper origin", role: .primary, enabled: canSet),
                ]
            )
        }
        if !canMove {
            bar.detail = inputs.link == .connected
                ? (inputs.alarm
                    ? "Unlock the controller in Connect before moving the pen."
                    : (inputs.motorPowerConfirmed
                        ? "The plotter is busy. Wait for it to finish."
                        : "Confirm 12 V motor power in Connect before moving the pen."))
                : "Connect the plotter to move the pen. The saved origin is \(inputs.sheet.originLabel)."
        } else if !inputs.homed {
            bar.detail = "Home X/Y first so the machine position is known."
        }
        var screen = WorkspaceScreen(
            id: "prepare.paperOrigin",
            layout: .paperOrigin,
            eyebrow: "02 / PAPER SETUP",
            title: "Set the paper origin",
            subtitle: "Align the raised pen with the lower-left corner of the sheet, then set that point as the origin.",
            bar: bar
        )
        screen.checklistEyebrow = "MACHINE CONTROLS"
        screen.checklistTitle = "Jog the pen"
        if let raised = inputs.penRaised, inputs.link == .connected {
            screen.badge = raised ? Badge("Pen raised", .info) : Badge("Pen lowered", .warning)
        }
        screen.legend = [LegendItem("Paper-origin target", .penPath)]
        screen.preview = .originTarget
        screen.callout = Callout(
            .warning,
            "Before moving",
            "Keep clear of the carriage. Use a small step as you approach the paper corner."
        )
        return screen
    }

    private static func penLayer(_ inputs: WorkspaceInputs, _ artwork: ArtworkSummary) -> WorkspaceScreen {
        let layer = artwork.selectedLayer
        let count = artwork.layers.count
        var bar = ActionBar(
            count == 1 ? "One pen layer ready to review" : "\(count) pen layers ready to review",
            [artwork.fileName, layer?.name, layer.map { passes($0.passes) }]
                .compactMap { $0 }
                .joined(separator: " · ") + ".",
            [
                BarButton(.backToPlacement, "Back to placement"),
                BarButton(.runPreflight, "Run preflight", role: .primary),
            ]
        )
        var callout = Callout(
            .info,
            "Match preset to physical pen",
            count > 1
                ? "Confirm the first pen is secure in the holder before you frame or plot. The plot pauses for each pen change."
                : "Confirm the pen is secure in the holder before you frame or plot. One layer runs in one pass."
        )
        if let layer, count == 1, layer.passes > 1 {
            callout.body = "Confirm the pen is secure in the holder before you frame or plot. This layer runs \(passes(layer.passes))."
        }
        if artwork.isGCodeFile {
            bar.title = "Pen settings come from the G-code file"
            bar.detail = "\(artwork.fileName) sets its own feeds and pen moves."
            callout = Callout(
                .info,
                "G-code sets its own pen moves",
                "Feeds, passes, and pen heights are written in the file. Confirm the pen is secure before you frame or plot."
            )
        }
        var screen = WorkspaceScreen(
            id: "prepare.penLayer",
            layout: .penLayer,
            eyebrow: "02 / ARTWORK",
            title: "Set up the pen layer",
            subtitle: "Match the layer to the pen in the holder and review its settings before preflight.",
            bar: bar
        )
        screen.checklistEyebrow = "PEN & LAYERS"
        screen.checklistTitle = "Pen settings"
        if let layer, !artwork.isGCodeFile {
            screen.badge = Badge("\(layer.name) selected", .info)
        }
        screen.legend = legend(for: inputs.fit)
        screen.preview = isOutside(inputs.fit) ? .outsideSheet : .path
        screen.callout = callout
        return screen
    }

    private static func sheetCallout(_ inputs: WorkspaceInputs) -> Callout {
        let sheet = inputs.sheet
        if sheet.name.lowercased().hasPrefix("a4"), abs(sheet.widthMm - 297) < 0.5, abs(sheet.heightMm - 200) < 0.5 {
            return Callout(
                .info,
                "A4 on the TA-4",
                "This preset is 297 × 200 mm. Full ISO A4 at 297 × 210 mm does not fit."
            )
        }
        return Callout(
            .info,
            "\(sheet.name) on the TA-4",
            String(
                format: "This sheet is %@. The bed travels %.0f × %.0f mm.",
                sheet.sizeLabel, inputs.bedWidthMm, inputs.bedHeightMm
            )
        )
    }

    // MARK: Check

    /// Framing moves the carriage, so it needs a ready machine and artwork that fits.
    private static func canMoveForJob(_ inputs: WorkspaceInputs) -> Bool {
        !inputs.preparingStream && inputs.artwork != nil
            && inputs.fit.allowsFraming
            && inputs.jobIssues.isEmpty
            && machineBlocker(inputs) == nil
            && !(inputs.run?.isActive ?? false)
    }

    /// The frame pass runs with the pen raised, so not while the lift holds a pen down.
    public static func canFrame(_ inputs: WorkspaceInputs) -> Bool {
        canMoveForJob(inputs) && !inputs.penSeat.isActive
    }

    /// A pen that is seated can be aligned again: one swapped by hand for another of the
    /// same kind looks the same to the app.
    public static func canAlignPen(_ inputs: WorkspaceInputs) -> Bool {
        canMoveForJob(inputs) && !inputs.penSeat.isActive
    }

    /// Start additionally needs the pen seated at its drawing height, and the pen-raised
    /// frame pass to have finished for this exact job.
    public static func canStart(_ inputs: WorkspaceInputs) -> Bool {
        canFrame(inputs) && inputs.framed && inputs.penSeat == .seated
    }

    private struct MachineBlocker {
        var row: ChecklistRow
        var barTitle: String
        var barDetail: String
        var fix: BarButton
    }

    private static func machineBlocker(_ inputs: WorkspaceInputs) -> MachineBlocker? {
        let connectFix = BarButton(.goToConnect, "Go to Connect", role: .primary)
        func blocked(_ title: String, _ detail: String, _ barDetail: String, _ fix: BarButton) -> MachineBlocker {
            MachineBlocker(
                row: ChecklistRow("!", .warning, title, detail),
                barTitle: "Plotter not ready",
                barDetail: barDetail,
                fix: fix
            )
        }
        switch inputs.link {
        case .connected:
            break
        case .notResponding:
            return blocked(
                "Connection and power",
                "The plotter has stopped responding.",
                "Check the connection before framing.",
                connectFix
            )
        case .offline, .connecting, .fault:
            return blocked(
                "Connection and power",
                "The plotter is not connected.",
                "Connect the plotter before framing.",
                connectFix
            )
        }
        if !inputs.controllerResponded {
            return blocked(
                "Connection and power",
                "The controller has not responded yet.",
                "Check the machine in Connect before framing.",
                connectFix
            )
        }
        if inputs.alarm {
            return blocked(
                "Connection and power",
                "The controller is locked by an alarm.",
                "Unlock the controller in Connect before framing.",
                connectFix
            )
        }
        if !inputs.motorPowerConfirmed {
            return blocked(
                "Connection and power",
                "TA-4 connected. Motor power is not confirmed.",
                "\(inputs.medium == .network ? "A network link" : "USB") alone does not confirm motor power. Confirm it in Connect.",
                connectFix
            )
        }
        if !inputs.homed {
            return blocked(
                "Machine position",
                "Find home so the plotter knows where the pen is.",
                "Find home in Move & calibrate before framing.",
                BarButton(.openMoveCalibrate, "Move & calibrate", role: .primary)
            )
        }
        if inputs.softLimitsBlockPen {
            if inputs.softLimitsEnabled {
                return blocked(
                    "Travel limits",
                    "The plotter's edge guard stops the pen from lifting.",
                    "Turn the edge guard off in Move & calibrate › Set up before framing.",
                    BarButton(.openMoveCalibrate, "Move & calibrate", role: .primary)
                )
            }
        } else if !inputs.softLimitsEnabled {
            return blocked(
                "Travel limits",
                "The bed size has not been saved on the plotter.",
                "Do the Bed size step in Move & calibrate › Set up before framing.",
                BarButton(.openMoveCalibrate, "Move & calibrate", role: .primary)
            )
        }
        if inputs.busyElsewhere {
            return blocked(
                "Connection and power",
                "The plotter is busy with another task.",
                "Wait for the current task to finish.",
                BarButton(.openMoveCalibrate, "Move & calibrate", role: .primary)
            )
        }
        if let issue = inputs.machineIssues.first {
            return blocked(
                "Machine position",
                issue,
                "Home X/Y in Move & calibrate, then run preflight again.",
                BarButton(.openMoveCalibrate, "Move & calibrate", role: .primary)
            )
        }
        return nil
    }

    public static func check(_ inputs: WorkspaceInputs) -> WorkspaceScreen {
        if inputs.preparingStream {
            var screen = WorkspaceScreen(
                id: "check.preparing",
                layout: .check,
                eyebrow: "03 / PREFLIGHT",
                title: "Preparing the plotter",
                subtitle: "Checking the starting position and pen height. Keep clear of the carriage.",
                bar: ActionBar("Waiting for the plotter", "Use Emergency Stop to cancel the start.", [])
            )
            screen.preview = .path
            screen.legend = [LegendItem("Pen path", .penPath)]
            return screen
        }
        guard let artwork = inputs.artwork else {
            var screen = WorkspaceScreen(
                id: "check.noArtwork",
                layout: .check,
                eyebrow: "03 / PREFLIGHT",
                title: "Nothing to check yet",
                subtitle: "Open artwork in Prepare, then run preflight.",
                bar: ActionBar(
                    "No artwork loaded",
                    "Preflight needs a drawing to check.",
                    [BarButton(.chooseArtwork, "Choose artwork", role: .primary)]
                )
            )
            screen.checklistEyebrow = "MACHINE CHECK"
            screen.checklistTitle = "Preflight checklist"
            return screen
        }

        let blocker = machineBlocker(inputs)
        let frameRun = inputs.run.flatMap { $0.kind == .frame ? $0 : nil }
        let framing = frameRun?.isActive ?? false

        let machineRow = blocker?.row
            ?? .done("Connection and power", "TA-4 connected. Motor power confirmed.")
        var pathRow = ChecklistRow.done("Path within bed", "The drawing fits the selected paper and bed.")
        var penRow = ChecklistRow.done("Pen and layer", penSummary(artwork))
        var frameRow = ChecklistRow("4", .warning, "Frame pass", "Frame the path with the pen raised.")

        var screen = WorkspaceScreen(
            id: "check.frameRequired",
            layout: .check,
            eyebrow: "03 / PREFLIGHT",
            title: "Check the plot area",
            subtitle: "Preflight passed. Frame the drawing with the pen raised before you start.",
            bar: ActionBar(
                "Frame required",
                "Keep clear of the carriage during the frame pass.",
                [
                    BarButton(.backToArtwork, "Back to artwork"),
                    BarButton(.framePlotArea, "Frame plot area", role: .primary),
                ]
            )
        )
        screen.checklistEyebrow = "MACHINE CHECK"
        screen.checklistTitle = "Preflight checklist"
        screen.badge = Badge("Frame required", .warning)
        screen.legend = [LegendItem("Pen path", .penPath), LegendItem("Frame path", .framePath)]
        screen.preview = .frameRequired
        screen.callout = Callout(
            .warning,
            "Check your paper",
            "Watch the outline to confirm the drawing stays on the sheet."
        )

        let disabledFrame = BarButton(.framePlotArea, "Frame plot area", enabled: false)
        let unavailable = ChecklistRow(
            "–", .warning, "Frame pass unavailable", "Fix the placement before framing."
        )

        if case .outsideSheet(let edges) = inputs.fit {
            pathRow = ChecklistRow(
                "!", .danger, "Artwork outside paper",
                "Part of the path crosses the \(edgeList(edges)) of the sheet."
            )
            frameRow = unavailable
            screen.id = "check.outsidePaper"
            screen.title = "Artwork extends past the paper"
            screen.subtitle = "Preflight found part of \(artwork.displayName) outside the selected sheet. "
                + "Adjust the placement before framing."
            screen.badge = Badge("Outside paper", .danger)
            screen.legend = [LegendItem("Pen path", .penPath), LegendItem("Outside sheet", .outside)]
            screen.preview = .outsideSheet
            screen.callout = Callout(.warning, "How to fix it", outsideFix(edges, artwork))
            screen.bar = ActionBar(
                "Preflight blocked",
                "Move or scale the artwork to fit the sheet, then run preflight again.",
                [disabledFrame, BarButton(.adjustPlacement, "Adjust artwork", role: .primary)]
            )
        } else if inputs.fit == .sheetOutsideBed {
            pathRow = ChecklistRow(
                "!", .danger, "Paper outside bed",
                "The selected sheet does not fit on the bed at this paper origin."
            )
            frameRow = ChecklistRow(
                "–", .warning, "Frame pass unavailable", "Fix the paper setup before framing."
            )
            screen.id = "check.paperOutsideBed"
            screen.title = "Paper extends past the bed"
            screen.subtitle = "Preflight found the selected sheet outside the plotter's travel. "
                + "Adjust the paper before framing."
            screen.badge = Badge("Outside bed", .danger)
            screen.legend = [LegendItem("Pen path", .penPath)]
            screen.preview = .path
            screen.callout = Callout(
                .warning,
                "How to fix it",
                "In Prepare, choose a smaller paper or set the paper origin closer to the home corner."
            )
            screen.bar = ActionBar(
                "Preflight blocked",
                "Change the paper or its origin, then run preflight again.",
                [disabledFrame, BarButton(.adjustPlacement, "Adjust paper", role: .primary)]
            )
        } else if let issue = inputs.jobIssues.first {
            pathRow = ChecklistRow("!", .danger, "Preflight failed", issue)
            frameRow = ChecklistRow(
                "–", .warning, "Frame pass unavailable", "Fix the problem before framing."
            )
            screen.id = "check.jobBlocked"
            screen.title = "Preflight found a problem"
            screen.subtitle = "\(artwork.displayName) cannot be plotted as it is. Fix the problem before framing."
            screen.badge = Badge("Blocked", .danger)
            screen.legend = [LegendItem("Pen path", .penPath)]
            screen.preview = .path
            screen.callout = Callout(
                .warning,
                "How to fix it",
                inputs.jobIssues.count > 1
                    ? "Preflight found \(inputs.jobIssues.count) problems. Fix them in Prepare, then run preflight again."
                    : "Fix the problem in Prepare, then run preflight again."
            )
            screen.bar = ActionBar(
                "Preflight blocked",
                "Fix the problem, then run preflight again.",
                [disabledFrame, BarButton(.backToArtwork, "Back to artwork", role: .primary)]
            )
        } else if let blocker {
            frameRow = ChecklistRow(
                "–", .warning, "Frame pass unavailable", "Get the plotter ready before framing."
            )
            screen.id = "check.machineNotReady"
            screen.subtitle = "The drawing fits the sheet. Get the plotter ready before framing."
            screen.badge = Badge("Plotter not ready", .warning)
            screen.legend = [LegendItem("Pen path", .penPath)]
            screen.preview = .path
            screen.callout = Callout(.warning, "Plotter not ready", blocker.barDetail)
            screen.bar = ActionBar(blocker.barTitle, blocker.barDetail, [disabledFrame, blocker.fix])
        } else if framing, let run = frameRun {
            frameRow = ChecklistRow("4", .info, "Frame pass", "Tracing the outline with the pen raised.")
            screen.id = "check.framing"
            screen.title = "Framing the plot area"
            screen.subtitle = "The pen is raised and tracing the outline of the drawing. Keep clear of the carriage."
            screen.badge = Badge("Framing", .info)
            switch run.phase {
            case .stopping:
                screen.bar = ActionBar(
                    "Stopping frame pass…",
                    "Waiting for the plotter to acknowledge the stop.",
                    [BarButton(.stopFramePass, "Stop frame pass", role: .destructive, enabled: false)]
                )
            case .stopUnconfirmed:
                screen.id = "check.frameStopUnconfirmed"
                screen.badge = Badge("Stop unconfirmed", .danger)
                screen.callout = Callout(
                    .danger,
                    "Keep clear of the carriage",
                    "The plotter did not acknowledge the stop. Try again or use Emergency Stop."
                )
                screen.bar = ActionBar(
                    "Stop not acknowledged",
                    "Penlift cannot confirm the frame pass has stopped.",
                    [BarButton(.stopFramePass, "Try stop again", role: .primary)]
                )
            default:
                screen.bar = ActionBar(
                    "Frame pass running",
                    "Pen raised. Keep clear of the carriage.",
                    [BarButton(.stopFramePass, "Stop frame pass", role: .destructive)]
                )
            }
        } else if inputs.penSeat != .seated {
            penRow = seatPen(inputs, on: &screen)
        } else if inputs.framed {
            frameRow = .done("Frame pass", "Frame path was traced with the pen raised.")
            screen.id = "check.ready"
            screen.title = "Ready to plot"
            screen.subtitle = "The frame pass is complete. Start only after checking the paper and pen."
            screen.badge = Badge("Framed", .ok)
            screen.legend = [LegendItem("Pen path", .penPath), LegendItem("Frame path", .framedPath)]
            screen.preview = .framed
            screen.callout = Callout(
                .ok,
                "Before you start",
                "Confirm the paper is secure and the carriage has room to move."
            )
            screen.bar = ActionBar(
                "Ready to start",
                "Preflight passed · frame pass complete",
                [
                    BarButton(.framePlotArea, "Frame again"),
                    BarButton(.startPlot, "Start plot", role: .primary),
                ]
            )
        } else if let run = frameRun, let note = unfinishedFrameNote(run.phase) {
            screen.callout = Callout(.warning, "Frame pass did not finish", note)
        }

        // With the pen seated and the job waiting for its frame pass or its start, the
        // pen can be aligned again.
        if inputs.penSeatingInUse, inputs.penSeat == .seated,
           screen.id == "check.frameRequired" || screen.id == "check.ready" {
            let tool = inputs.seatingKnife ? "knife" : "pen"
            penRow.detail += " Seated at its drawing height."
            let at = screen.bar.buttons.firstIndex { $0.action == .framePlotArea } ?? 0
            screen.bar.buttons.insert(BarButton(.alignPen, "Realign \(tool)"), at: at)
        }

        screen.checklist = [machineRow, pathRow, penRow, frameRow]

        // The button states never depend on which branch built the bar.
        screen.bar.buttons = screen.bar.buttons.map { button in
            var button = button
            switch button.action {
            case .framePlotArea: button.enabled = canFrame(inputs)
            case .startPlot: button.enabled = canStart(inputs)
            case .alignPen: button.enabled = canAlignPen(inputs)
            case .penAlreadySeated: button.enabled = canAlignPen(inputs) && inputs.penSeat == .needed
            default: break
            }
            return button
        }
        return screen
    }

    /// The Check screen while the pen in the clamp is not seated at its drawing height.
    /// Returns the checklist's pen row.
    private static func seatPen(_ inputs: WorkspaceInputs, on screen: inout WorkspaceScreen) -> ChecklistRow {
        let tool = inputs.seatingKnife ? "knife" : "pen"
        let tip = inputs.seatingKnife ? "blade" : "tip"
        let sheet = inputs.seatingKnife ? "material" : "paper"
        screen.legend = [LegendItem("Pen path", .penPath)]
        screen.preview = .path
        screen.callout = nil
        switch inputs.penSeat {
        case .needed, .seated:
            screen.id = "check.alignPen"
            screen.title = "Align the \(tool)"
            screen.subtitle = "Preflight passed. Seat the \(tool) at its drawing height before the frame pass."
            screen.badge = Badge("\(tool.capitalized) not aligned", .warning)
            screen.callout = Callout(
                .warning,
                "Before the lift comes down",
                "Loosen the clamp so the \(tool) can slide up, or take the \(tool) out. The lift lowers by a fixed "
                    + "distance: a \(tool) clamped while it was raised is driven into the \(sheet) by that distance."
            )
            screen.bar = ActionBar(
                "\(tool.capitalized) alignment required",
                "Loosen the clamp first. The head then moves to the corner of the sheet and the lift comes down.",
                [
                    BarButton(.penAlreadySeated, "Already seated"),
                    BarButton(.alignPen, "Align \(tool)", role: .primary),
                ]
            )
            return ChecklistRow("3", .warning, "\(tool.capitalized) height", "Not set for the \(tool) in the clamp.")
        case .lowering:
            screen.id = "check.penLowering"
            screen.title = "Lowering the lift"
            screen.subtitle = "The head is moving to the corner of the sheet and the lift is coming down slowly. "
                + "Keep clear of the carriage."
            screen.badge = Badge("Aligning", .info)
            screen.bar = ActionBar("Lift moving", "Use Emergency Stop if anything is in the way.", [])
            return ChecklistRow("3", .info, "\(tool.capitalized) height", "Lowering to the seating height.")
        case .holding:
            screen.id = "check.seatPen"
            screen.title = "Seat the \(tool)"
            screen.subtitle = "The lift is holding at the height where this \(tool) touches the \(sheet)."
            screen.badge = Badge("Seat the \(tool)", .warning)
            let how = "Loosen the clamp, let the \(tip) rest on the \(sheet) under its own weight, then tighten "
                + "the clamp. Do not press down."
            screen.callout = Callout(.info, "At the plotter", [inputs.penSeatNote, how].compactMap { $0 }.joined(separator: " "))
            screen.bar = ActionBar(
                "Lift holding at the seating height",
                "The \(tool) is raised again when you continue or cancel.",
                [
                    BarButton(.cancelPenSeating, "Cancel"),
                    BarButton(.penIsSeated, "\(tool.capitalized) is seated", role: .primary),
                ]
            )
            return ChecklistRow("3", .warning, "\(tool.capitalized) height", "Waiting for the \(tool) to be seated.")
        case .marking:
            screen.id = "check.penMarking"
            screen.title = "Drawing a test mark"
            screen.subtitle = "A 5 mm line is being drawn beside where the pen was seated. Keep clear of the carriage."
            screen.badge = Badge("Aligning", .info)
            screen.bar = ActionBar("Test mark", "The pen is raised again when the mark is drawn.", [])
            return ChecklistRow("3", .info, "Pen height", "Drawing a test mark.")
        case .judging:
            screen.id = "check.judgeMark"
            screen.title = "Check the test mark"
            screen.subtitle = "A 5 mm line was drawn in the corner of the sheet, beside where the pen was seated. "
                + "The pen is raised."
            screen.badge = Badge("Check the mark", .warning)
            screen.callout = Callout(
                .info,
                "What to look for",
                "A solid, even line means the height is right. Too faint lowers the pen by 0.1 mm and draws another "
                    + "mark; too heavy raises it. No mark at all counts as too faint."
            )
            screen.bar = ActionBar(
                "How does the mark look?",
                "Too faint and too heavy each draw another mark.",
                [
                    BarButton(.markTooFaint, "Too faint"),
                    BarButton(.markTooHeavy, "Too heavy"),
                    BarButton(.markLooksGood, "Looks good", role: .primary),
                ]
            )
            return ChecklistRow("3", .warning, "Pen height", "Waiting for the test mark to be judged.")
        }
    }

    private static func unfinishedFrameNote(_ phase: RunPhase) -> String? {
        switch phase {
        case .stopped: return "The frame pass was stopped. Frame the drawing again before you start."
        case .emergencyStopped: return "Emergency Stop ended the frame pass. Frame the drawing again before you start."
        case .faulted(let message): return "The controller reported \(message). Frame the drawing again before you start."
        case .connectionLost: return "The connection dropped during the frame pass. Frame the drawing again before you start."
        default: return nil
        }
    }

    private static func penSummary(_ artwork: ArtworkSummary) -> String {
        if artwork.isGCodeFile { return "Feeds and pen moves come from the G-code file." }
        guard let first = artwork.layers.first else { return "No pen layer." }
        if artwork.layers.count == 1 {
            return "\(first.label) · \(passes(first.passes))."
        }
        return "\(artwork.layers.count) pen layers. The plot pauses for each pen change."
    }

    private static func outsideFix(_ edges: [SheetEdge], _ artwork: ArtworkSummary) -> String {
        if artwork.isGCodeFile {
            return "This G-code file plots at fixed positions. Change the paper or its origin so the whole path is on the sheet."
        }
        let direction: String?
        switch edges {
        case [.right]: direction = "left"
        case [.left]: direction = "right"
        case [.top]: direction = "down"
        case [.bottom]: direction = "up"
        default: direction = nil
        }
        if let direction {
            return "In Prepare, move the artwork \(direction) or reduce its size so the entire path is inside the paper."
        }
        return "In Prepare, reduce the artwork's size or move it so the entire path is inside the paper."
    }

    // MARK: Plot

    public static func plot(_ inputs: WorkspaceInputs) -> WorkspaceScreen {
        guard let run = inputs.run, run.kind == .plot, let artwork = inputs.artwork else {
            var screen = WorkspaceScreen(
                id: "plot.idle",
                layout: .plot,
                eyebrow: "04 / PLOT",
                title: "No plot running",
                subtitle: "Run preflight and frame the plot area, then start the plot from Check.",
                bar: ActionBar(
                    "Nothing is plotting",
                    canStart(inputs) ? "The frame pass is complete. Start the plot from Check." : "Start a plot from Check.",
                    [BarButton(.goToCheck, "Go to Check", role: .primary)]
                )
            )
            screen.legend = inputs.artwork == nil ? [] : [LegendItem("Pen path", .penPath)]
            return screen
        }

        let name = artwork.displayName
        let percent = Int((run.progress * 100).rounded(.down))
        let stopJob = BarButton(.requestStop, "Stop plot…", role: .destructive)
        let paper = InfoRow("Paper", inputs.sheet.sizeLabel)
        let elapsed = InfoRow("Elapsed", clock(run.elapsed))
        let endedBar = ActionBar(
            "Run ended at \(percent)%",
            "This run can't be resumed. Start a new run from preflight.",
            [BarButton(.returnToPreflight, "Return to preflight", role: .primary)]
        )

        var screen = WorkspaceScreen(
            id: "plot.running",
            layout: .plot,
            eyebrow: "04 / PLOT",
            title: "Plotting \(name)",
            subtitle: "The plotter is drawing. Keep hands and tools clear of the moving carriage.",
            bar: ActionBar(
                "Plotting",
                "Leave the paper in place while the plot runs.",
                [stopJob, BarButton(.holdPlot, "Pause plot", role: .primary)]
            )
        )
        screen.badge = Badge("Plotting", .info)
        screen.legend = [LegendItem("Plotted", .plotted), LegendItem("Remaining", .remaining)]
        screen.preview = .progress
        screen.callout = Callout(
            .info,
            "Carriage in motion",
            "Pause the plot if you need to. Keep clear of the moving carriage."
        )
        var panel = ProgressPanel(
            eyebrow: "PLOT PROGRESS",
            fraction: run.progress,
            badge: Badge("Plotting", .info),
            fillTone: .info,
            line: penLine(artwork),
            rows: [
                elapsed,
                InfoRow("Remaining", run.remaining.map { "≈ \(clock($0))" } ?? "Estimating…"),
                paper,
            ]
        )
        let pausedRows = [elapsed, InfoRow("Remaining", "Paused"), paper]

        switch run.phase {
        case .running:
            break

        case .holding(let confirmed):
            screen.id = confirmed ? "plot.paused" : "plot.pausing"
            screen.title = confirmed ? "Plot paused" : "Pausing plot"
            screen.subtitle = confirmed
                ? "The plot is paused. Resume when the plot area is clear."
                : "Pause sent. Waiting for the plotter to report that it has stopped."
            screen.badge = Badge(confirmed ? "Paused" : "Pausing", .warning)
            screen.callout = Callout(
                .warning,
                confirmed ? "Plot is paused" : "Pause requested",
                confirmed
                    ? "Keep the sheet in place. Resume only when the plot area is clear."
                    : "The carriage may still be slowing down. Keep clear until the plot shows as paused."
            )
            panel.badge = screen.badge!
            panel.rows = [elapsed, InfoRow("Remaining", confirmed ? "Paused" : "Pausing"), paper]
            screen.bar = ActionBar(
                confirmed ? "Plot paused" : "Pause requested",
                "Do not move the sheet if you plan to resume.",
                [stopJob, BarButton(.resumePlot, "Resume plot", role: .primary)]
            )

        case .waitingForPenChange:
            screen.id = "plot.penChange"
            let label = inputs.pauseLabel?.trimmingCharacters(in: .whitespaces) ?? ""
            if let pen = PenChangeNote.penName(for: label) {
                screen.title = "Load \(pen)"
                screen.subtitle = "The plot is waiting for this pen. Fit it, then continue the plot."
                screen.badge = Badge("Pen change", .warning)
                screen.callout = inputs.pauseSeatsPen
                    ? Callout(
                        .warning,
                        "Seat the new pen",
                        "The lift is holding at the seating height over the corner of the sheet. Swap the pen, let "
                            + "its tip rest on the paper, tighten the clamp, then continue."
                    )
                    : Callout(
                        .warning,
                        "Plot is waiting for \(pen)",
                        "Keep the sheet in place. Continue only when the new pen is secure and the plot area is clear."
                    )
                panel.rows = [InfoRow("Pen to load", pen)] + pausedRows
            } else if label.lowercased().hasPrefix("pause ") {
                screen.title = "Paused \(label.dropFirst("pause ".count))"
                screen.subtitle = "This pen layer asks for a pause here. Continue the plot when you are ready."
                screen.badge = Badge("Paused", .warning)
                screen.callout = Callout(
                    .warning,
                    "Plot is paused",
                    "Keep the sheet in place. Continue only when the plot area is clear."
                )
                panel.rows = pausedRows
            } else {
                screen.title = "Change the pen"
                screen.subtitle = "The plot is waiting. Fit the next pen, then continue the plot."
                screen.badge = Badge("Pen change", .warning)
                screen.callout = Callout(
                    .warning,
                    "Plot is waiting for a pen",
                    "Keep the sheet in place. Continue only when the new pen is secure and the plot area is clear."
                )
                panel.rows = pausedRows
            }
            panel.badge = screen.badge!
            screen.bar = ActionBar(
                "Waiting for pen change",
                "Do not move the sheet while you change the pen.",
                [stopJob, BarButton(.resumePlot, "Continue plot", role: .primary)]
            )

        case .stopping:
            screen.id = "plot.stopping"
            screen.title = "Stopping plot"
            screen.subtitle = "Stop sent. Waiting for the plotter to acknowledge it."
            screen.badge = Badge("Stopping", .warning)
            screen.callout = Callout(
                .warning,
                "Not confirmed yet",
                "Keep clear until the plotter acknowledges the stop. Use Emergency Stop if the carriage keeps moving."
            )
            panel.badge = screen.badge!
            panel.rows = [elapsed, InfoRow("Remaining", "Stopping"), paper]
            screen.bar = ActionBar(
                "Stopping…",
                "Waiting for the controller to acknowledge the stop.",
                [BarButton(.resumePlot, "Resume plot", enabled: false)]
            )

        case .stopUnconfirmed:
            screen.id = "plot.stopUnconfirmed"
            screen.title = "Stop not confirmed"
            screen.subtitle = "The plotter did not acknowledge the stop for \(name). Its current state is unknown."
            screen.badge = Badge("Stop unconfirmed", .danger)
            screen.legend = [LegendItem("Plotted", .plotted), LegendItem("Unconfirmed", .remaining)]
            screen.preview = .frozen
            screen.callout = Callout(
                .danger,
                "Keep clear of the carriage",
                "Penlift cannot confirm motion has stopped. Try the stop again or use Emergency Stop."
            )
            panel.eyebrow = "LAST REPORTED PROGRESS"
            panel.badge = Badge("Unconfirmed", .danger)
            panel.line = "No acknowledgement from the controller"
            panel.rows = [InfoRow("Last elapsed", clock(run.elapsed)), InfoRow("Remaining", "Unknown"), paper]
            screen.bar = ActionBar(
                "Stop not acknowledged",
                "Resume is unavailable until the plotter state is known.",
                [
                    BarButton(.resumePlot, "Resume plot", enabled: false),
                    BarButton(.retryStop, "Try stop again", role: .primary),
                ]
            )

        case .stopped(let alarm):
            screen.id = "plot.stopped"
            screen.title = "Plot stopped"
            screen.subtitle = "The plotter acknowledged the stop. \(name) is still open."
            screen.badge = Badge("Stopped", .warning)
            screen.legend = [LegendItem("Plotted", .plotted), LegendItem("Unplotted", .remaining)]
            screen.preview = .frozen
            screen.callout = Callout(
                .info,
                "Before plotting again",
                alarm
                    ? "The controller came back locked, so the pen may still be on the paper. Unlock it in Connect "
                        + "and home X/Y, then run preflight and frame the sheet again."
                    : "The pen is raised. Check the paper and pen, then run preflight and frame the sheet again."
            )
            panel.eyebrow = "FINAL PLOT PROGRESS"
            panel.badge = Badge("Stopped", .warning)
            panel.line = "Run ended before completion"
            panel.rows = [elapsed, paper]
            screen.bar = endedBar

        case .emergencyStopped:
            screen.id = "plot.emergencyStopped"
            screen.title = "Emergency stop sent"
            screen.subtitle = "The run was ended at once. The plotter may have lost its position."
            screen.badge = Badge("Emergency stop", .danger)
            screen.legend = [LegendItem("Plotted", .plotted), LegendItem("Unplotted", .remaining)]
            screen.preview = .frozen
            screen.callout = Callout(
                .warning,
                "Before plotting again",
                "Check that the carriage has stopped. Unlock the controller in Connect if it is locked, home X/Y, then run preflight and frame the sheet again."
            )
            panel.eyebrow = "LAST REPORTED PROGRESS"
            panel.badge = Badge("Halted", .danger)
            panel.line = "Run ended by Emergency Stop"
            panel.rows = [elapsed, paper]
            screen.bar = ActionBar(
                "Run ended by Emergency Stop",
                "This run can't be resumed. Home X/Y, then start a new run from preflight.",
                [BarButton(.returnToPreflight, "Return to preflight", role: .primary)]
            )

        case .connectionLost(let portOpen):
            screen.id = "plot.connectionLost"
            screen.title = "Plotter connection lost"
            screen.subtitle = "\(name) was in progress when the plotter stopped responding. Its current state is unknown."
            screen.badge = Badge("Connection lost", .danger)
            screen.legend = [LegendItem("Plotted", .plotted), LegendItem("Unconfirmed", .remaining)]
            screen.preview = .frozen
            screen.callout = Callout(
                .danger,
                "Keep clear of the carriage",
                portOpen
                    ? "Penlift cannot confirm motion has stopped. Emergency Stop will be sent, but the plotter may not receive it."
                    : "Penlift cannot confirm motion has stopped. The on-screen Emergency Stop cannot reach the plotter while it is offline."
            )
            panel.eyebrow = "LAST REPORTED PROGRESS"
            panel.badge = Badge(portOpen ? "Not responding" : "Offline", .danger)
            panel.line = "No live position available"
            panel.rows = [InfoRow("Last elapsed", clock(run.elapsed)), InfoRow("Remaining", "Unknown"), paper]
            let reconnected = inputs.link == .connected && inputs.controllerResponded
            let startOver = BarButton(.returnToPreflight, "Start over")
            // A plot picked up again draws the interrupted stroke a second time.
            let goingOn = [
                LegendItem("Plotted", .plotted), LegendItem("Drawn again", .redraw), LegendItem("Remaining", .remaining),
            ]
            switch inputs.resume {
            case .reconnecting?:
                screen.badge = Badge("Reconnecting", .danger)
                screen.bar = ActionBar(
                    "Trying to reconnect",
                    "Penlift will offer to resume once the plotter answers.",
                    [
                        BarButton(.resumeInterruptedPlot, "Resume plot", enabled: false),
                        BarButton(.checkConnection, "Check connection", role: .primary),
                    ]
                )

            case .settling?:
                screen.badge = Badge("Plotter is back", .warning)
                panel.badge = Badge("Coming to rest", .warning)
                screen.bar = ActionBar(
                    "The plotter is back",
                    "Waiting for it to stop, then raising the pen.",
                    [startOver, BarButton(.resumeInterruptedPlot, "Resume plot", role: .primary, enabled: false)]
                )

            case .ready?:
                screen.id = "plot.interrupted"
                screen.title = "Plot interrupted at \(percent)%"
                screen.subtitle = "\(name) stopped when the connection dropped. The pen is raised."
                screen.badge = Badge("Interrupted", .warning)
                screen.legend = goingOn
                screen.callout = Callout(
                    .warning,
                    "Before you resume",
                    "Check that the plotter's power light is on and the paper has not moved. "
                        + "Resume draws the interrupted stroke again, then carries on."
                )
                panel.eyebrow = "PROGRESS WHEN IT STOPPED"
                panel.badge = Badge("Ready to resume", .warning)
                panel.line = "The pen is raised"
                screen.bar = ActionBar(
                    "Ready to resume",
                    "Resume confirms the plotter has power and the paper is where it was.",
                    [startOver, BarButton(.resumeInterruptedPlot, "Resume plot", role: .primary)]
                )

            case .needsHome?:
                screen.id = "plot.interrupted.needsHome"
                screen.title = "Plot interrupted at \(percent)%"
                screen.subtitle = "\(name) stopped when the connection dropped."
                screen.badge = Badge("Interrupted", .warning)
                screen.legend = goingOn
                screen.callout = Callout(
                    .warning,
                    "Find home first",
                    "The plotter restarted or was moved, so it no longer knows where the pen is. "
                        + "Check that its power light is on and the paper has not moved, then find home."
                )
                panel.eyebrow = "PROGRESS WHEN IT STOPPED"
                panel.badge = Badge("Position unknown", .warning)
                panel.line = "Find home to resume"
                screen.bar = ActionBar(
                    "Find home to resume",
                    "Find home confirms the plotter has power. The plot can go on once it is home.",
                    [startOver, BarButton(.homeForResume, "Find home", role: .primary)]
                )

            case .unavailable(let reason)?:
                screen.bar = ActionBar(
                    "Resume unavailable", reason,
                    [BarButton(.returnToPreflight, "Return to preflight", role: .primary)]
                )

            case nil:
                // Once the plotter answers again the run still cannot continue: its position
                // and buffered moves were lost with the link.
                screen.bar = ActionBar(
                    "Resume unavailable",
                    reconnected
                        ? "The plotter is back, but this run can't be resumed. Start a new run from preflight."
                        : "Check the connection and confirm the plotter state before continuing.",
                    [
                        BarButton(.resumePlot, "Resume plot", enabled: false),
                        reconnected
                            ? BarButton(.returnToPreflight, "Return to preflight", role: .primary)
                            : BarButton(.checkConnection, "Check connection", role: .primary),
                    ]
                )
            }

        case .faulted(let message):
            screen.id = "plot.faulted"
            screen.title = "Plot ended with an error"
            screen.subtitle = "The controller reported \(message). \(name) is still open."
            screen.badge = Badge("Error", .danger)
            screen.legend = [LegendItem("Plotted", .plotted), LegendItem("Unplotted", .remaining)]
            screen.preview = .frozen
            screen.callout = Callout(
                .warning,
                "Before plotting again",
                "Check the plotter. Unlock the controller in Connect if it is locked, then run preflight and frame the sheet again."
            )
            panel.eyebrow = "LAST REPORTED PROGRESS"
            panel.badge = Badge("Error", .danger)
            panel.line = "Run ended before completion"
            panel.rows = [elapsed, paper]
            screen.bar = endedBar

        case .completed:
            screen.id = "plot.complete"
            screen.title = "Plot complete"
            screen.subtitle = "\(name) is finished. Remove the sheet when the carriage has stopped."
            screen.badge = Badge("Complete", .ok)
            screen.callout = Callout(
                .ok,
                "Plot finished",
                "Remove the sheet once the carriage has stopped."
            )
            panel.badge = Badge("Complete", .ok)
            panel.fillTone = .ok
            panel.line = finishedLine(artwork)
            panel.rows = [elapsed, InfoRow("Remaining", "00:00"), paper]
            screen.bar = ActionBar(
                "Plot finished",
                "\(artwork.fileName) · 100% complete",
                [
                    BarButton(.backToArtwork, "Back to artwork"),
                    BarButton(.prepareAnotherPlot, "Prepare another plot", role: .primary),
                ]
            )
        }

        screen.progress = panel
        screen.bar.buttons = screen.bar.buttons.map { button in
            var button = button
            switch button.action {
            case .resumePlot: button.enabled = run.canResume
            case .holdPlot: button.enabled = run.canHold
            case .requestStop, .retryStop: button.enabled = run.canRequestStop
            default: break
            }
            return button
        }
        return screen
    }

    /// The question asked before a held plot is ended. Nil when there is nothing to stop.
    public static func stopConfirmation(_ inputs: WorkspaceInputs) -> StopConfirmation? {
        guard let run = inputs.run, run.kind == .plot, run.canRequestStop, let artwork = inputs.artwork else {
            return nil
        }
        let percent = Int((run.progress * 100).rounded(.down))
        let doing: String
        switch run.phase {
        case .holding(let confirmed):
            doing = "is \(confirmed ? "paused" : "pausing") at \(percent)%"
        case .waitingForPenChange:
            doing = "is waiting for a pen change at \(percent)%"
        case .stopUnconfirmed:
            doing = "is at \(percent)%, and the plotter has not acknowledged the last stop"
        default:
            // Asking holds a moving plot; the plotter has not reported the hold yet.
            doing = "is pausing at \(percent)%"
        }
        return StopConfirmation(
            title: "Stop this plot?",
            message: "\(artwork.fileName) \(doing). Stopping ends this run. Your artwork stays open, but "
                + "you'll need to run preflight and frame the sheet before starting again.",
            stopTitle: "Stop Plot",
            cancelTitle: "Cancel"
        )
    }

    // MARK: Wording helpers

    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func passes(_ count: Int) -> String {
        count == 1 ? "1 pass" : "\(count) passes"
    }

    private static func layerCount(_ artwork: ArtworkSummary) -> String {
        if artwork.isGCodeFile { return "G-code file" }
        return artwork.layers.count == 1 ? "1 pen layer" : "\(artwork.layers.count) pen layers"
    }

    private static func penLine(_ artwork: ArtworkSummary) -> String {
        if artwork.isGCodeFile { return "G-code file" }
        guard let first = artwork.layers.first else { return "No pen layer" }
        if artwork.layers.count == 1 {
            return "Pen 1 of 1 · \(first.penName)"
        }
        return "\(artwork.layers.count) pen layers"
    }

    private static func finishedLine(_ artwork: ArtworkSummary) -> String {
        if artwork.isGCodeFile { return "G-code file finished" }
        let count = max(artwork.layers.count, 1)
        return "\(count) of \(count) pen layers finished"
    }

    private static func edgeList(_ edges: [SheetEdge]) -> String {
        let names = edges.map(\.rawValue)
        switch names.count {
        case 0: return "edge"
        case 1: return "\(names[0]) edge"
        case 2: return "\(names[0]) and \(names[1]) edges"
        default: return names.dropLast().joined(separator: ", ") + ", and \(names.last!) edges"
        }
    }

    private static func isOutside(_ fit: ArtworkFit) -> Bool {
        if case .outsideSheet = fit { return true }
        return false
    }

    private static func fitBadge(_ fit: ArtworkFit, fitting: Badge) -> Badge {
        switch fit {
        case .outsideSheet: return Badge("Outside sheet", .danger)
        case .sheetOutsideBed: return Badge("Paper off bed", .danger)
        case .fits, .noArtwork: return fitting
        }
    }

    private static func legend(for fit: ArtworkFit) -> [LegendItem] {
        isOutside(fit)
            ? [LegendItem("Pen path", .penPath), LegendItem("Outside sheet", .outside)]
            : [LegendItem("Pen path", .penPath)]
    }
}
