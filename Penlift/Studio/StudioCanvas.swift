import CNCCore
import SwiftUI

/// Where the sheet of paper sits in the canvas view.
struct StudioSheetLayout {
    let sheet: CGRect
    /// Points per millimetre.
    let scale: CGFloat
    /// The paper as it lies on the bed.
    let format: PageFormat
    /// A form is shown whole and the way it is read, even where it lies turned on the
    /// bed or runs past the paper.
    let form: PageForm?
    /// The view and the sheet as first fitted in it, which a zoom is worked out against.
    let frame: CanvasZoom.Frame
    /// How far the sheet is zoomed, kept within what this view allows.
    let zoom: CanvasZoom

    /// How close to the middle of the view an edge of a zoomed sheet can be brought, so
    /// that a corner can be moved clear of the zoom buttons.
    static var zoomMargin: CGFloat { WS.touch ? 64 : 48 }

    init(size: CGSize, format: PageFormat, inset: CGFloat, form: PageForm? = nil, zoom: CanvasZoom = .fit) {
        self.format = format
        self.form = form
        let availableWidth = max(size.width - 2 * inset, 10)
        let availableHeight = max(size.height - 2 * inset, 10)
        let widthMm = CGFloat(max(form?.widthMm ?? format.widthMm, 1))
        let heightMm = CGFloat(max(form?.heightMm ?? format.heightMm, 1))
        let fitted = min(availableWidth / widthMm, availableHeight / heightMm)
        let width = widthMm * fitted
        let height = heightMm * fitted
        let frame = CanvasZoom.Frame(
            viewWidth: Double(size.width), viewHeight: Double(size.height),
            sheetX: Double((size.width - width) / 2), sheetY: Double((size.height - height) / 2),
            sheetWidth: Double(width), sheetHeight: Double(height),
            marginPoints: Double(Self.zoomMargin)
        )
        let settled = zoom.settled(in: frame)
        let corner = settled.place(x: frame.sheetX, y: frame.sheetY)
        self.frame = frame
        self.zoom = settled
        scale = fitted * CGFloat(settled.scale)
        sheet = CGRect(
            x: CGFloat(corner.x), y: CGFloat(corner.y),
            width: width * CGFloat(settled.scale), height: height * CGFloat(settled.scale)
        )
    }

    /// Paper millimetres, Y up from the sheet's lower-left corner, to view points.
    func point(_ paper: PlotPoint) -> CGPoint {
        let shown = form?.upright(paper) ?? paper
        return CGPoint(x: sheet.minX + CGFloat(shown.x) * scale, y: sheet.maxY - CGFloat(shown.y) * scale)
    }

    func paper(_ point: CGPoint) -> PlotPoint {
        let shown = PlotPoint(x: Double((point.x - sheet.minX) / scale), y: Double((sheet.maxY - point.y) / scale))
        return form?.paper(shown) ?? shown
    }

    /// Maps an element's own coordinates to view points.
    func transform(for element: PageElement) -> CGAffineTransform {
        let origin = point(ElementGeometry.paperPoint(element, localX: 0, localY: 0))
        let alongX = point(ElementGeometry.paperPoint(element, localX: 1, localY: 0))
        let alongY = point(ElementGeometry.paperPoint(element, localX: 0, localY: 1))
        return CGAffineTransform(
            a: alongX.x - origin.x,
            b: alongX.y - origin.y,
            c: alongY.x - origin.x,
            d: alongY.y - origin.y,
            tx: origin.x,
            ty: origin.y
        )
    }
}

/// The strokes of each element in its own coordinates, kept until the element's
/// content or size changes. Moving, turning and scaling reuse them.
final class StudioShapeCache {
    struct Outline {
        let path: Path
        let box: PlotBounds?
    }

    private struct Entry {
        let kind: PageElement.Kind
        let width: Double
        let height: Double
        let outline: Outline
    }

    private var entries: [UUID: Entry] = [:]

