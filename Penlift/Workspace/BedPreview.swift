import CNCCore
import SwiftUI

/// Everything the bed preview draws. All positions are bed millimetres.
struct BedPreviewContent {
    var bedWidth: Double
    var bedHeight: Double
    var sheet: SheetSummary
    var style: PreviewStyle = .path
    var path: PlotJob?
    var done: PlotJob?
    var remaining: PlotJob?
    /// The stroke an interrupted plot draws a second time when it goes on.
    var redraw: PlotJob?
    /// Pen-down bounds of the drawing: the frame pass traces this.
    var drawBounds: PlotBounds?
    var selection: PlotBounds?
    var outsideEdges: [SheetEdge] = []
    /// Live pen position, only while the plotter is reporting one.
    var head: PlotPoint?
    var headPaused = false
    var originTarget: PlotPoint?
    /// The pen for each part of `path`, in plotting order. Empty when pens are not known.
    var pens: [PenPreset] = []
    /// A printed form the plot is written on, shown as it lies on the bed.
    var form: PageForm?
    /// What a simulated pen has drawn on the sheet. Empty with a real plotter.
    var ink: [[PlotPoint]] = []
}

/// Top view of the bed with the sheet where it sits and the pen path on it.
struct BedPreview: View {
    let content: BedPreviewContent

    /// The drawing is laid out on a 508 × 350 reference and scaled to fit.
    static let reference = CGSize(width: 508, height: 350)
    private static let bedBox = CGRect(x: 36, y: 61, width: 442, height: 227)

    private static let steel = WS.steel
    private static let plotted = WS.accent
    static let redrawn = Color(hex: 0xC27A1A)
    /// Ink a simulated pen has laid.
    static let inked = WS.ink
    private static let remaining = Color(hex: 0xA6B4D7)
    private static let outside = WS.danger

    var body: some View {
        Canvas { context, size in
            var scaled = context
            let factor = size.width / Self.reference.width
            scaled.scaleBy(x: factor, y: factor)
            draw(in: &scaled)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: 0xEEF1F8)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        var parts = [
            String(format: "Top view of the %.0f by %.0f millimetre bed", content.bedWidth, content.bedHeight),
            "\(content.sheet.name) sheet at \(content.sheet.originLabel)",
        ]
        if !content.outsideEdges.isEmpty {
            parts.append("Artwork crosses the \(content.outsideEdges.map(\.rawValue).joined(separator: " and ")) edge")
        }
        return parts.joined(separator: ". ")
    }

    private struct Geometry {
        let bed: CGRect
        let scale: CGFloat

        func point(_ p: PlotPoint) -> CGPoint {
            CGPoint(x: bed.minX + CGFloat(p.x) * scale, y: bed.maxY - CGFloat(p.y) * scale)
        }

        func rect(_ b: PlotBounds) -> CGRect {
            CGRect(
                x: bed.minX + CGFloat(b.minX) * scale,
                y: bed.maxY - CGFloat(b.maxY) * scale,
                width: CGFloat(b.maxX - b.minX) * scale,
                height: CGFloat(b.maxY - b.minY) * scale
            )
        }
    }

