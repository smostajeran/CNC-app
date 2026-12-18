import CNCCore
import SwiftUI
import UniformTypeIdentifiers

/// One stage of the workspace: heading, preview card, inspector and action bar.
struct WorkspaceStageView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.workspaceCompact) private var compact
    @Environment(\.workspaceShort) private var short
    let screen: WorkspaceScreen

    var body: some View {
        if compact {
            compactBody
        } else {
            regularBody
        }
    }

    /// One scrolling column with the heading inside it, and the actions pinned below.
    private var compactBody: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    WorkspaceHeading(screen: screen)
                    // Without scrolling: the steps to connect, and how far the plot has got.
                    if screen.layout == .device || screen.layout == .plot {
                        inspectorCard
                        primaryCard
                    } else {
                        primaryCard
                        inspectorCard
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, short ? 10 : 16)
                .padding(.bottom, 12)
            }
            WorkspaceActionBar(bar: screen.bar) { model.perform($0) }
                .padding(.horizontal, 10)
                .padding(.vertical, short ? 6 : 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var regularBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            WorkspaceHeading(screen: screen)

            GeometryReader { proxy in
                let stacked = proxy.size.width < WS.stackedBreakpoint
                ScrollView(.vertical, showsIndicators: true) {
                    workArea(stacked: stacked)
                        .frame(minHeight: proxy.size.height, alignment: .top)
                }
            }

            // Pinned: the stage's actions stay reachable however small the window is.
            WorkspaceActionBar(bar: screen.bar) { model.perform($0) }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func workArea(stacked: Bool) -> some View {
        if stacked {
            VStack(spacing: 18) {
                primaryCard
                inspectorCard
            }
        } else {
            HStack(alignment: .top, spacing: 18) {
                primaryCard
                inspectorCard
                    .frame(width: WS.inspectorWidth)
            }
        }
    }

    @ViewBuilder
    private var primaryCard: some View {
        switch screen.layout {
        case .device:
            WorkspaceCard(horizontalPadding: 18, verticalPadding: 16) {
                DeviceCardContent(screen: screen)
            }
        case .chooseArtwork:
            WorkspaceCard(horizontalPadding: 18, verticalPadding: 17) {
                ImportCardContent()
            }
        default:
            WorkspaceCard(horizontalPadding: 18, verticalPadding: 16) {
                PreviewCardContent(screen: screen)
            }
        }
    }

    private var inspectorCard: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 14) {
                switch screen.layout {
                case .device:
                    DeviceInspector(screen: screen)
                case .chooseArtwork:
                    CreateArtworkInspector(screen: screen)
                case .prepareOverview:
                    PaperAndPenInspector(screen: screen)
                case .placement:
                    PlacementInspector(screen: screen)
                case .paperOrigin:
                    PaperOriginInspector(screen: screen)
                case .penLayer:
                    PenLayerInspector(screen: screen)
                case .check:
                    InspectorHeader(eyebrow: screen.checklistEyebrow, title: screen.checklistTitle)
                    ChecklistView(rows: screen.checklist)
                case .plot:
                    RunStatusInspector(screen: screen)
                }
                Spacer(minLength: 0)
                if let callout = screen.callout {
                    CalloutView(callout: callout)
                }
            }
        }
    }
}

// MARK: - Primary cards

private struct CardHeader: View {
    let eyebrow: String
    let title: String
    let badge: Badge?

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                WS.eyebrow(eyebrow)
                Text(title)
                    .font(WS.font(19, .semibold))
                    .foregroundColor(WS.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let badge {
                BadgeView(badge: badge)
            }
        }
    }
}

private struct DeviceCardContent: View {
    @EnvironmentObject private var model: AppModel
    let screen: WorkspaceScreen

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(
                eyebrow: "PLOTTER",
                title: model.isSimulated ? SimulatedLink.label : "TA-4 pen plotter",
                badge: screen.badge
            )
            DeviceOverview(
                bedWidth: model.machine.travelX,
                bedHeight: model.machine.travelY,
                ready: model.workspaceInputs.deviceReady,
                head: model.xyHomedThisSession ? model.liveHeadPosition : nil
            )
            .aspectRatio(DeviceOverview.reference.width / DeviceOverview.reference.height, contentMode: .fit)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            VStack(spacing: 8) {
                ForEach(screen.deviceRows) { row in
                    InfoRowView(label: row.label, value: row.value, size: 13)
                }
            }
        }
    }
}