    func outline(for element: PageElement, profile: MachineProfile) -> Outline {
        if let entry = entries[element.id],
           entry.width == element.widthMm,
           entry.height == element.heightMm,
           entry.kind == element.kind {
            return entry.outline
        }
        let job = try? PageComposer.plotJob(for: element, profile: profile)
        let outline = Outline(
            path: StudioArt.path(job?.polylines ?? []),
            box: ElementGeometry.localBox(of: element, profile: profile)
        )
        entries[element.id] = Entry(
            kind: element.kind,
            width: element.widthMm,
            height: element.heightMm,
            outline: outline
        )
        return outline
    }

    func forget(allBut ids: Set<UUID>) {
        guard entries.count > ids.count else { return }
        entries = entries.filter { ids.contains($0.key) }
    }
}

/// Turns drags on the studio's paper into edits: select, move, resize, turn, change
/// width, or draw. It holds no view, so the same code can be driven without a screen.
@MainActor
final class StudioInteraction: ObservableObject {
    enum Mode {
        case none, move, resize, rotate, width, draw
    }

    struct Handles {
        /// Lower-left, lower-right, upper-right, upper-left, as the element sees them.
        let corners: [CGPoint]
        let rotate: CGPoint
        let rotateStem: CGPoint
        let width: CGPoint?
    }

    private struct Drag {
        var mode: Mode
        var start: PageElement?
        var box: PlotBounds?
        var startPaper: PlotPoint
        var moved = false
    }

    /// The line being drawn, in view points.
    @Published private(set) var liveStroke: [CGPoint] = []
    /// Centre lines of the sheet the dragged element has snapped to, in paper millimetres.
    @Published private(set) var guideX: Double?
    @Published private(set) var guideY: Double?

    /// How far the canvas is zoomed in on the sheet.
    @Published private(set) var zoom = CanvasZoom.fit

    let cache = StudioShapeCache()
    private var drag: Drag?
    /// A finger or the pointer is down on the canvas.
    private var pressed = false
    /// Pinches and two-finger drags under way.
    private var twoFingerGestures = 0
    /// The press under way is part of a pinch, so it selects, moves and writes nothing.
    private var pressIsPartOfPinch = false

    /// How close, in points, a press must be to a handle to take hold of it.
    var grabRadius: CGFloat = WS.touch ? 24 : 12

