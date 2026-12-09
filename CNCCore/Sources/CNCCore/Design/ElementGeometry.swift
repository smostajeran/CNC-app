import Foundation

/// Where a page element sits on the paper, and how to move, turn and size it by hand.
///
/// All positions are in paper millimetres from the sheet's lower-left corner, Y up.
/// Nothing here touches where the sheet sits on the machine bed.
public enum ElementGeometry {
    /// The box an element draws in, in its own coordinates before scale and rotation.
    /// Text, shapes and graphics fill their width and height. An SVG, an ink sketch or
    /// G-code draws wherever its own coordinates say, so its box is measured from its paths.
    public static func localBox(of element: PageElement, profile: MachineProfile) -> PlotBounds? {
        switch element.kind {
        case .textBox, .shape, .paths:
            return PlotBounds(minX: 0, minY: 0, maxX: element.widthMm, maxY: element.heightMm)
        case .svg, .ink, .gcode, .text:
            guard let job = try? PageComposer.plotJob(for: element, profile: profile),
                  !job.commands.isEmpty else { return nil }
            return job.drawBounds ?? job.bounds
        }
    }

    /// A point in the element's own coordinates, as a point on the paper.
    public static func paperPoint(_ element: PageElement, localX: Double, localY: Double) -> PlotPoint {
        let origin = element.frameOriginPaper
        let x = origin.x + localX * element.scale
        let y = origin.y + localY * element.scale
        let radians = element.rotationDegrees * .pi / 180
        let dx = x - element.xMm
        let dy = y - element.yMm
        return PlotPoint(
            x: element.xMm + dx * cos(radians) - dy * sin(radians),
            y: element.yMm + dx * sin(radians) + dy * cos(radians)
        )
    }

    /// A point on the paper, in the element's own coordinates.
    public static func localPoint(_ element: PageElement, paperX: Double, paperY: Double) -> PlotPoint {
        let radians = -element.rotationDegrees * .pi / 180
        let dx = paperX - element.xMm
        let dy = paperY - element.yMm
        let x = element.xMm + dx * cos(radians) - dy * sin(radians)
        let y = element.yMm + dx * sin(radians) + dy * cos(radians)
        let origin = element.frameOriginPaper
        return PlotPoint(x: (x - origin.x) / element.scale, y: (y - origin.y) / element.scale)
    }

    /// The box's corners on the paper: lower-left, lower-right, upper-right, upper-left
    /// as the element sees them, so they turn with it.
    public static func corners(of element: PageElement, box: PlotBounds) -> [PlotPoint] {
        [
            paperPoint(element, localX: box.minX, localY: box.minY),
            paperPoint(element, localX: box.maxX, localY: box.minY),
            paperPoint(element, localX: box.maxX, localY: box.maxY),
            paperPoint(element, localX: box.minX, localY: box.maxY),
        ]
    }

    public static func center(of element: PageElement, box: PlotBounds) -> PlotPoint {
        paperPoint(element, localX: (box.minX + box.maxX) / 2, localY: (box.minY + box.maxY) / 2)
    }

    /// The upright rectangle on the paper that holds the turned box.
    public static func paperBounds(of element: PageElement, box: PlotBounds) -> PlotBounds {
        let points = corners(of: element, box: box)
        return PlotBounds(
            minX: points.map(\.x).min() ?? 0,
            minY: points.map(\.y).min() ?? 0,
            maxX: points.map(\.x).max() ?? 0,
            maxY: points.map(\.y).max() ?? 0
        )
    }

    /// Whether a point on the paper is inside the element's box, with `slopMm` to spare.
    public static func contains(
        _ element: PageElement,
        box: PlotBounds,
        paperX: Double,
        paperY: Double,
        slopMm: Double = 0
    ) -> Bool {
        let local = localPoint(element, paperX: paperX, paperY: paperY)
        let slop = slopMm / max(element.scale, 0.0001)
        return local.x >= box.minX - slop && local.x <= box.maxX + slop
            && local.y >= box.minY - slop && local.y <= box.maxY + slop
    }