private struct ImportCardContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.workspaceCompact) private var compact
    @State private var targeted = false

    private var hint: String {
        WS.touch
            ? "Start from a template, write, draw or trace a picture. Or open an SVG or G-code file from Files."
            : "Start from a template, write, draw or trace a picture. Or drop an SVG or G-code file here."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 12) {
                Image(systemName: "pencil.and.outline")
                    .font(.system(size: 24, weight: .regular))
                    .foregroundColor(WS.accent)
                    .frame(width: 58, height: 58)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
                Text("Make something to plot")
                    .font(WS.font(19, .semibold))
                    .foregroundColor(WS.ink)
                    .multilineTextAlignment(.center)
                Text(hint)
                    .font(WS.font(13))
                    .foregroundColor(WS.steel)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 380)
                WrappingRow(spacing: 9) {
                    Button("Create a design") { model.openStudio() }
                        .buttonStyle(WorkspaceButtonStyle(kind: .primary))
                    Button("Choose file…") { model.perform(.chooseFile) }
                        .buttonStyle(WorkspaceButtonStyle())
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(minHeight: compact ? 230 : 345)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(targeted ? Color(hex: 0xE3E9FB) : Color(hex: 0xEEF1F8))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        targeted ? WS.accent : Color(hex: 0x9EAED5),
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    )
            )
            .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
                guard let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        model.openArtwork(url: url)
                    }
                }
                return true
            }

            InfoRowView(label: "Supported formats", value: "SVG · G-code", size: 13)
        }
    }
}

private struct PreviewCardContent: View {
    @EnvironmentObject private var model: AppModel
    let screen: WorkspaceScreen

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(
                eyebrow: "PLOT PREVIEW",
                title: model.artworkSummary?.fileName ?? "No artwork",
                badge: screen.badge
            )
            BedPreview(content: model.previewContent(for: screen))
                .aspectRatio(BedPreview.reference.width / BedPreview.reference.height, contentMode: .fit)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            // A narrow card keeps the legend and drops the note rather than cutting it short.
            ViewThatFits(in: .horizontal) {
                legend(note: true)
                legend(note: false)
            }
        }
    }

    private func legend(note: Bool) -> some View {
        HStack(spacing: 14) {
            ForEach(screen.legend) { item in
                HStack(spacing: 6) {
                    LegendSwatchView(swatch: item.swatch)
                    Text(item.label)
                        .font(WS.font(11, .medium))
                        .foregroundColor(WS.steel)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if note {
                Text("Top view · millimetres")
                    .font(WS.font(11, .medium))
                    .foregroundColor(WS.steel)
                    .lineLimit(1)
            }
        }
    }
}

private struct LegendSwatchView: View {
    let swatch: LegendSwatch

    var body: some View {
        switch swatch {
        case .framePath, .framedPath:
            Rectangle()
                .stroke(
                    swatch == .framedPath ? Color(hex: 0x426586) : Color(hex: 0x9B6E29),
                    style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])
                )
                .frame(width: 12, height: 3)
        case .penPath, .plotted:
            RoundedRectangle(cornerRadius: 1.5).fill(WS.accent).frame(width: 12, height: 3)
        case .remaining:
            RoundedRectangle(cornerRadius: 1.5).fill(Color(hex: 0xA6B4D7)).frame(width: 12, height: 3)
        case .redraw:
            RoundedRectangle(cornerRadius: 1.5).fill(BedPreview.redrawn).frame(width: 12, height: 3)
        case .outside:
            RoundedRectangle(cornerRadius: 1.5).fill(WS.danger).frame(width: 12, height: 3)
        }
    }
}

// MARK: - Inspectors

private struct DeviceInspector: View {
    @EnvironmentObject private var model: AppModel
    let screen: WorkspaceScreen