    func handles(for element: PageElement, layout: StudioSheetLayout, profile: MachineProfile) -> Handles? {
        guard let box = cache.outline(for: element, profile: profile).box else { return nil }
        let corners = ElementGeometry.corners(of: element, box: box).map(layout.point)
        guard corners.count == 4 else { return nil }
        let topMiddle = CGPoint(x: (corners[2].x + corners[3].x) / 2, y: (corners[2].y + corners[3].y) / 2)
        let upX = corners[3].x - corners[0].x
        let upY = corners[3].y - corners[0].y
        let length = max(hypot(upX, upY), 0.001)
        let reach: CGFloat = WS.touch ? 30 : 22
        let rotate = CGPoint(x: topMiddle.x + upX / length * reach, y: topMiddle.y + upY / length * reach)
        let width = DesignStudio.hasFreeWidth(element)
            ? CGPoint(x: (corners[1].x + corners[2].x) / 2, y: (corners[1].y + corners[2].y) / 2)
            : nil
        return Handles(corners: corners, rotate: rotate, rotateStem: topMiddle, width: width)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    // MARK: - Zoom

    /// Zooms by `factor`, keeping what is under `point` where it is.
    func zoom(by factor: CGFloat, about point: CGPoint, in frame: CanvasZoom.Frame) {
        zoom = zoom.zoomed(by: Double(factor), aboutX: Double(point.x), aboutY: Double(point.y), in: frame)
    }

    func pan(by moved: CGSize, in frame: CanvasZoom.Frame) {
        zoom = zoom.panned(dx: Double(moved.width), dy: Double(moved.height), in: frame)
    }

    func zoomStep(closer: Bool, in frame: CanvasZoom.Frame) {
        zoom = zoom.stepped(closer: closer, in: frame)
    }

    func showWholeSheet() {
        zoom = .fit
    }

    /// A pinch or a two-finger drag began. Its first finger may already have picked
    /// something up or begun a line: that is put back, and the press does nothing more.
    func twoFingersBegan(model: AppModel) {
        twoFingerGestures += 1
        guard twoFingerGestures == 1 else { return }
        if let current = drag {
            if current.moved, let start = current.start {
                switch current.mode {
                case .move, .resize, .rotate, .width:
                    model.studioDrag(start)
                    model.studioEndDrag()
                case .none, .draw:
                    break
                }
            }
            drag = nil
        }
        liveStroke = []
        guideX = nil
        guideY = nil
        pressIsPartOfPinch = pressed
    }

    func twoFingersEnded() {
        twoFingerGestures = max(twoFingerGestures - 1, 0)
        // A finger still down stays part of the pinch until it lifts.
        if twoFingerGestures == 0, !pressed { pressIsPartOfPinch = false }
    }

    private func begin(at location: CGPoint, layout: StudioSheetLayout, model: AppModel) -> Drag {
        let paper = layout.paper(location)
        if model.studioDrawingActive {
            liveStroke = [location]
            return Drag(mode: .draw, start: nil, box: nil, startPaper: paper)
        }

        // The handles of the selected element come first: they may sit over other elements.
        if let selected = model.studioSelection, !selected.locked,
           let box = cache.outline(for: selected, profile: model.machine).box,
           let grips = handles(for: selected, layout: layout, profile: model.machine) {
            if distance(location, grips.rotate) <= grabRadius {
                return Drag(mode: .rotate, start: selected, box: box, startPaper: paper)
            }
            if let width = grips.width, distance(location, width) <= grabRadius {
                return Drag(mode: .width, start: selected, box: box, startPaper: paper)
            }
            if grips.corners.contains(where: { distance(location, $0) <= grabRadius }) {
                return Drag(mode: .resize, start: selected, box: box, startPaper: paper)
            }
        }

        let candidates = model.studioElements.filter { !$0.locked }
        var boxes: [UUID: PlotBounds] = [:]
        for element in candidates {
            boxes[element.id] = cache.outline(for: element, profile: model.machine).box
        }
        let slop = Double((WS.touch ? 10 : 4) / layout.scale)
        guard let id = DesignStudio.pick(
            elements: candidates, boxes: boxes, paperX: paper.x, paperY: paper.y, slopMm: slop,
            format: model.page.format, profile: model.machine
        ), let hit = candidates.first(where: { $0.id == id }) else {
            return Drag(mode: .none, start: nil, box: nil, startPaper: paper)
        }
        model.studioSelect(id)
        return Drag(mode: .move, start: hit, box: boxes[id], startPaper: paper)
    }

    /// The pointer went down at `start` and is now at `location`.
    func changed(start: CGPoint, location: CGPoint, layout: StudioSheetLayout, model: AppModel) {
        pressed = true
        if twoFingerGestures > 0 { pressIsPartOfPinch = true }
        guard !pressIsPartOfPinch else { return }
        var current = drag ?? begin(at: start, layout: layout, model: model)
        if !current.moved {
            guard distance(start, location) > 3 else {
                drag = current
                return
            }
            current.moved = true
            if current.mode != .draw, current.mode != .none {
                model.studioBeginDrag()
            }
        }
        drag = current
        apply(current, start: start, location: location, layout: layout, model: model)
    }

    private func apply(
        _ current: Drag,
        start origin: CGPoint,
        location: CGPoint,
        layout: StudioSheetLayout,
        model: AppModel
    ) {
        let paper = layout.paper(location)
        switch current.mode {
        case .none:
            break
        case .draw:
            if let last = liveStroke.last, distance(last, location) >= 1.5 {
                liveStroke.append(location)
            }
        case .move:
            guard let start = current.start, let box = current.box else { return }
            let result = DesignStudio.moved(
                start,
                box: box,
                dx: paper.x - layout.paper(origin).x,
                dy: paper.y - layout.paper(origin).y,
                format: model.page.format,
                snapMm: Platform.suppressesSnapping ? 0 : Double(6 / layout.scale)
            )
            guideX = result.guideX
            guideY = result.guideY
            model.studioDrag(result.element)
        case .resize:
            guard let start = current.start, let box = current.box else { return }
            let centre = ElementGeometry.center(of: start, box: box)
            let before = hypot(current.startPaper.x - centre.x, current.startPaper.y - centre.y)
            let after = hypot(paper.x - centre.x, paper.y - centre.y)
            guard before > 0.5 else { return }
            model.studioDrag(DesignStudio.resized(start, box: box, by: max(after / before, 0.05)))
        case .rotate:
            guard let start = current.start, let box = current.box else { return }
            let centre = ElementGeometry.center(of: start, box: box)
            let before = atan2(current.startPaper.y - centre.y, current.startPaper.x - centre.x)
            let after = atan2(paper.y - centre.y, paper.x - centre.x)
            let degrees = ElementGeometry.normalizedDegrees(
                start.rotationDegrees + (after - before) * 180 / .pi,
                snapWithin: Platform.suppressesSnapping ? 0 : 4
            )
            model.studioDrag(ElementGeometry.rotated(start, box: box, to: degrees))
        case .width:
            guard let start = current.start else { return }
            let local = ElementGeometry.localPoint(start, paperX: paper.x, paperY: paper.y)
            model.studioDrag(ElementGeometry.resized(start, widthMm: max(local.x, 8), fixedX: 0, fixedY: 0.5))
        }
    }

    /// The pointer came up. A press that never moved is a tap.
    func ended(start: CGPoint, layout: StudioSheetLayout, model: AppModel) {
        pressed = false
        if pressIsPartOfPinch || twoFingerGestures > 0 {
            pressIsPartOfPinch = false
            drag = nil
            return
        }
        let current = drag ?? begin(at: start, layout: layout, model: model)
        drag = nil
        guideX = nil
        guideY = nil
        switch current.mode {
        case .draw:
            let points = liveStroke.map(layout.paper)
            liveStroke = []
            if current.moved { model.studioAddStroke(points) }
        case .none:
            if !current.moved {
                // On a form, a tap on bare paper writes there.
                if model.formTapWrites {
                    model.formTap(at: layout.paper(start))
                } else {
                    model.studioSelect(nil)
                }
            }
        case .move, .resize, .rotate, .width:
            if current.moved { model.studioEndDrag() }
        }
    }
}

/// The sheet of paper with the design on it. Tap to select, drag to move, drag a
/// corner to resize, drag the round handle to turn. While drawing, a drag draws a line.
/// Pinch to zoom in, and drag with two fingers to move a zoomed sheet.
struct StudioCanvas: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var interaction = StudioInteraction()