    private var geometry: Geometry {
        let box = Self.bedBox
        let scale = min(box.width / CGFloat(max(content.bedWidth, 1)), box.height / CGFloat(max(content.bedHeight, 1)))
        let width = CGFloat(content.bedWidth) * scale
        let height = CGFloat(content.bedHeight) * scale
        return Geometry(
            bed: CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height),
            scale: scale
        )
    }

    private var sheetBounds: PlotBounds {
        PlotBounds(
            minX: content.sheet.originX,
            minY: content.sheet.originY,
            maxX: content.sheet.originX + content.sheet.widthMm,
            maxY: content.sheet.originY + content.sheet.heightMm
        )
    }

    private func draw(in context: inout GraphicsContext) {
        let g = geometry
        let sheet = g.rect(sheetBounds)

        drawBed(g, in: &context)
        drawSheet(sheet, in: &context)

        switch content.style {
        case .progress, .frozen:
            if let remaining = content.remaining {
                context.stroke(strokes(remaining, g), with: .color(Self.remaining), lineWidth: 1.5)
            }
            if let done = content.done {
                context.stroke(strokes(done, g), with: .color(Self.plotted), lineWidth: 1.6)
            }
            if let redraw = content.redraw {
                context.stroke(strokes(redraw, g), with: .color(Self.redrawn), lineWidth: 2)
            }
        case .outsideSheet:
            if let path = content.path {
                let lines = strokes(path, g)
                var inside = context
                inside.clip(to: Path(sheet))
                inside.stroke(lines, with: .color(Self.plotted), lineWidth: 1.5)

                var outside = context
                var mask = Path(CGRect(origin: .zero, size: Self.reference))
                mask.addRect(sheet)
                outside.clip(to: mask, style: FillStyle(eoFill: true))
                outside.stroke(lines, with: .color(Self.outside), lineWidth: 1.5)
            }
            drawOutsideMarkers(sheet, g, in: &context)
        case .originTarget:
            if let path = content.path {
                context.stroke(strokes(path, g), with: .color(Self.remaining), lineWidth: 1.5)
            }
        case .path, .selection, .frameRequired, .framed:
            if let path = content.path {
                let parts = path.partsByPen()
                if !content.pens.isEmpty, parts.count == content.pens.count {
                    // Before the plot, each pen's lines show in its ink, at its tip width.
                    for (part, pen) in zip(parts, content.pens) {
                        context.stroke(
                            strokes(part, g),
                            with: .color(Color(penHex: pen.colorHex)),
                            style: PenStroke.style(for: pen, scale: g.scale, hairline: 1)
                        )
                    }
                } else {
                    context.stroke(strokes(path, g), with: .color(Self.plotted), lineWidth: 1.5)
                }
            }
        }

        // What a simulated pen put on the sheet, over the plan it was drawn from.
        if !content.ink.isEmpty {
            var laid = Path()
            for stroke in content.ink {
                guard let first = stroke.first else { continue }
                laid.move(to: g.point(first))
                for point in stroke.dropFirst() { laid.addLine(to: g.point(point)) }
            }
            // On a plot's own screens the ink is the plotted part, in its colour.
            let plotting = content.style == .progress || content.style == .frozen
            context.stroke(
                laid,
                with: .color(plotting ? Self.plotted : Self.inked),
                style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
            )
        }

        if content.style == .frameRequired || content.style == .framed, let bounds = content.drawBounds {
            let color = content.style == .framed ? Color(hex: 0x426586) : Color(hex: 0x9B6E29)
            context.stroke(
                Path(g.rect(bounds).insetBy(dx: -3, dy: -3)),
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
            )
        }

        if content.style == .selection, let selection = content.selection {
            drawSelection(g.rect(selection), in: &context)
        }

        drawSheetLabels(sheet, g, in: &context)

        if content.style == .originTarget, let target = content.originTarget {
            drawOriginTarget(g.point(target), in: &context)
        }

        if content.style == .progress, let head = content.head {
            let center = g.point(head)
            let dot = CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)
            context.fill(Path(ellipseIn: dot.insetBy(dx: -1.5, dy: -1.5)), with: .color(.white))
            context.fill(
                Path(ellipseIn: dot),
                with: .color(content.headPaused ? Color(hex: 0xA15F13) : Self.plotted)
            )
        }
    }

    private func drawBed(_ g: Geometry, in context: inout GraphicsContext) {
        let bed = Path(roundedRect: g.bed, cornerRadius: 5)
        context.fill(bed, with: .color(Color(hex: 0xDDE3F0)))
        context.stroke(bed, with: .color(Color(hex: 0xBBC7DE)), lineWidth: 1)

        context.draw(
            Text(String(format: "%.0f mm bed", content.bedWidth))
                .font(WS.font(10, .medium))
                .foregroundColor(Self.steel),
            at: CGPoint(x: g.bed.midX, y: g.bed.minY - 30),
            anchor: .center
        )

        var ticks = Path()
        for index in 0...10 {
            let x = g.bed.minX + g.bed.width * CGFloat(index) / 10
            let length: CGFloat = index % 5 == 0 ? 9 : 5
            ticks.move(to: CGPoint(x: x, y: g.bed.minY - 13))
            ticks.addLine(to: CGPoint(x: x, y: g.bed.minY - 13 + length))
        }
        context.stroke(ticks, with: .color(Color(hex: 0x9DAFCE)), lineWidth: 1)
    }

    private func drawSheet(_ sheet: CGRect, in context: inout GraphicsContext) {
        let paper = Path(roundedRect: sheet, cornerRadius: 2)
        context.fill(paper, with: .color(.white))
        if let form = content.form, let picture = FormPicture.image(for: form.image), content.sheet.widthMm > 0 {
            // The form as it lies: a portrait one is turned, its top edge at the sheet's left.
            let scale = sheet.width / CGFloat(content.sheet.widthMm)
            let size = CGSize(width: CGFloat(form.widthMm) * scale, height: CGFloat(form.heightMm) * scale)
            var lying = context
            lying.clip(to: paper)
            lying.opacity = 0.6
            if form.turned {
                lying.translateBy(x: sheet.minX, y: sheet.maxY)
                lying.rotate(by: .radians(-.pi / 2))
                lying.draw(Image(decorative: picture, scale: 1), in: CGRect(origin: .zero, size: size))
            } else {
                lying.draw(
                    Image(decorative: picture, scale: 1),
                    in: CGRect(origin: CGPoint(x: sheet.minX, y: sheet.maxY - size.height), size: size)
                )
            }
        }

        var grid = Path()
        let columns = max(Int((content.sheet.widthMm / 25).rounded()), 1)
        let rows = max(Int((content.sheet.heightMm / 25).rounded()), 1)
        if columns > 1 {
            for index in 1..<columns {
                let x = sheet.minX + sheet.width * CGFloat(index) / CGFloat(columns)
                grid.move(to: CGPoint(x: x, y: sheet.minY))
                grid.addLine(to: CGPoint(x: x, y: sheet.maxY))
            }
        }
        if rows > 1 {
            for index in 1..<rows {
                let y = sheet.minY + sheet.height * CGFloat(index) / CGFloat(rows)
                grid.move(to: CGPoint(x: sheet.minX, y: y))
                grid.addLine(to: CGPoint(x: sheet.maxX, y: y))
            }
        }
        context.stroke(grid, with: .color(Color(hex: 0xEEF1F7)), lineWidth: 1)
        context.stroke(paper, with: .color(Color(hex: 0xA7B5D5)), lineWidth: 1)
    }

    private func drawSheetLabels(_ sheet: CGRect, _ g: Geometry, in context: inout GraphicsContext) {
        let origin = CGPoint(x: sheet.minX, y: sheet.maxY)
        context.fill(
            Path(ellipseIn: CGRect(x: origin.x - 3.5, y: origin.y - 3.5, width: 7, height: 7)),
            with: .color(WS.accent)
        )
        let baseline = max(sheet.maxY, g.bed.maxY) + 17
        context.draw(
            Text("Paper origin").font(WS.font(10, .medium)).foregroundColor(Self.steel),
            at: CGPoint(x: sheet.minX + 8, y: baseline),
            anchor: .leading
        )
        context.draw(
            Text("\(content.sheet.name) · \(content.sheet.sizeLabel)")
                .font(WS.font(10, .medium))
                .foregroundColor(Self.steel),
            at: CGPoint(x: max(sheet.maxX, sheet.minX + 240), y: baseline),
            anchor: .trailing
        )
    }

    private func drawOutsideMarkers(_ sheet: CGRect, _ g: Geometry, in context: inout GraphicsContext) {
        var edges = Path()
        for edge in content.outsideEdges {
            switch edge {
            case .left:
                edges.move(to: CGPoint(x: sheet.minX, y: sheet.minY))
                edges.addLine(to: CGPoint(x: sheet.minX, y: sheet.maxY))
            case .right:
                edges.move(to: CGPoint(x: sheet.maxX, y: sheet.minY))
                edges.addLine(to: CGPoint(x: sheet.maxX, y: sheet.maxY))
            case .top:
                edges.move(to: CGPoint(x: sheet.minX, y: sheet.minY))
                edges.addLine(to: CGPoint(x: sheet.maxX, y: sheet.minY))
            case .bottom:
                edges.move(to: CGPoint(x: sheet.minX, y: sheet.maxY))
                edges.addLine(to: CGPoint(x: sheet.maxX, y: sheet.maxY))
            }
        }
        context.stroke(edges, with: .color(Self.outside), lineWidth: 1.5)

        guard let edge = content.outsideEdges.first, let bounds = content.drawBounds else { return }
        let art = g.rect(bounds)
        let label = Text("Outside sheet")
            .font(WS.font(10, .semibold))
            .foregroundColor(Tone.danger.foreground)
        let limit = CGRect(origin: .zero, size: Self.reference).insetBy(dx: 42, dy: 14)
        var at: CGPoint
        switch edge {
        case .right: at = CGPoint(x: sheet.maxX + 30, y: art.minY - 9)
        case .left: at = CGPoint(x: sheet.minX - 30, y: art.minY - 9)
        case .top: at = CGPoint(x: art.midX, y: sheet.minY - 9)
        case .bottom: at = CGPoint(x: art.midX, y: sheet.maxY + 9)
        }
        at.x = min(max(at.x, limit.minX), limit.maxX)
        at.y = min(max(at.y, limit.minY), limit.maxY)
        context.draw(label, at: at, anchor: .center)
    }

    private func drawSelection(_ rect: CGRect, in context: inout GraphicsContext) {
        let box = rect.insetBy(dx: -4, dy: -4)
        context.stroke(Path(box), with: .color(WS.accent), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        for corner in [
            CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
            CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY),
        ] {
            let handle = Path(CGRect(x: corner.x - 3, y: corner.y - 3, width: 6, height: 6))
            context.fill(handle, with: .color(.white))
            context.stroke(handle, with: .color(WS.accent), lineWidth: 1)
        }
    }

    private func drawOriginTarget(_ center: CGPoint, in context: inout GraphicsContext) {
        var cross = Path()
        cross.move(to: CGPoint(x: center.x - 13, y: center.y))
        cross.addLine(to: CGPoint(x: center.x + 13, y: center.y))
        cross.move(to: CGPoint(x: center.x, y: center.y - 13))
        cross.addLine(to: CGPoint(x: center.x, y: center.y + 13))
        let ring = Path(ellipseIn: CGRect(x: center.x - 10, y: center.y - 10, width: 20, height: 20))
        context.fill(ring, with: .color(.white))
        context.stroke(ring, with: .color(WS.accent), lineWidth: 2)
        context.stroke(cross, with: .color(WS.accent), lineWidth: 1)
        context.draw(
            Text("Set origin here").font(WS.font(11, .semibold)).foregroundColor(WS.accent),
            at: CGPoint(x: center.x + 18, y: center.y - 20),
            anchor: .leading
        )
    }

    /// Pen-down strokes only: travel moves are not part of the drawing.
    private func strokes(_ job: PlotJob, _ g: Geometry) -> Path {
        var path = Path()
        var penAt: CGPoint?
        var open = false
        for command in job.commands {
            switch command {
            case .move(let p):
                penAt = g.point(p)
                open = false
            case .line(let p):
                let next = g.point(p)
                if !open {
                    path.move(to: penAt ?? next)
                    open = true
                }
                path.addLine(to: next)
                penAt = next
            case .penChange:
                open = false
            }
        }
        return path
    }
}