    var body: some View {
        InspectorHeader(eyebrow: screen.checklistEyebrow, title: screen.checklistTitle)
        ChecklistView(rows: screen.checklist)
        if model.isConnected {
            HStack(spacing: 8) {
                Text(connectedPortName)
                    .font(WS.font(11, .medium))
                    .foregroundColor(WS.steel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Button("Disconnect") { model.disconnect() }
                    .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
                    .disabled(model.run?.isActive == true)
            }
        } else if model.isSimulated {
            EmptyView()
        } else if model.linkMedium == .network {
            VStack(alignment: .leading, spacing: 6) {
                Text("Bridge address")
                    .font(WS.font(11, .medium))
                    .foregroundColor(WS.steel)
                TextField("192.168.4.1:23", text: $model.bridgeAddress)
                    .textFieldStyle(.roundedBorder)
                    .font(WS.font(13))
                    .addressEntry()
                    .disabled(model.connectionState == .connecting)
                    .accessibilityLabel("Bridge address")
                Text(
                    "iPhone and iPad apps cannot open a USB serial cable, so Penlift reaches the "
                        + "controller through a serial-to-Wi-Fi bridge. Port 23 is used when none is given."
                )
                .font(WS.font(11))
                .foregroundColor(WS.steel)
                .fixedSize(horizontal: false, vertical: true)
            }
        } else if model.ports.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                Text("USB cable")
                    .font(WS.font(11, .medium))
                    .foregroundColor(WS.steel)
                Picker("USB cable", selection: $model.selectedPort) {
                    ForEach(model.ports, id: \.path) { port in
                        Text(port.name).tag(Optional(port.path))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // With no plotter to hand, the simulated one stands in for it.
        if !model.isSimulated, !model.isConnected {
            VStack(alignment: .leading, spacing: 6) {
                Text("No plotter to hand?")
                    .font(WS.font(12, .semibold))
                    .foregroundColor(WS.ink)
                Text("Use a simulated one. Nothing real moves.")
                    .font(WS.font(11))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try without a plotter") { model.perform(.useSimulatedPlotter) }
                    .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
                    .disabled(model.connectionState == .connecting)
            }
            .padding(.top, 4)
        }
    }

    private var connectedPortName: String {
        if model.isSimulated { return SimulatedLink.label }
        if model.linkMedium == .network {
            return model.bridgeEndpoint?.label ?? "Network bridge"
        }
        return model.ports.first { $0.path == model.selectedPort }?.name ?? "USB serial"
    }
}

private struct CreateArtworkInspector: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.workspaceCompact) private var compact
    let screen: WorkspaceScreen

    var body: some View {
        InspectorHeader(eyebrow: screen.checklistEyebrow, title: screen.checklistTitle)
        option(
            "Paste from clipboard",
            "Use artwork you copied from another app.",
            "Paste"
        ) { model.pasteArtwork() }
        option(
            "Sketch by hand",
            "Draw freehand, then use the drawing as the artwork.",
            "Open ink canvas"
        ) { model.openTool(.inkCanvas) }
        // The composer's three panes do not fit a phone-sized screen.
        if !compact {
            option(
                "Build a page",
                "Combine artwork, text, and shapes.",
                "Open Compose"
            ) { model.openTool(.compose) }
        }
    }

    private func option(
        _ title: String,
        _ detail: String,
        _ button: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(WS.font(13, .semibold))
                .foregroundColor(WS.ink)
            Text(detail)
                .font(WS.font(12))
                .foregroundColor(WS.steel)
                .fixedSize(horizontal: false, vertical: true)
            Button(button, action: action)
                .buttonStyle(WorkspaceButtonStyle(height: 30))
        }
    }
}