    private static let background = Color(hex: 0xE9ECF3)
    static var inset: CGFloat { WS.touch ? 14 : 22 }

    private var drawing: Bool { model.studioDrawingActive }

    var body: some View {
        GeometryReader { proxy in
            let layout = StudioSheetLayout(
                size: proxy.size, format: model.page.format, inset: Self.inset, form: model.page.form,
                zoom: interaction.zoom
            )
            let frame = layout.frame
            let elements = model.studioElements
            let selection = model.studioSelection
            // The zoom buttons sit beside the canvas, not inside it, so that a screen
            // reader finds them where they are drawn.
            ZStack(alignment: .bottomTrailing) {
            Canvas { context, _ in
                draw(&context, layout: layout, elements: elements, selection: selection)
            }
            .background(Self.background)
            .background(
                CanvasZoomGestures(
                    isZoomed: !layout.zoom.isFit,
                    began: { interaction.twoFingersBegan(model: model) },
                    zoomed: { interaction.zoom(by: $0, about: $1, in: frame) },
                    panned: { interaction.pan(by: $0, in: frame) },
                    ended: { interaction.twoFingersEnded() }
                )
            )
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged {
                        interaction.changed(
                            start: $0.startLocation, location: $0.location, layout: layout, model: model
                        )
                    }
                    .onEnded {
                        interaction.ended(start: $0.startLocation, layout: layout, model: model)
                    }
            )
            .overlay { GeneratedPreview(session: model.generate, layout: layout) }
            .overlay(alignment: .top) { notice }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Design on \(model.page.format.name) paper")
            .accessibilityValue(elements.isEmpty ? "Empty" : "\(elements.count) items")
            // Read before the zoom buttons, which lie over it.
            .accessibilitySortPriority(1)
                StudioZoomControl(
                    zoom: layout.zoom,
                    closer: { interaction.zoomStep(closer: true, in: frame) },
                    further: { interaction.zoomStep(closer: false, in: frame) },
                    fit: { interaction.showWholeSheet() }
                )
                .accessibilityElement(children: .contain)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            // Keeps that order to the canvas and its buttons, not the whole screen.
            .accessibilityElement(children: .contain)
            // Another sheet or another form is shown whole to begin with.
            .onChange(of: model.page.format) { _ in interaction.showWholeSheet() }
            .onChange(of: model.page.form?.pageNumber) { _ in interaction.showWholeSheet() }
            .onChange(of: model.page.form?.name) { _ in interaction.showWholeSheet() }
        }
    }

