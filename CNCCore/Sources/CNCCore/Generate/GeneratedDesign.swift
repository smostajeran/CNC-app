import Foundation

public enum GenerateError: Error, Equatable, LocalizedError {
    /// The reply had no SVG in it.
    case noDrawing
    /// The SVG had nothing a pen can draw.
    case emptyDrawing

    public var errorDescription: String? {
        switch self {
        case .noDrawing:
            return "The reply had no drawing in it. Try again."
        case .emptyDrawing:
            return "The drawing came back with nothing a pen can draw. Try again, or word the idea differently."
        }
    }
}

/// A generated drawing as pen strokes on the sheet, sorted by pen.
public struct GeneratedDesign: Equatable, Sendable {
    /// The area the drawing was made for, in millimetres.
    public var widthMm: Double
    public var heightMm: Double
    /// One list of strokes for each pen of the request, in the request's order. Points
    /// are millimetres from the area's lower-left corner, Y up.
    public var layers: [[[PlotPoint]]]
    /// False when the reply stopped before the drawing was finished.
    public var isComplete: Bool

    public init(widthMm: Double, heightMm: Double, layers: [[[PlotPoint]]], isComplete: Bool = true) {
        self.widthMm = widthMm
        self.heightMm = heightMm
        self.layers = layers
        self.isComplete = isComplete
    }

    public var strokeCount: Int {
        layers.reduce(0) { $0 + $1.count }
    }

    public var pensUsed: Int {
        layers.filter { !$0.isEmpty }.count
    }

    public var drawnLengthMm: Double {
        layers.reduce(0) { total, strokes in
            total + strokes.reduce(0) { $0 + Self.length($1) }
        }
    }

    /// The whole drawing as one job, pausing for each pen after the first.
    /// `penLabels` name the pens in the request's order.
    public func plotJob(penLabels: [String]) -> PlotJob {
        var commands: [PlotCommand] = []
        var started = false
        for (index, strokes) in layers.enumerated() where !strokes.isEmpty {
            if started {
                commands.append(.penChange(index < penLabels.count ? penLabels[index] : "Pen \(index + 1)"))
            }
            started = true
            for stroke in strokes {
                guard let first = stroke.first else { continue }
                commands.append(.move(first))
                commands.append(contentsOf: stroke.dropFirst().map { .line($0) })
            }
        }
        return PlotJob(commands: commands)
    }

    /// One pen's strokes as artwork for a page element, with where its lower-left
    /// corner sits in the drawing area. Nil when the pen draws nothing.
    public func artwork(forPen index: Int) -> (artwork: PathArtwork, originMm: PlotPoint)? {
        guard layers.indices.contains(index), let artwork = PathArtwork(fitting: layers[index]) else { return nil }
        let points = layers[index].joined()
        guard let minX = points.map(\.x).min(), let minY = points.map(\.y).min() else { return nil }
        return (artwork, PlotPoint(x: minX, y: minY))
    }

    // MARK: - Reading a reply

    /// Reads the model's reply. `complete` is false when the reply was cut short, which
    /// leaves a drawing of the shapes that were finished.
    public static func parse(reply: String, request: GenerateRequest, complete: Bool = true) throws -> GeneratedDesign {
        guard let start = reply.range(of: "<svg", options: .caseInsensitive) else {
            throw GenerateError.noDrawing
        }
        let tail = reply[start.lowerBound...]
        let end = tail.range(of: "</svg>", options: [.caseInsensitive, .backwards])
        let art = SVGLineArt.read(String(end.map { tail[..<$0.upperBound] } ?? tail))

        let width = max(request.widthMm, 1)
        let height = max(request.heightMm, 1)
        let penCount = max(request.pens.count, 1)
        let view = art.viewBox ?? SVGToGCode.ViewBox(minX: 0, minY: 0, width: width, height: height)

        // The viewBox is laid onto the area without stretching, centred, and turned Y up.
        let scale = min(width / view.width, height / view.height)
        let insetX = (width - view.width * scale) / 2
        let insetY = (height - view.height * scale) / 2
        var strokes: [(pen: Int, points: [PlotPoint])] = []
        for stroke in art.strokes {
            let points = stroke.points.map {
                PlotPoint(
                    x: ($0.x - view.minX) * scale + insetX,
                    y: height - (($0.y - view.minY) * scale + insetY)
                )
            }
            guard points.count > 1, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
                  length(points) >= 0.01 else { continue }
            strokes.append((min(max(stroke.pen ?? 1, 1), penCount) - 1, points))
        }
        guard !strokes.isEmpty else { throw GenerateError.emptyDrawing }

        fit(&strokes, width: width, height: height)

        var layers = [[[PlotPoint]]](repeating: [], count: penCount)
        for stroke in strokes {
            layers[stroke.pen].append(stroke.points)
        }
        return GeneratedDesign(
            widthMm: width,
            heightMm: height,
            layers: layers,
            isComplete: complete && art.isClosed
        )
    }

    /// Brings a drawing that runs past the area back inside it, shrunk evenly if it is
    /// too big. A drawing already inside is left alone.
    private static func fit(_ strokes: inout [(pen: Int, points: [PlotPoint])], width: Double, height: Double) {
        let all = strokes.flatMap(\.points)
        guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(),
              let minY = all.map(\.y).min(), let maxY = all.map(\.y).max() else { return }
        let slack = 0.01
        guard minX < -slack || maxX > width + slack || minY < -slack || maxY > height + slack else { return }

        let spanX = maxX - minX
        let spanY = maxY - minY
        let shrink = min(1, spanX > width ? width / spanX : 1, spanY > height ? height / spanY : 1)
        let centreX = (minX + maxX) / 2
        let centreY = (minY + maxY) / 2
        func shift(_ low: Double, _ high: Double, _ limit: Double) -> Double {
            if low < 0 { return -low }
            if high > limit { return limit - high }
            return 0
        }
        let dx = shift(centreX - spanX * shrink / 2, centreX + spanX * shrink / 2, width)
        let dy = shift(centreY - spanY * shrink / 2, centreY + spanY * shrink / 2, height)
        for index in strokes.indices {
            strokes[index].points = strokes[index].points.map {
                PlotPoint(
                    x: centreX + ($0.x - centreX) * shrink + dx,
                    y: centreY + ($0.y - centreY) * shrink + dy
                )
            }
        }
    }

    private static func length(_ points: [PlotPoint]) -> Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }
}
