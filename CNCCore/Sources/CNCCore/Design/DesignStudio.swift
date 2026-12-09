import Foundation

extension PlotJob {
    /// The pen-down strokes, one list of points per stroke.
    public var polylines: [[PlotPoint]] {
        var strokes: [[PlotPoint]] = []
        var current: [PlotPoint] = []
        for command in commands {
            switch command {
            case .move(let point):
                if current.count > 1 { strokes.append(current) }
                current = [point]
            case .line(let point):
                current.append(point)
            case .penChange:
                if current.count > 1 { strokes.append(current) }
                current = []
            }
        }
        if current.count > 1 { strokes.append(current) }
        return strokes
    }
}

/// What the design studio adds to a page and how it reshapes what is there. Everything
/// is in paper millimetres; nothing here knows where the sheet sits on the bed.
public enum DesignStudio {
    public enum TextPreset: String, CaseIterable, Sendable, Identifiable {
        case heading, line, handwriting

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .heading: return "Add a heading"
            case .line: return "Add a line of text"
            case .handwriting: return "Add handwriting"
            }
        }

        public var placeholder: String {
            switch self {
            case .heading: return "Your heading"
            case .line: return "Your text here"
            case .handwriting: return "With love"
            }
        }

        public var font: StrokeFont {
            switch self {
            case .heading: return StrokeFontLibrary.sansBold
            case .line: return StrokeFontLibrary.sans
            case .handwriting: return StrokeFontLibrary.resolve("EMS Casual Hand")
            }
        }

        /// Letter height as a share of the sheet's shorter side.
        var sizeShare: Double {
            switch self {
            case .heading: return 0.085
            case .line: return 0.045
            case .handwriting: return 0.06
            }
        }
    }

    public static let smallestLetterMm = 2.0
    public static let largestLetterMm = 80.0

    public static func nextZOrder(in page: PageDocument) -> Int {
        (page.elements.map(\.zOrder).max() ?? 0) + 1
    }

    // MARK: - Adding

    /// A text box in the middle of the sheet, as wide as its text needs.
    public static func textElement(
        _ preset: TextPreset,
        text: String? = nil,
        on page: PageDocument,
        layerID: UUID
    ) -> PageElement {
        let format = page.format
        let font = preset.font
        let shorter = min(format.widthMm, format.heightMm)
        let content = text ?? preset.placeholder
        let widest = max(format.widthMm - 12, 20)
        var size = (min(max(shorter * preset.sizeShare, 3), 16) * 2).rounded() / 2
        let padding = 1.0
        func lineWidth(_ size: Double) -> Double {
            content.components(separatedBy: "\n").map {
                SingleLineText.measureWidthMm(
                    $0, heightMm: size, letterSpacing: font.naturalLetterSpacingEm, font: font
                )
            }.max() ?? 0
        }
        if lineWidth(size) + 2 * padding > widest {
            size = max(smallestLetterMm, (size * (widest - 2 * padding) / lineWidth(size) * 10).rounded(.down) / 10)
        }
        var style = TextBoxStyle(fontSizeMm: size, heightMode: .automatic)
        style.fontName = font.id
        style.letterSpacingEm = font.naturalLetterSpacingEm
        style.alignment = .center
        style.lineSpacingMm = size * 0.45
        style.paragraphSpacingMm = size * 0.5
        style.paddingMm = padding
        // Room to type a little more before the box has to grow.
        let width = min(widest, max(lineWidth(size) + 2 * padding + size * 2, shorter * 0.5))
        var element = PageElement(
            name: content,
            kind: .textBox(text: content, style: style),
            xMm: format.widthMm / 2,
            yMm: format.heightMm / 2 + size,
            widthMm: width,
            heightMm: size * 2,
            anchor: .topCenter,
            layerID: layerID,
            zOrder: nextZOrder(in: page)
        )
        stagger(&element, on: page)
        return element
    }

    /// A library graphic sized for the sheet: a frame runs round its edge, a divider
    /// spans most of its width, and anything else lands in the middle at a modest size.
    public static func graphicElement(
        _ graphic: DesignGraphic,
        on page: PageDocument,
        layerID: UUID
    ) -> PageElement {
        let format = page.format
        let shorter = min(format.widthMm, format.heightMm)
        var width = graphic.defaultWidthMm
        var height = graphic.defaultHeightMm
        if graphic.adaptive {
            switch graphic.category {
            case .frames:
                let inset = min(max(shorter * 0.06, 4), 10)
                width = format.widthMm - 2 * inset
                height = format.heightMm - 2 * inset
            default:
                let target = min(format.widthMm * 0.6, max(width, 40))
                height *= min(1, target / width)
                width = target
            }
        } else {
            let factor = shorter * 0.4 / max(width, height)
            width *= factor
            height *= factor
        }
        var element = PageElement(
            name: graphic.name,
            kind: .paths(graphic.artwork(widthMm: width, heightMm: height)),
            xMm: format.widthMm / 2,
            yMm: format.heightMm / 2,
            widthMm: width,
            heightMm: height,
            lockAspect: !graphic.adaptive,
            anchor: .center,
            layerID: layerID,
            zOrder: nextZOrder(in: page)
        )
        if graphic.category != .frames { stagger(&element, on: page) }
        return element
    }

    /// Traced or imported line art, shrunk if needed to sit inside the sheet's margin.
    public static func artworkElement(
        _ artwork: PathArtwork,
        name: String,
        on page: PageDocument,
        layerID: UUID
    ) -> PageElement {
        let format = page.format
        let margin = min(page.editor.marginMm, min(format.widthMm, format.heightMm) / 4)
        let factor = min(
            1,
            (format.widthMm - 2 * margin) / artwork.widthMm,
            (format.heightMm - 2 * margin) / artwork.heightMm
        )
        var element = PageElement(
            name: name,
            kind: .paths(artwork),
            xMm: format.widthMm / 2,
            yMm: format.heightMm / 2,
            widthMm: artwork.widthMm * factor,
            heightMm: artwork.heightMm * factor,
            lockAspect: true,
            anchor: .center,
            layerID: layerID,
            zOrder: nextZOrder(in: page)
        )
        stagger(&element, on: page)
        return element
    }

    /// A freehand drawing from strokes given in paper millimetres. With `existing`, the
    /// new strokes join that drawing, wherever it has been moved or turned since.
    public static func drawingElement(
        adding strokes: [[PlotPoint]],
        to existing: PageElement? = nil,
        on page: PageDocument,
        layerID: UUID,
        profile: MachineProfile
    ) -> PageElement? {
        var all: [[PlotPoint]] = []
        if let existing {
            all = placedPolylines(of: existing, profile: profile)
        }
        all += strokes.filter { $0.count > 1 }
        guard let artwork = PathArtwork(fitting: all) else { return nil }
        let points = all.joined()
        let minX = points.map(\.x).min() ?? 0
        let minY = points.map(\.y).min() ?? 0
        return PageElement(
            id: existing?.id ?? UUID(),
            name: existing?.name ?? "Drawing",
            kind: .paths(artwork),
            xMm: PathArtwork.rounded(minX),
            yMm: PathArtwork.rounded(minY),
            widthMm: artwork.widthMm,
            heightMm: artwork.heightMm,
            lockAspect: true,
            anchor: .bottomLeft,
            layerID: existing?.layerID ?? layerID,
            zOrder: existing?.zOrder ?? nextZOrder(in: page)
        )
    }

    /// A finger or mouse stroke reduced to what the pen needs: points closer together
    /// than the pen is wide are dropped, and the line is smoothed once.
    public static func cleanedStroke(_ points: [PlotPoint]) -> [PlotPoint] {
        let thinned = PolylineSimplifier.thin(points, spacingMm: 0.4)
        guard thinned.count > 2 else { return thinned }
        let smooth = PolylineSimplifier.smooth(thinned, closed: false)
        return PolylineSimplifier.simplify(smooth, toleranceMm: 0.08)
    }

    /// The element's strokes where they fall on the paper.
    public static func placedPolylines(of element: PageElement, profile: MachineProfile) -> [[PlotPoint]] {
        guard let job = try? PageComposer.plotJob(for: element, profile: profile) else { return [] }
        return job.polylines.map { stroke in
            stroke.map { ElementGeometry.paperPoint(element, localX: $0.x, localY: $0.y) }
        }
    }

    // MARK: - Picking

    /// The element a tap at this point on the paper picks.
    ///
    /// Line art that covers most of the sheet, such as a border, is picked only on its
    /// lines. A tap on the empty paper inside it reaches what sits there, or nothing,
    /// instead of taking hold of the border.
    public static func pick(
        elements: [PageElement],
        boxes: [UUID: PlotBounds],
        paperX: Double,
        paperY: Double,
        slopMm: Double,
        format: PageFormat,
        profile: MachineProfile
    ) -> UUID? {
        var remaining = elements
        while let id = ElementGeometry.hitTest(
            elements: remaining, boxes: boxes, paperX: paperX, paperY: paperY, slopMm: slopMm
        ) {
            guard let element = remaining.first(where: { $0.id == id }), let box = boxes[id] else { return id }
            if !coversMostOfSheet(element, box: box, format: format) { return id }
            let reach = max(slopMm, 2)
            let lines = placedPolylines(of: element, profile: profile)
            if lines.contains(where: { distance(from: PlotPoint(x: paperX, y: paperY), to: $0) <= reach }) {
                return id
            }
            remaining.removeAll { $0.id == id }
        }
        return nil
    }

    static func coversMostOfSheet(_ element: PageElement, box: PlotBounds, format: PageFormat) -> Bool {
        switch element.kind {
        case .textBox, .text:
            return false
        case .shape, .paths, .svg, .ink, .gcode:
            let bounds = ElementGeometry.paperBounds(of: element, box: box)
            return bounds.width * bounds.height >= 0.5 * format.widthMm * format.heightMm
        }
    }

    /// The shortest distance from a point to a line made of straight pieces.
    static func distance(from point: PlotPoint, to line: [PlotPoint]) -> Double {
        guard var previous = line.first else { return .infinity }
        var best = hypot(point.x - previous.x, point.y - previous.y)
        for next in line.dropFirst() {
            let dx = next.x - previous.x
            let dy = next.y - previous.y
            let lengthSquared = dx * dx + dy * dy
            var t = 0.0
            if lengthSquared > 0 {
                t = min(max(((point.x - previous.x) * dx + (point.y - previous.y) * dy) / lengthSquared, 0), 1)
            }
            best = min(best, hypot(point.x - (previous.x + t * dx), point.y - (previous.y + t * dy)))
            previous = next
        }
        return best
    }

    /// Moves a new element off any element already sitting exactly where it would land.
    private static func stagger(_ element: inout PageElement, on page: PageDocument) {
        var tries = 0
        while tries < 12, page.elements.contains(where: {
            abs($0.xMm - element.xMm) < 0.5 && abs($0.yMm - element.yMm) < 0.5
        }) {
            element.xMm += 4
            element.yMm -= 6
            tries += 1
        }
    }

    // MARK: - Reshaping

    /// Whether dragging a corner changes the element's own size (text, shapes and line
    /// art, which stay sharp at any size) rather than its scale.
    public static func resizesNatively(_ element: PageElement) -> Bool {
        switch element.kind {
        case .textBox, .shape, .paths: return true
        case .svg, .ink, .gcode, .text: return false
        }
    }

    /// Whether the element's width can change on its own: text rewraps, and frames and
    /// dividers are redrawn for the new width.
    public static func hasFreeWidth(_ element: PageElement) -> Bool {
        switch element.kind {
        case .textBox, .shape: return true
        case .paths(let artwork):
            guard let id = artwork.generator else { return false }
            return DesignGraphics.graphic(id: id)?.adaptive ?? false
        case .svg, .ink, .gcode, .text: return false
        }
    }

    /// The element `factor` times as large about the centre of its box. Text gets
    /// larger letters, not stretched ones.
    public static func resized(_ element: PageElement, box: PlotBounds, by factor: Double) -> PageElement {
        guard factor.isFinite, factor > 0 else { return element }
        switch element.kind {
        case .textBox(let text, var style):
            let limited = min(
                max(factor, smallestLetterMm / style.fontSizeMm),
                largestLetterMm / style.fontSizeMm
            )
            style.fontSizeMm *= limited
            style.lineSpacingMm *= limited
            style.paragraphSpacingMm *= limited
            style.paddingMm *= limited
            var next = ElementGeometry.resized(
                element, widthMm: element.widthMm * limited, heightMm: element.heightMm * limited
            )
            next.kind = .textBox(text: text, style: style)
            return next
        case .shape, .paths:
            let limited = max(factor, 2 / max(min(element.widthMm, element.heightMm), 0.01))
            return ElementGeometry.resized(
                element, widthMm: element.widthMm * limited, heightMm: element.heightMm * limited
            )
        case .svg, .ink, .gcode, .text:
            return ElementGeometry.scaled(element, box: box, to: element.scale * factor)
        }
    }

    /// Text with a new letter height, keeping its box's width and centre.
    public static func settingLetterHeight(_ element: PageElement, to size: Double) -> PageElement {
        guard case .textBox(let text, var style) = element.kind else { return element }
        let next = min(max(size, smallestLetterMm), largestLetterMm)
        let factor = next / style.fontSizeMm
        style.fontSizeMm = next
        style.lineSpacingMm *= factor
        style.paragraphSpacingMm *= factor
        var changed = element
        changed.kind = .textBox(text: text, style: style)
        return changed
    }

    /// Text in another font. Each font has its own natural letter spacing.
    public static func settingFont(_ element: PageElement, to font: StrokeFont) -> PageElement {
        guard case .textBox(let text, var style) = element.kind else { return element }
        style.fontName = font.id
        style.letterSpacingEm = font.naturalLetterSpacingEm
        var changed = element
        changed.kind = .textBox(text: text, style: style)
        return changed
    }

    /// Widens a text box whose longest word no longer fits it, up to the width of the
    /// sheet, and after that makes the letters smaller. Text that does not fit its box
    /// cannot be plotted, so the studio never leaves it that way. Returns whether
    /// anything changed.
    @discardableResult
    public static func fitTextBoxes(in page: inout PageDocument) -> Bool {
        var changed = false
        for index in page.elements.indices {
            guard case .textBox(let text, var style) = page.elements[index].kind,
                  style.fontKind.isImplemented else { continue }
            let scale = max(page.elements[index].scale, 0.01)
            let widest = max((page.format.widthMm - 4) / scale, 10)
            for _ in 0..<4 {
                let element = page.elements[index]
                let layout = TextLayoutEngine.layout(
                    text: text, boxWidthMm: element.widthMm, boxHeightMm: element.heightMm, style: style
                )
                let inner = element.widthMm - 2 * style.paddingMm
                guard layout.contentWidthMm > inner + 0.05 else { break }
                let needed = layout.contentWidthMm + 2 * style.paddingMm + 0.2
                if needed <= widest {
                    page.elements[index] = ElementGeometry.resized(element, widthMm: needed)
                } else {
                    if element.widthMm < widest - 0.01 {
                        page.elements[index] = ElementGeometry.resized(element, widthMm: widest)
                    }
                    let room = widest - 2 * style.paddingMm
                    let smaller = (style.fontSizeMm * room / layout.contentWidthMm * 10).rounded(.down) / 10
                    guard smaller < style.fontSizeMm, style.fontSizeMm > smallestLetterMm else { break }
                    let next = max(smaller, smallestLetterMm)
                    let factor = next / style.fontSizeMm
                    style.fontSizeMm = next
                    style.lineSpacingMm *= factor
                    style.paragraphSpacingMm *= factor
                    page.elements[index].kind = .textBox(text: text, style: style)
                }
                changed = true
            }
        }
        if changed { page.applyTextBoxSizing() }
        return changed
    }

    /// Moves `start` by `dx`, `dy`, pulling the centre of its box onto the sheet's
    /// centre lines when it comes within `snapMm` of them. The returned guides are the
    /// centre lines it is held on.
    public static func moved(
        _ start: PageElement,
        box: PlotBounds,
        dx: Double,
        dy: Double,
        format: PageFormat,
        snapMm: Double
    ) -> (element: PageElement, guideX: Double?, guideY: Double?) {
        var moved = ElementGeometry.moved(start, dx: dx, dy: dy)
        let centre = ElementGeometry.center(of: moved, box: box)
        var guideX: Double?
        var guideY: Double?
        if snapMm > 0, abs(centre.x - format.widthMm / 2) <= snapMm {
            moved.xMm += format.widthMm / 2 - centre.x
            guideX = format.widthMm / 2
        }
        if snapMm > 0, abs(centre.y - format.heightMm / 2) <= snapMm {
            moved.yMm += format.heightMm / 2 - centre.y
            guideY = format.heightMm / 2
        }
        return (moved, guideX, guideY)
    }
}