    @ViewBuilder
    private var notice: some View {
        if drawing {
            banner("Drag on the paper to draw", tone: .info)
        } else if case .outsideSheet = model.artworkFit {
            banner("Part of the design is off the paper", tone: .warning)
        }
    }

    private func banner(_ text: String, tone: Tone) -> some View {
        Text(text)
            .font(WS.font(11, .semibold))
            .foregroundColor(tone.foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(tone.background))
            .padding(.top, 6)
            .allowsHitTesting(false)
    }

    // MARK: - Drawing

    private func draw(
        _ context: inout GraphicsContext,
        layout: StudioSheetLayout,
        elements: [PageElement],
        selection: PageElement?
    ) {
        let paper = Path(roundedRect: layout.sheet, cornerRadius: 2)
        context.fill(
            Path(roundedRect: layout.sheet.offsetBy(dx: 0, dy: 2), cornerRadius: 2),
            with: .color(Color.black.opacity(0.08))
        )
        context.fill(paper, with: .color(.white))
        if let form = model.page.form {
            drawForm(&context, form: form, layout: layout)
        }
        context.stroke(paper, with: .color(Color(hex: 0xC9CEDB)), lineWidth: 1)

        let cache = interaction.cache
        cache.forget(allBut: Set(model.page.elements.map(\.id)))
        // Each item is drawn the way its pen draws it: the ink colour, at the tip's true width.
        let pens = Dictionary(uniqueKeysWithValues: model.page.layers.map { ($0.id, $0.pen) })
        for element in elements {
            let outline = cache.outline(for: element, profile: model.machine)
            let pen = pens[element.layerID]
            context.stroke(
                outline.path.applying(layout.transform(for: element)),
                with: .color(pen.map { Color(penHex: $0.colorHex) } ?? WS.ink),
                style: PenStroke.style(for: pen, scale: layout.scale)
            )
        }

        let liveStroke = interaction.liveStroke
        // The Generate panel shows its own drawing, or its own invitation, on the paper.
        if elements.isEmpty, liveStroke.isEmpty, model.studioPanel != .generate, model.page.form == nil {
            context.draw(
                Text(drawing ? "Draw here" : "Pick a template, or add text and graphics")
                    .font(WS.font(13, .medium))
                    .foregroundColor(WS.steel),
                at: CGPoint(x: layout.sheet.midX, y: layout.sheet.midY)
            )
        }

        drawGuides(&context, layout: layout)

        if !drawing, let selection,
           let grips = interaction.handles(for: selection, layout: layout, profile: model.machine) {
            drawSelection(&context, handles: grips)
        }

        if liveStroke.count > 1 {
            var line = Path()
            line.addLines(liveStroke)
            context.stroke(
                line,
                with: .color(WS.accent),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )
        }
    }