/// Paper size picker. Changes the sheet, not where the sheet sits on the bed.
private struct PaperPicker: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let current = model.page.format
        let formats = PageFormat.presets.contains(where: { $0.id == current.id })
            ? PageFormat.presets
            : [current] + PageFormat.presets
        VStack(alignment: .leading, spacing: 4) {
            Text("Paper")
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            Picker("Paper", selection: Binding(
                get: { model.page.format.id },
                set: { id in
                    if let format = formats.first(where: { $0.id == id }), id != model.page.format.id {
                        model.setPageFormat(format)
                    }
                }
            )) {
                ForEach(formats) { format in
                    Text(String(format: "%@ · %.0f × %.0f mm", format.name, format.widthMm, format.heightMm))
                        .tag(format.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PaperAndPenInspector: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.workspaceCompact) private var compact
    let screen: WorkspaceScreen

    var body: some View {
        let inputs = model.workspaceInputs
        InspectorHeader(eyebrow: screen.checklistEyebrow, title: screen.checklistTitle)
        Rectangle().fill(WS.mist).frame(height: 1)
        VStack(spacing: 12) {
            InfoRowView(label: "Paper preset", value: inputs.sheet.name)
            InfoRowView(label: "Sheet size", value: inputs.sheet.sizeLabel)
            InfoRowView(label: "Paper origin", value: inputs.sheet.originLabel)
        }
        Rectangle().fill(WS.mist).frame(height: 1)
        if let artwork = inputs.artwork {
            if artwork.isGCodeFile {
                InfoRowView(label: "Pen moves", value: "From the G-code file")
            } else {
                Text("Pen layers")
                    .font(WS.font(13, .semibold))
                    .foregroundColor(WS.ink)
                VStack(spacing: 6) {
                    ForEach(model.plotLayers) { layer in
                        PenLayerRow(layer: layer, detail: nil, selected: false)
                    }
                }
                InfoRowView(
                    label: "Passes",
                    value: model.plotLayers.map { String($0.pen.passes) }.joined(separator: " · ")
                )
            }
        }
        HStack(spacing: 9) {
            Button("Placement") { model.perform(.adjustPlacement) }
                .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 10, fontSize: 12, expands: true))
            Button("Pen settings") { model.perform(.penSettings) }
                .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 10, fontSize: 12, expands: true))
        }
        if inputs.artwork?.isGCodeFile == false {
            if model.canEditInkSketch {
                Button("Edit sketch") { model.openTool(.inkCanvas) }
                    .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 10, fontSize: 12, expands: true))
                    .help("Reopen this sketch on the ink canvas")
            }
            HStack(spacing: 9) {
                Button("Edit design") { model.openStudio() }
                    .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 10, fontSize: 12, expands: true))
                    .help("Add text, graphics or a drawing, and move things around on the paper")
                // The composer's three panes do not fit a phone-sized screen.
                if !compact {
                    Button("Edit in Compose") { model.openTool(.compose) }
                        .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 10, fontSize: 12, expands: true))
                        .help("Layers, guides and exact measurements for this page")
                }
            }
        }
    }
}

private struct PenLayerRow: View {
    let layer: PageLayer
    let detail: String?
    let selected: Bool

    var body: some View {
        HStack(spacing: 8) {
            PenSample(pen: layer.pen)
            VStack(alignment: .leading, spacing: 2) {
                Text(layer.pen.summary)
                    .font(WS.font(12, .semibold))
                    .foregroundColor(WS.ink)
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(WS.font(11))
                        .foregroundColor(WS.steel)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if selected {
                Text("✓")
                    .font(WS.font(12, .semibold))
                    .foregroundColor(WS.accent)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected || detail == nil ? Color(hex: 0xEBEFFF) : WS.window))
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
    }
}

private struct PlacementInspector: View {
    @EnvironmentObject private var model: AppModel
    let screen: WorkspaceScreen

    var body: some View {
        let bounds = model.placementBounds
        let target = model.hasPlaceableArtwork ? model.placementTarget : nil
        let editable = target != nil && bounds != nil

        InspectorHeader(eyebrow: screen.checklistEyebrow, title: screen.checklistTitle)
        PaperPicker()
        HStack(spacing: 10) {
            NumberField(label: "X from origin (mm)", value: bounds?.minX, enabled: editable) {
                model.setPlacementPosition(x: $0)
            }
            NumberField(label: "Y from origin (mm)", value: bounds?.minY, enabled: editable) {
                model.setPlacementPosition(y: $0)
            }
        }
        HStack(spacing: 10) {
            NumberField(label: "Scale (%)", value: target.map { $0.scale * 100 }, decimals: 0, enabled: editable) {
                model.setPlacementScale(percent: $0)
            }
            NumberField(label: "Rotation (°)", value: target?.rotationDegrees, decimals: 0, enabled: editable) {
                model.setPlacementRotation(degrees: $0)
            }
        }
        HStack(spacing: 9) {
            Button("Centre on sheet") { model.centerArtworkOnSheet() }
                .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 10, fontSize: 12, expands: true))
            Button("Fit to sheet") { model.fitArtworkToSheet() }
                .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 10, fontSize: 12, expands: true))
        }
        .disabled(!editable)

        // Where the sheet sits on the machine is a separate setting from where the
        // artwork sits on the sheet.
        VStack(alignment: .leading, spacing: 7) {
            InfoRowView(label: "Paper origin on bed", value: model.workspaceInputs.sheet.originLabel)
            Button("Check paper origin") { model.openPrepare(.paperOrigin) }
                .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
        }
    }
}