    /// The element under a point. Of the boxes that hold the point the smallest wins, so
    /// a border around the whole sheet does not hide what is inside it; equal sizes go
    /// to the element drawn last.
    public static func hitTest(
        elements: [PageElement],
        boxes: [UUID: PlotBounds],
        paperX: Double,
        paperY: Double,
        slopMm: Double = 0
    ) -> UUID? {
        var best: (id: UUID, area: Double, z: Int)?
        for element in elements where element.visible {
            guard let box = boxes[element.id],
                  contains(element, box: box, paperX: paperX, paperY: paperY, slopMm: slopMm) else { continue }
            let area = box.width * box.height * element.scale * element.scale
            if let current = best {
                if area < current.area - 1e-9 || (abs(area - current.area) <= 1e-9 && element.zOrder >= current.z) {
                    best = (element.id, area, element.zOrder)
                }
            } else {
                best = (element.id, area, element.zOrder)
            }
        }
        return best?.id
    }

    public static func moved(_ element: PageElement, dx: Double, dy: Double) -> PageElement {
        var moved = element
        moved.xMm += dx
        moved.yMm += dy
        return moved
    }

    /// Moves the element so the centre of its box is at `x`, `y`.
    public static func centered(_ element: PageElement, box: PlotBounds, atX x: Double, y: Double) -> PageElement {
        let current = center(of: element, box: box)
        return moved(element, dx: x - current.x, dy: y - current.y)
    }

    /// Changes the scale and keeps the centre of the box where it is.
    public static func scaled(_ element: PageElement, box: PlotBounds, to scale: Double) -> PageElement {
        let before = center(of: element, box: box)
        var scaled = element
        scaled.scale = min(max(scale, 0.01), 100)
        let after = center(of: scaled, box: box)
        return moved(scaled, dx: before.x - after.x, dy: before.y - after.y)
    }

    /// Turns the element about the centre of its box.
    public static func rotated(_ element: PageElement, box: PlotBounds, to degrees: Double) -> PageElement {
        let before = center(of: element, box: box)
        var rotated = element
        rotated.rotationDegrees = normalizedDegrees(degrees)
        let after = center(of: rotated, box: box)
        return moved(rotated, dx: before.x - after.x, dy: before.y - after.y)
    }

    /// Changes the width and height of an element that fills its box (text, a shape or
    /// a graphic), keeping one point of the box where it is. `fixedX` and `fixedY` are
    /// fractions of the box: 0, 0.5 keeps the middle of the left edge in place.
    public static func resized(
        _ element: PageElement,
        widthMm: Double? = nil,
        heightMm: Double? = nil,
        fixedX: Double = 0.5,
        fixedY: Double = 0.5
    ) -> PageElement {
        let before = paperPoint(element, localX: element.widthMm * fixedX, localY: element.heightMm * fixedY)
        var resized = element
        if let widthMm { resized.widthMm = max(1, widthMm) }
        if let heightMm { resized.heightMm = max(1, heightMm) }
        let after = paperPoint(resized, localX: resized.widthMm * fixedX, localY: resized.heightMm * fixedY)
        return moved(resized, dx: before.x - after.x, dy: before.y - after.y)
    }

    /// The scale at which the element's box just fits inside the sheet's margins, or its
    /// current scale when it already fits.
    public static func scaleToFit(
        _ element: PageElement,
        box: PlotBounds,
        format: PageFormat,
        marginMm: Double
    ) -> Double {
        let bounds = paperBounds(of: element, box: box)
        let availableWidth = max(format.widthMm - 2 * marginMm, 1)
        let availableHeight = max(format.heightMm - 2 * marginMm, 1)
        let factor = min(
            bounds.width > 0.001 ? availableWidth / bounds.width : 1,
            bounds.height > 0.001 ? availableHeight / bounds.height : 1
        )
        return factor < 1 ? element.scale * factor : element.scale
    }

    /// Degrees in -180…180. A value within `snapWithin` of a multiple of 45° snaps to it.
    public static func normalizedDegrees(_ degrees: Double, snapWithin: Double = 0) -> Double {
        var value = degrees.truncatingRemainder(dividingBy: 360)
        if value > 180 { value -= 360 }
        if value <= -180 { value += 360 }
        if snapWithin > 0 {
            let nearest = (value / 45).rounded() * 45
            if abs(value - nearest) <= snapWithin { value = nearest }
        }
        return value == -180 ? 180 : value
    }
}