    /// The printed form behind the writing, and the parts of it the pen cannot reach.
    private func drawForm(_ context: inout GraphicsContext, form: PageForm, layout: StudioSheetLayout) {
        if let picture = FormPicture.image(for: form.image) {
            // The canvas shows the form as it is read, so its picture goes straight in.
            let upright = CGRect(
                origin: uprightPoint(PlotPoint(x: 0, y: form.heightMm), form: form, layout: layout),
                size: CGSize(width: CGFloat(form.widthMm) * layout.scale, height: CGFloat(form.heightMm) * layout.scale)
            )
            context.draw(Image(decorative: picture, scale: 1), in: upright)
        }
        let lost = form.beyond(model.page.format)
        guard !lost.isEmpty else { return }
        var strips = Path()
        func strip(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
            guard width > 0.05, height > 0.05 else { return }
            let corner = uprightPoint(PlotPoint(x: x, y: y + height), form: form, layout: layout)
            strips.addRect(CGRect(
                x: corner.x, y: corner.y, width: CGFloat(width) * layout.scale, height: CGFloat(height) * layout.scale
            ))
        }
        strip(0, 0, lost.leftMm, form.heightMm)
        strip(form.widthMm - lost.rightMm, 0, lost.rightMm, form.heightMm)
        strip(0, 0, form.widthMm, lost.bottomMm)
        strip(0, form.heightMm - lost.topMm, form.widthMm, lost.topMm)
        context.fill(strips, with: .color(Color(hex: 0xB3261E).opacity(0.16)))
    }

    /// A point of the form as it is read, in the view.
    private func uprightPoint(_ upright: PlotPoint, form: PageForm, layout: StudioSheetLayout) -> CGPoint {
        layout.point(form.paper(upright))
    }

    private func drawGuides(_ context: inout GraphicsContext, layout: StudioSheetLayout) {
        var guides = Path()
        // Drawn from end to end on the paper, so they stay right when a form is shown turned.
        if let guideX = interaction.guideX {
            guides.move(to: layout.point(PlotPoint(x: guideX, y: 0)))
            guides.addLine(to: layout.point(PlotPoint(x: guideX, y: layout.format.heightMm)))
        }
        if let guideY = interaction.guideY {
            guides.move(to: layout.point(PlotPoint(x: 0, y: guideY)))
            guides.addLine(to: layout.point(PlotPoint(x: layout.format.widthMm, y: guideY)))
        }
        context.stroke(guides, with: .color(Color(hex: 0xC2478F)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
    }

    private func drawSelection(_ context: inout GraphicsContext, handles: StudioInteraction.Handles) {
        var frame = Path()
        frame.addLines(handles.corners)
        frame.closeSubpath()
        context.stroke(frame, with: .color(WS.accent), lineWidth: 1)

        var stem = Path()
        stem.move(to: handles.rotateStem)
        stem.addLine(to: handles.rotate)
        context.stroke(stem, with: .color(WS.accent), lineWidth: 1)

        for corner in handles.corners {
            let square = Path(CGRect(x: corner.x - 4.5, y: corner.y - 4.5, width: 9, height: 9))
            context.fill(square, with: .color(.white))
            context.stroke(square, with: .color(WS.accent), lineWidth: 1.5)
        }
        let knob = Path(ellipseIn: CGRect(x: handles.rotate.x - 6, y: handles.rotate.y - 6, width: 12, height: 12))
        context.fill(knob, with: .color(WS.accent))
        if let width = handles.width {
            let bar = Path(
                roundedRect: CGRect(x: width.x - 4, y: width.y - 9, width: 8, height: 18),
                cornerRadius: 4
            )
            context.fill(bar, with: .color(.white))
            context.stroke(bar, with: .color(WS.accent), lineWidth: 1.5)
        }
    }
}