private struct PaperOriginInspector: View {
    @EnvironmentObject private var model: AppModel
    let screen: WorkspaceScreen

    private static let steps: [Double] = [1, 5, 10, 50]

    var body: some View {
        let inputs = model.workspaceInputs
        let canJog = inputs.deviceReady && model.allowsManualCommands && !(model.run?.isActive ?? false)

        InspectorHeader(eyebrow: screen.checklistEyebrow, title: screen.checklistTitle)
        VStack(alignment: .leading, spacing: 6) {
            Text("Step size (mm)")
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            HStack(spacing: 6) {
                ForEach(Self.steps, id: \.self) { step in
                    Button(String(format: "%.0f", step)) { model.jogStep = step }
                        .buttonStyle(WorkspaceButtonStyle(
                            kind: model.jogStep == step ? .primary : .secondary,
                            height: 29,
                            horizontalPadding: 10,
                            cornerRadius: 6,
                            fontSize: 12,
                            minWidth: 46
                        ))
                        .accessibilityLabel(String(format: "%.0f millimetre step", step))
                        .accessibilityAddTraits(model.jogStep == step ? .isSelected : [])
                }
            }
        }
        VStack(spacing: 6) {
            jog("↑ +Y", dx: 0, dy: 1, help: "Move toward the top of the preview")
            HStack(spacing: 6) {
                jog("← −X", dx: -1, dy: 0, help: "Move toward the left of the preview")
                jog("→ +X", dx: 1, dy: 0, help: "Move toward the right of the preview")
            }
            jog("↓ −Y", dx: 0, dy: -1, help: "Move toward the bottom of the preview")
        }
        .frame(maxWidth: .infinity)
        .disabled(!canJog)

        VStack(spacing: 6) {
            InfoRowView(label: "Head from home", value: positionLabel)
            InfoRowView(label: "Paper origin on bed", value: inputs.sheet.originLabel)
        }
    }

    private var positionLabel: String {
        guard let head = model.liveHeadPosition else { return "Not reported" }
        guard model.xyHomedThisSession else { return "Not homed" }
        return String(format: "X %.1f · Y %.1f mm", head.x, head.y)
    }

    private func jog(_ title: String, dx: Double, dy: Double, help: String) -> some View {
        Button(title) {
            model.jog(dx: dx * model.jogStep, dy: dy * model.jogStep)
        }
        .buttonStyle(WorkspaceButtonStyle(height: 29, horizontalPadding: 10, cornerRadius: 6, fontSize: 12, minWidth: 76))
        .help(help)
    }
}

private struct PenLayerInspector: View {
    @EnvironmentObject private var model: AppModel
    let screen: WorkspaceScreen