/// The plotter as seen from above, for the Connect stage.
struct DeviceOverview: View {
    var bedWidth: Double
    var bedHeight: Double
    /// Whether USB and motor power are both confirmed.
    var ready: Bool
    /// Live pen position in bed millimetres, when the plotter is reporting one.
    var head: PlotPoint?

    static let reference = CGSize(width: 508, height: 270)

    var body: some View {
        Canvas { context, size in
            var scaled = context
            let factor = size.width / Self.reference.width
            scaled.scaleBy(x: factor, y: factor)
            draw(in: &scaled)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: 0xF0F2F8)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: "TA-4 bed, %.0f by %.0f millimetres", bedWidth, bedHeight))
    }

    private func draw(in context: inout GraphicsContext) {
        let perimeter = CGRect(x: 62, y: 48, width: 384, height: 197)
        let bed = Path(roundedRect: perimeter, cornerRadius: 9)
        context.fill(bed, with: .color(Color(hex: 0xE2E6F1)))

        var grid = Path()
        for column in 0..<9 {
            let x = 100.4 + 38.4 * CGFloat(column)
            grid.move(to: CGPoint(x: x, y: perimeter.minY))
            grid.addLine(to: CGPoint(x: x, y: perimeter.maxY))
        }
        for row in 0..<4 {
            let y = 87.4 + 39.4 * CGFloat(row)
            grid.move(to: CGPoint(x: perimeter.minX, y: y))
            grid.addLine(to: CGPoint(x: perimeter.maxX, y: y))
        }
        context.stroke(grid, with: .color(Color(hex: 0xD5DBE9)), lineWidth: 1)
        context.stroke(bed, with: .color(Color(hex: 0xC2CADB)), lineWidth: 1)

        let rail = Color(hex: 0xA6B2CE)
        context.fill(Path(CGRect(x: 74, y: 56, width: 3, height: 181)), with: .color(rail))
        context.fill(Path(CGRect(x: 431, y: 56, width: 3, height: 181)), with: .color(rail))

        // Without a live position the carriage rests where the illustration puts it.
        var carriage = CGPoint(x: 159, y: 124)
        if let head {
            let fx = CGFloat(min(max(head.x / max(bedWidth, 1), 0), 1))
            let fy = CGFloat(min(max(head.y / max(bedHeight, 1), 0), 1))
            carriage = CGPoint(x: 92 + fx * (416 - 92), y: 225 - fy * (225 - 68))
        }
        context.fill(
            Path(roundedRect: CGRect(x: 69, y: carriage.y - 4.5, width: 370, height: 9), cornerRadius: 2),
            with: .color(Color(hex: 0x9DAAC8))
        )
        context.fill(
            Path(roundedRect: CGRect(x: carriage.x - 12, y: carriage.y - 12, width: 24, height: 24), cornerRadius: 5),
            with: .color(ready ? WS.accent : Color(hex: 0x7D88A4))
        )
        context.fill(
            Path(ellipseIn: CGRect(x: carriage.x - 3, y: carriage.y - 3, width: 6, height: 6)),
            with: .color(.white)
        )

        context.draw(
            Text(String(format: "%.0f mm", bedWidth)).font(WS.font(11, .semibold)).foregroundColor(WS.steel),
            at: CGPoint(x: perimeter.midX, y: 26),
            anchor: .center
        )
        var turned = context
        turned.translateBy(x: 30, y: perimeter.midY)
        turned.rotate(by: .degrees(-90))
        turned.draw(
            Text(String(format: "%.0f mm", bedHeight)).font(WS.font(11, .semibold)).foregroundColor(WS.steel),
            at: .zero,
            anchor: .center
        )
    }
}
