import Foundation

public extension PlotJob {
    /// Bounds of the pen-down strokes only. Travel and the park move home are left out,
    /// so a frame pass traces the drawing rather than the route to it.
    var drawBounds: PlotBounds? {
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        var last: PlotPoint?
        var any = false
        func include(_ p: PlotPoint) {
            minX = min(minX, p.x); minY = min(minY, p.y)
            maxX = max(maxX, p.x); maxY = max(maxY, p.y)
        }
        for command in commands {
            switch command {
            case .move(let p):
                last = p
            case .line(let p):
                if let start = last { include(start) }
                include(p)
                last = p
                any = true
            case .penChange:
                last = nil
            }
        }
        guard any else { return nil }
        return PlotBounds(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    /// Splits the path for a progress preview. The remainder starts where the first part ended.
    func split(atFraction fraction: Double) -> (done: PlotJob, remaining: PlotJob) {
        let clamped = min(max(fraction, 0), 1)
        let count = Int((Double(commands.count) * clamped).rounded(.down))
        guard count > 0 else { return (PlotJob(commands: []), self) }
        guard count < commands.count else { return (self, PlotJob(commands: [])) }
        let done = Array(commands[..<count])
        var rest = Array(commands[count...])
        if let last = done.reversed().lazy.compactMap({ command -> PlotPoint? in
            switch command {
            case .move(let p), .line(let p): return p
            case .penChange: return nil
            }
        }).first {
            rest.insert(.move(last), at: 0)
        }
        return (PlotJob(commands: done), PlotJob(commands: rest))
    }
}

public enum SheetEdge: String, Equatable, Sendable, CaseIterable {
    case left, right, bottom, top
}

/// Whether the drawing can be plotted where it is placed.
public enum ArtworkFit: Equatable, Sendable {
    case noArtwork
    case fits
    /// Part of the path crosses these edges of the paper.
    case outsideSheet([SheetEdge])
    /// The paper itself hangs off the bed at its current origin.
    case sheetOutsideBed

    /// Framing moves the carriage around the drawing, so it waits until the drawing fits.
    public var allowsFraming: Bool { self == .fits }
}

/// Places artwork on the paper. Positions here are relative to the paper origin
/// (the sheet's lower-left corner); where that corner sits on the bed is the page's
/// `bedOriginX`/`bedOriginY` and is never changed by these functions.
public enum ArtworkPlacement {
    /// Same slack the page composer allows before calling a path out of bounds.
    public static let toleranceMm = 0.5

    public static func fit(drawBounds: PlotBounds?, page: PageDocument, profile: MachineProfile) -> ArtworkFit {
        guard let bounds = drawBounds else { return .noArtwork }
        let sheet = page.pageBoundsOnBed
        if !page.format.fits(on: profile)
            || sheet.minX < -0.05 || sheet.minY < -0.05
            || sheet.maxX > profile.travelX + 0.05 || sheet.maxY > profile.travelY + 0.05 {
            return .sheetOutsideBed
        }
        var edges: [SheetEdge] = []
        if bounds.minX < sheet.minX - toleranceMm { edges.append(.left) }
        if bounds.maxX > sheet.maxX + toleranceMm { edges.append(.right) }
        if bounds.minY < sheet.minY - toleranceMm { edges.append(.bottom) }
        if bounds.maxY > sheet.maxY + toleranceMm { edges.append(.top) }
        return edges.isEmpty ? .fits : .outsideSheet(edges)
    }

    /// Every visible element placed in bed coordinates, without rejecting overflow,
    /// so the preview can show a drawing that does not fit yet.
    public static func placedJob(page: PageDocument, profile: MachineProfile) -> PlotJob? {
        let visibleLayers = page.layers.filter(\.visible).sorted { $0.order < $1.order }
        var commands: [PlotCommand] = []
        for layer in visibleLayers {
            let elements = page.elements
                .filter { $0.visible && $0.layerID == layer.id }
                .sorted { $0.zOrder < $1.zOrder }
            for element in elements {
                guard let local = try? PageComposer.plotJob(for: element, profile: profile) else { continue }
                commands.append(contentsOf: PageComposer.transform(local, element: element, page: page).commands)
            }
        }
        return commands.isEmpty ? nil : PlotJob(commands: commands)
    }

    /// Bounds of one element measured from the paper origin.
    public static func boundsOnSheet(of element: PageElement, profile: MachineProfile) -> PlotBounds? {
        guard let local = try? PageComposer.plotJob(for: element, profile: profile) else { return nil }
        var sheetOnly = PageDocument()
        sheetOnly.bedOriginX = 0
        sheetOnly.bedOriginY = 0
        let placed = PageComposer.transform(local, element: element, page: sheetOnly)
        return placed.drawBounds ?? (placed.commands.isEmpty ? nil : placed.bounds)
    }

    /// Moves the element so the lower-left of its drawing sits at `x`,`y` from the paper origin.
    public static func moving(
        _ element: PageElement,
        lowerLeftTo x: Double,
        _ y: Double,
        profile: MachineProfile
    ) -> PageElement {
        guard let bounds = boundsOnSheet(of: element, profile: profile) else { return element }
        var moved = element
        moved.xMm += x - bounds.minX
        moved.yMm += y - bounds.minY
        return moved
    }

    public static func centered(
        _ element: PageElement,
        on format: PageFormat,
        profile: MachineProfile
    ) -> PageElement {
        guard let bounds = boundsOnSheet(of: element, profile: profile) else { return element }
        return moving(
            element,
            lowerLeftTo: (format.widthMm - bounds.width) / 2,
            (format.heightMm - bounds.height) / 2,
            profile: profile
        )
    }

    /// Scales the element to fill the sheet inside `marginMm`, keeping its proportions, then centres it.
    public static func fitted(
        _ element: PageElement,
        to format: PageFormat,
        marginMm: Double,
        profile: MachineProfile
    ) -> PageElement {
        guard let bounds = boundsOnSheet(of: element, profile: profile),
              bounds.width > 0.001 || bounds.height > 0.001 else { return element }
        let availableWidth = max(format.widthMm - 2 * marginMm, 1)
        let availableHeight = max(format.heightMm - 2 * marginMm, 1)
        let factor = min(
            bounds.width > 0.001 ? availableWidth / bounds.width : .infinity,
            bounds.height > 0.001 ? availableHeight / bounds.height : .infinity
        )
        guard factor.isFinite, factor > 0 else { return element }
        var scaled = element
        scaled.scale = max(0.01, element.scale * factor)
        return centered(scaled, on: format, profile: profile)
    }
}