    var body: some View {
        let layers = model.isGCodeArtwork ? [] : model.page.penLayers
        let active = model.isGCodeArtwork ? nil : model.activePenLayer

        InspectorHeader(eyebrow: screen.checklistEyebrow, title: screen.checklistTitle)
        if model.isGCodeArtwork {
            InfoRowView(label: "Pen moves", value: "From the G-code file")
        } else {
            VStack(spacing: 6) {
                ForEach(layers) { layer in
                    Button {
                        model.selectedLayerID = layer.id
                    } label: {
                        PenLayerRow(
                            layer: layer,
                            detail: "\(layer.name) · " + itemLabel(model.itemCount(inLayer: layer.id), selected: layer.id == active?.id),
                            selected: layer.id == active?.id
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 8) {
                Button("Add pen") { model.addPenLayer() }
                    .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
                    .help("Adds a pen in a colour not yet in use. New artwork goes on the selected pen.")
                Button("Remove pen") {
                    if let id = active?.id { model.removePenLayer(id) }
                }
                .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
                .disabled(!(active.map { model.page.canRemoveLayer($0.id) } ?? false))
                .help("Removes the selected pen when nothing is drawn with it")
            }
        }
        let knife = active?.pen.tool == .knife
        if let active {
            PenToolPicker(tool: active.pen.tool) { tool in
                edit { pen in
                    switch tool {
                    case .knife: if pen.tool != .knife { pen.useKnife(for: pen.knife.material ?? .paper) }
                    case .pen: pen.usePen()
                    }
                }
            }
            PenNameField(name: active.pen.name, label: knife ? "Knife name" : "Pen name") { name in
                edit { $0.name = name }
            }
            PenSwatchPicker(hex: active.pen.colorHex, title: knife ? "Colour in the preview" : "Ink colour") { hex in
                edit { $0.colorHex = hex }
            }
            if knife {
                KnifeMaterialPicker(material: active.pen.knife.material) { material in
                    edit { $0.useKnife(for: material) }
                }
                HStack(spacing: 10) {
                    NumberField(label: "Blade offset (mm)", value: active.pen.knife.bladeOffsetMm, decimals: 2) { value in
                        edit { $0.knife.bladeOffsetMm = value }
                    }
                    .help("How far the blade's tip trails the centre of its holder. It is printed on the blade's packet: often 0.25 mm for a 45° blade and 0.5 mm for a 60° one.")
                    NumberField(label: "Overcut (mm)", value: active.pen.knife.overcutMm, decimals: 1) { value in
                        edit { $0.knife.overcutMm = value }
                    }
                    .help("How far a closed shape is cut past its start, so the piece comes free")
                }
            } else {
                NumberField(label: "Tip width (mm)", value: active.pen.tipWidthMm, decimals: 2) { value in
                    edit { $0.tipWidthMm = value }
                }
                PenTipPicker(width: active.pen.tipWidthMm) { size in
                    edit { $0.tipWidthMm = size }
                }
            }
        }
        HStack(spacing: 10) {
            NumberField(label: knife ? "Cut speed (mm/min)" : "Feed (mm/min)", value: active?.pen.drawFeed, decimals: 0) { value in
                edit { $0.drawFeed = min(max(value, 50), 10_000) }
            }
            NumberField(label: "Passes", value: active.map { Double($0.pen.passes) }, decimals: 0) { value in
                edit { $0.passes = min(max(Int(value.rounded()), 1), 10) }
            }
        }
        HStack(spacing: 10) {
            NumberField(label: knife ? "Cut pressure (0–1)" : "Pressure (0–1)", value: active?.pen.pressure, decimals: 2) { value in
                edit { $0.pressure = min(max(value, 0), 1) }
            }
            NumberField(label: "Lift delay (ms)", value: active?.pen.liftDelayMs, decimals: 0) { value in
                edit { $0.liftDelayMs = min(max(value, 0), 5_000) }
            }
        }
        if knife {
            Button("Add test cut") { model.addKnifeTestCut() }
                .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 12, fontSize: 12))
                .help("Adds a 10 mm square with a triangle inside to the page. Cut it on a spare corner: the triangle should drop out and the square lift away with sharp corners.")
        } else if let active {
            PenDirectionPicker(
                mode: active.pen.strokeDirection,
                pull: active.pen.pullDirection,
                pickMode: { mode in edit { $0.strokeDirection = mode } },
                pickPull: { pull in edit { $0.pullDirection = pull } }
            )
        }
    }

    private func itemLabel(_ count: Int, selected: Bool) -> String {
        let items = count == 0 ? "nothing drawn yet" : count == 1 ? "1 item" : "\(count) items"
        return selected ? "\(items) · selected" : items
    }

    private func edit(_ change: @escaping (inout PenPreset) -> Void) {
        guard let id = model.activePenLayer?.id else { return }
        model.updateLayer(id) { change(&$0.pen) }
    }
}

/// The pen's name, as it is asked for at a pen change.
private struct PenNameField: View {
    let name: String
    var label = "Pen name"
    let commit: (String) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(WS.font(12))
                .focused($focused)
                .onSubmit(apply)
                .onChange(of: focused) { isFocused in
                    if !isFocused { apply() }
                }
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { text = name }
        .onChange(of: name) { value in
            if !focused { text = value }
        }
    }

    private func apply() {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty, cleaned != name { commit(String(cleaned.prefix(40))) }
        text = cleaned.isEmpty ? name : String(cleaned.prefix(40))
    }
}

