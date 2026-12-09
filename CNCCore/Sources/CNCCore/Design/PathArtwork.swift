import Foundation

/// Line art stored as pen strokes: a library graphic, a freehand drawing or a traced picture.
///
/// Strokes are in millimetres from the lower-left corner of a box `widthMm` × `heightMm`,
/// with Y up. A page element that holds one draws it stretched to the element's own size.
public struct PathArtwork: Equatable, Sendable, Codable {
    public var widthMm: Double
    public var heightMm: Double
    /// One array per stroke: x0, y0, x1, y1, …
    public var strokes: [[Double]]
    /// A library graphic that is drawn again for the element's size rather than
    /// stretched, so a frame keeps even corners and a dashed line keeps even dashes.
    public var generator: String?

    public init(widthMm: Double, heightMm: Double, strokes: [[Double]], generator: String? = nil) {
        self.widthMm = max(widthMm, 0.01)
        self.heightMm = max(heightMm, 0.01)
        self.strokes = strokes
        self.generator = generator
    }

    /// Builds artwork from strokes in any coordinates, moved so their bounds start at 0, 0.
    /// Returns nil when there is nothing to draw.
    public init?(fitting polylines: [[PlotPoint]], generator: String? = nil) {
        let usable = polylines.filter { $0.count > 1 }
        guard let first = usable.first?.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for stroke in usable {
            for point in stroke {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
        }
        self.init(
            widthMm: maxX - minX,
            heightMm: maxY - minY,
            strokes: usable.map { stroke in
                var flat: [Double] = []
                flat.reserveCapacity(stroke.count * 2)
                for point in stroke {
                    flat.append(Self.rounded(point.x - minX))
                    flat.append(Self.rounded(point.y - minY))
                }
                return flat
            },
            generator: generator
        )
    }

    /// Hundredths of a millimetre: finer than a pen can draw, and short in a saved project.
    static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    public var pointCount: Int {
        strokes.reduce(0) { $0 + $1.count / 2 }
    }

    public var isEmpty: Bool {
        !strokes.contains { $0.count >= 4 }
    }

    /// The strokes as points, at the artwork's own size.
    public var polylines: [[PlotPoint]] {
        strokes.map { flat in
            stride(from: 0, to: flat.count - 1, by: 2).map { PlotPoint(x: flat[$0], y: flat[$0 + 1]) }
        }
    }

    /// The pen path for a box `width` × `height` millimetres.
    public func plotJob(widthMm width: Double, heightMm height: Double) -> PlotJob {
        if let generator, let graphic = DesignGraphics.graphic(id: generator), graphic.adaptive,
           abs(width - widthMm) > 0.005 || abs(height - heightMm) > 0.005 {
            return graphic.artwork(widthMm: width, heightMm: height).scaledJob(sx: 1, sy: 1)
        }
        return scaledJob(sx: width / widthMm, sy: height / heightMm)
    }

    private func scaledJob(sx: Double, sy: Double) -> PlotJob {
        var commands: [PlotCommand] = []
        commands.reserveCapacity(pointCount)
        for flat in strokes where flat.count >= 4 {
            commands.append(.move(PlotPoint(x: flat[0] * sx, y: flat[1] * sy)))
            var index = 2
            while index + 1 < flat.count {
                commands.append(.line(PlotPoint(x: flat[index] * sx, y: flat[index + 1] * sy)))
                index += 2
            }
        }
        return PlotJob(commands: commands)
    }
}

/// Reduces the points of a polyline without moving it by more than a tolerance.
public enum PolylineSimplifier {
    /// Ramer–Douglas–Peucker. Keeps the first and last points.
    public static func simplify(_ points: [PlotPoint], toleranceMm: Double) -> [PlotPoint] {
        guard points.count > 2, toleranceMm > 0 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack: [(Int, Int)] = [(0, points.count - 1)]
        while let (first, last) = stack.popLast() {
            guard last > first + 1 else { continue }
            let a = points[first]
            let b = points[last]
            var worst = 0.0
            var worstIndex = first
            for index in (first + 1)..<last {
                let distance = distanceFromSegment(points[index], a, b)
                if distance > worst {
                    worst = distance
                    worstIndex = index
                }
            }
            if worst > toleranceMm {
                keep[worstIndex] = true
                stack.append((first, worstIndex))
                stack.append((worstIndex, last))
            }
        }
        return zip(points, keep).compactMap { $1 ? $0 : nil }
    }

    /// Drops points closer than `spacingMm` to the one kept before them. For freehand input,
    /// where a slow finger reports many points in one place.
    public static func thin(_ points: [PlotPoint], spacingMm: Double) -> [PlotPoint] {
        guard points.count > 2, spacingMm > 0 else { return points }
        var result = [points[0]]
        for point in points.dropFirst().dropLast() {
            let last = result[result.count - 1]
            if hypot(point.x - last.x, point.y - last.y) >= spacingMm {
                result.append(point)
            }
        }
        result.append(points[points.count - 1])
        return result
    }

    /// One pass of corner cutting: rounds the steps left by tracing a pixel grid.
    public static func smooth(_ points: [PlotPoint], closed: Bool) -> [PlotPoint] {
        guard points.count > 2 else { return points }
        var result: [PlotPoint] = []
        result.reserveCapacity(points.count * 2)
        let count = points.count
        let segments = closed ? count : count - 1
        if !closed { result.append(points[0]) }
        for index in 0..<segments {
            let a = points[index]
            let b = points[(index + 1) % count]
            result.append(PlotPoint(x: a.x * 0.75 + b.x * 0.25, y: a.y * 0.75 + b.y * 0.25))
            result.append(PlotPoint(x: a.x * 0.25 + b.x * 0.75, y: a.y * 0.25 + b.y * 0.75))
        }
        if closed {
            if let first = result.first { result.append(first) }
        } else {
            result.append(points[count - 1])
        }
        return result
    }

    private static func distanceFromSegment(_ p: PlotPoint, _ a: PlotPoint, _ b: PlotPoint) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 1e-12 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared, 0), 1)
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}