private struct RunStatusInspector: View {
    @EnvironmentObject private var model: AppModel
    let screen: WorkspaceScreen

    var body: some View {
        if let panel = screen.progress {
            WS.eyebrow(panel.eyebrow, color: WS.accent)
            HStack(alignment: .center, spacing: 10) {
                Text(panel.percentLabel)
                    .font(WS.font(39, .bold))
                    .foregroundColor(WS.ink)
                    .monospacedDigit()
                Spacer(minLength: 6)
                BadgeView(badge: panel.badge)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color(hex: 0xE3E8F5))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(panel.fillTone == .ok ? Color(hex: 0x3D7353) : WS.accent)
                        .frame(width: proxy.size.width * CGFloat(min(max(panel.fraction, 0), 1)))
                }
            }
            .frame(height: 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Plot progress")
            .accessibilityValue(panel.percentLabel)
            Text(panel.line)
                .font(WS.font(12, .medium))
                .foregroundColor(WS.steel)
                .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(WS.mist).frame(height: 1)
            VStack(spacing: 12) {
                ForEach(panel.rows) { row in
                    InfoRowView(label: row.label, value: row.value)
                    // The pen being asked for, drawn as it draws, so it is easy to pick out.
                    if row.label == "Pen to load",
                       let pen = model.page.layers.first(where: { $0.pen.summary == row.value })?.pen {
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            PenSample(pen: pen, scale: 6)
                            Circle()
                                .fill(Color(penHex: pen.colorHex))
                                .frame(width: 14, height: 14)
                                .overlay(Circle().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
                        }
                        .accessibilityHidden(true)
                    }
                }
            }
        } else {
            InspectorHeader(eyebrow: screen.checklistEyebrow, title: screen.checklistTitle)
            ChecklistView(rows: screen.checklist)
        }
    }
}

extension Color {
    /// A pen preset colour such as `#1A2B3C`. Falls back to ink.
    init(penHex: String) {
        let digits = penHex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        if digits.count == 6, let value = UInt32(digits, radix: 16) {
            self.init(hex: value)
        } else {
            self.init(hex: 0x242426)
        }
    }
}

extension AppModel {
    /// What the bed preview should draw for `screen`, from the live job and device state.
    func previewContent(for screen: WorkspaceScreen) -> BedPreviewContent {
        let inputs = workspaceInputs
        var content = BedPreviewContent(
            bedWidth: machine.travelX,
            bedHeight: machine.travelY,
            sheet: inputs.sheet,
            style: screen.preview
        )
        content.path = artworkPreview
        content.ink = isSimulated ? simulatedInk : []
        content.pens = isGCodeArtwork ? [] : plotLayers.map(\.pen)
        content.drawBounds = artworkDrawBounds
        if case .outsideSheet(let edges) = artworkFit {
            content.outsideEdges = edges
        }

        switch screen.preview {
        case .selection:
            if let onSheet = placementBounds, hasPlaceableArtwork {
                // Placement is measured from the paper origin; the preview is in bed millimetres.
                content.selection = PlotBounds(
                    minX: onSheet.minX + page.bedOriginX,
                    minY: onSheet.minY + page.bedOriginY,
                    maxX: onSheet.maxX + page.bedOriginX,
                    maxY: onSheet.maxY + page.bedOriginY
                )
            } else {
                content.selection = artworkDrawBounds
            }
        case .originTarget:
            let corner = PlotPoint(x: page.bedOriginX, y: page.bedOriginY)
            content.originTarget = xyHomedThisSession ? (liveHeadPosition ?? corner) : corner
        case .progress, .frozen:
            if let parts = interruptedPreviewParts, screen.legend.contains(where: { $0.swatch == .redraw }) {
                content.done = parts.done
                content.redraw = parts.redraw
                content.remaining = parts.remaining
            } else if let parts = runPreviewParts {
                // On the simulated plotter the sheet shows what was drawn: the plan's own
                // idea of it runs ahead of the pen by what the plotter has read.
                content.done = isSimulated ? nil : parts.done
                content.remaining = parts.remaining
                if screen.preview == .progress, run?.isActive == true {
                    content.head = liveHeadPosition
                    if let phase = run?.phase, case .holding = phase { content.headPaused = true }
                }
            } else {
                content.style = .path
            }
        default:
            break
        }
        return content
    }
}
