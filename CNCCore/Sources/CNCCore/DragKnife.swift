import Foundation

/// What is in the holder.
public enum PenTool: String, Equatable, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    /// Draws a line.
    case pen
    /// A swivel (drag) knife: the blade trails behind the holder's centre and turns to follow it.
    case knife

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .pen: return "Pen"
        case .knife: return "Knife"
        }
    }
}

/// Starting points for cutting a material. They set a knife up; every one is then tuned
/// with a test cut, as blades, holders and stock differ.
public enum KnifeMaterial: String, Equatable, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    case paper, card, vinyl, fabric, leather

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .paper: return "Paper"
        case .card: return "Card"
        case .vinyl: return "Vinyl"
        case .fabric: return "Fabric"
        case .leather: return "Leather"
        }
    }

    /// Cutting speed, mm/min.
    public var cutFeed: Double {
        switch self {
        case .paper: return 1_200
        case .card: return 800
        case .vinyl: return 1_000
        case .fabric: return 600
        case .leather: return 300
        }
    }

    public var passes: Int {
        switch self {
        case .paper, .vinyl: return 1
        case .card, .fabric: return 2
        case .leather: return 4
        }
    }

    /// How hard the holder is pressed down, `0...1`.
    public var pressure: Double {
        switch self {
        case .vinyl: return 0.30
        case .paper: return 0.35
        case .card: return 0.55
        case .fabric: return 0.60
        case .leather: return 0.80
        }
    }

    public var overcutMm: Double {
        switch self {
        case .paper, .vinyl: return 0.5
        case .card: return 1.0
        case .fabric, .leather: return 1.5
        }
    }

    /// What to know before cutting this material, if anything.
    public var advice: String? {
        switch self {
        case .paper, .card: return nil
        case .vinyl: return "Cuts the vinyl and leaves its backing whole. Lower the pressure if the backing is cut too."
        case .fabric: return "Iron it onto freezer paper or a stabiliser first, or the blade drags the weave."
        case .leather: return "Thin leather only. This plotter presses lightly, so it may need more passes or not cut through."
        }
    }
}

public struct KnifeSettings: Equatable, Sendable, Codable, Hashable {
    public static let defaultBladeOffsetMm = 0.25
    public static let maxBladeOffsetMm = 2.0
    public static let defaultOvercutMm = 1.0
    public static let maxOvercutMm = 5.0
    /// The blade offsets most holders are sold with: 45° and 60° blades.
    public static let commonBladeOffsetsMm: [Double] = [0.25, 0.3, 0.45, 0.5, 0.75]

    /// How far the blade's tip trails behind the centre of the holder, in millimetres.
    public var bladeOffsetMm: Double {
        didSet { bladeOffsetMm = Self.clamped(bladeOffsetMm, max: Self.maxBladeOffsetMm, fallback: Self.defaultBladeOffsetMm) }
    }
    /// How far a closed shape is cut past its start, so the piece comes free.
    public var overcutMm: Double {
        didSet { overcutMm = Self.clamped(overcutMm, max: Self.maxOvercutMm, fallback: Self.defaultOvercutMm) }
    }
    /// The material the knife was last set up for, if any.
    public var material: KnifeMaterial?

    public init(
        bladeOffsetMm: Double = KnifeSettings.defaultBladeOffsetMm,
        overcutMm: Double = KnifeSettings.defaultOvercutMm,
        material: KnifeMaterial? = nil
    ) {
        self.bladeOffsetMm = Self.clamped(bladeOffsetMm, max: Self.maxBladeOffsetMm, fallback: Self.defaultBladeOffsetMm)
        self.overcutMm = Self.clamped(overcutMm, max: Self.maxOvercutMm, fallback: Self.defaultOvercutMm)
        self.material = material
    }

    enum CodingKeys: String, CodingKey {
        case bladeOffsetMm, overcutMm, material
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            bladeOffsetMm: try c.decodeIfPresent(Double.self, forKey: .bladeOffsetMm) ?? Self.defaultBladeOffsetMm,
            overcutMm: try c.decodeIfPresent(Double.self, forKey: .overcutMm) ?? Self.defaultOvercutMm,
            // Read as text so a material from a newer version opens as none instead of failing.
            material: (try c.decodeIfPresent(String.self, forKey: .material)).flatMap(KnifeMaterial.init(rawValue:))
        )
    }

    private static func clamped(_ value: Double, max ceiling: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(Swift.max(value, 0), ceiling)
    }
}

/// Turns the lines to be cut into the path the holder must take for a drag knife.
///
/// The blade of a drag knife is not under the holder's centre: its tip trails a fraction of
/// a millimetre behind, and swivels to follow. If the holder simply traced the drawing,
/// every corner would be cut short and rounded. So the holder is kept one offset *ahead* of
/// the tip, and at each corner it swings round the corner point while the tip stays put.
public enum DragKnife {
    /// The way the blade faces: a unit vector from its tip to the holder's centre.
    public struct Heading: Equatable, Sendable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// Ends this close together make a closed shape.
    static let closedToleranceMm = 0.05
    /// A swing round a corner is taken in steps no larger than this.
    static let swingStepRadians = Double.pi / 12

    // MARK: A whole job

    /// The job as a knife must run it: inside shapes first, closed shapes cut past their
    /// start, every pass of a shape before the next shape, and the holder's path in place
    /// of the drawn one. A pause stays between the cuts it separated.
    public static func plan(_ job: PlotJob, settings: KnifeSettings, passes: Int) -> PlotJob {
        var commands: [PlotCommand] = []
        var heading: Heading?
        var group: [PathSegment] = []
        var stroke: [PlotPoint] = []

        func endStroke() {
            if stroke.count > 1 { group.append(PathSegment(points: stroke, isTravel: false)) }
            stroke = []
        }
        func cutGroup() {
            for path in cutOrder(group) {
                let cut = withOvercut(path, overcutMm: settings.overcutMm)
                for _ in 0..<max(1, passes) {
                    let tool = toolPath(for: cut, offsetMm: settings.bladeOffsetMm, heading: &heading)
                    guard let first = tool.points.first, tool.points.count > 1 else { continue }
                    commands.append(.move(first))
                    commands.append(contentsOf: tool.points.dropFirst().map(PlotCommand.line))
                }
            }
            group = []
        }

        for command in job.commands {
            switch command {
            case .move(let point):
                endStroke()
                stroke = [point]
            case .line(let point):
                stroke.append(point)
            case .penChange:
                endStroke()
                cutGroup()
                commands.append(command)
                // Hands have been at the holder: the blade may face anywhere now.
                heading = nil
            }
        }
        endStroke()
        cutGroup()
        return PlotJob(commands: commands)
    }

    // MARK: Order

    /// Whatever lies inside a closed shape is cut before that shape, so nothing is cut
    /// from a piece that has already come loose. Otherwise the order is kept.
    public static func cutOrder(_ paths: [PathSegment]) -> [PathSegment] {
        let closed: [(index: Int, box: PlotBounds, points: [PlotPoint])] = paths.enumerated().compactMap { index, path in
            guard isClosed(path) else { return nil }
            return (index, bounds(of: path.points), path.points)
        }
        guard !closed.isEmpty else { return paths }
        let depths: [Int] = paths.enumerated().map { index, path in
            guard let probe = path.points.first else { return 0 }
            return closed.reduce(0) { count, shape in
                guard shape.index != index,
                      probe.x >= shape.box.minX, probe.x <= shape.box.maxX,
                      probe.y >= shape.box.minY, probe.y <= shape.box.maxY,
                      contains(shape.points, probe)
                else { return count }
                return count + 1
            }
        }
        return paths.indices
            .sorted { depths[$0] != depths[$1] ? depths[$0] > depths[$1] : $0 < $1 }
            .map { paths[$0] }
    }

    static func isClosed(_ path: PathSegment) -> Bool {
        guard path.points.count >= 4, let first = path.points.first, let last = path.points.last else { return false }
        return hypot(first.x - last.x, first.y - last.y) <= closedToleranceMm
    }

    private static func bounds(of points: [PlotPoint]) -> PlotBounds {
        var box = PlotBounds(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
        for point in points {
            box.minX = min(box.minX, point.x)
            box.minY = min(box.minY, point.y)
            box.maxX = max(box.maxX, point.x)
            box.maxY = max(box.maxY, point.y)
        }
        return box
    }

    /// Even-odd test: is `probe` inside the polygon?
    private static func contains(_ polygon: [PlotPoint], _ probe: PlotPoint) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > probe.y) != (b.y > probe.y),
               probe.x < (b.x - a.x) * (probe.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    // MARK: Overcut

    /// A closed shape, continued along itself past its start by `overcutMm`.
    ///
    /// Where a cut starts, the blade is still settling; cutting on past the start goes
    /// over that stretch again, so the piece comes free. An open cut is left as it is.
    public static func withOvercut(_ path: PathSegment, overcutMm: Double) -> PathSegment {
        guard overcutMm > 0, isClosed(path) else { return path }
        var points = path.points
        var remaining = min(overcutMm, path.lengthMm)
        var index = 1
        while remaining > 1e-9, index < path.points.count {
            let a = path.points[index - 1], b = path.points[index]
            let length = hypot(b.x - a.x, b.y - a.y)
            if length <= remaining + 1e-9 {
                if length > 0 { points.append(b) }
                remaining -= length
            } else {
                let t = remaining / length
                points.append(PlotPoint(
                    x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t,
                    pressure: b.pressure, feedMmMin: b.feedMmMin
                ))
                remaining = 0
            }
            index += 1
        }
        return PathSegment(points: points, isTravel: path.isTravel)
    }

    // MARK: The holder's path

    /// Where the holder's centre must go for the blade's tip to cut `path`.
    ///
    /// - Parameter heading: the way the blade was left facing by the cut before, or nil
    ///   when that is not known. With a heading, the knife is lowered with its tip on the
    ///   start and swung to face the cut; without one it is assumed to face it already.
    ///   On return, the way the blade faces at the end of this cut.
    public static func toolPath(for path: PathSegment, offsetMm: Double, heading: inout Heading?) -> PathSegment {
        var points: [PlotPoint] = []
        for point in path.points {
            if let last = points.last, hypot(point.x - last.x, point.y - last.y) < 1e-9 { continue }
            points.append(point)
        }
        guard points.count > 1 else { return PathSegment(points: [], isTravel: false) }

        var facing = heading
        var centres: [PlotPoint] = []
        for index in 1..<points.count {
            let a = points[index - 1], b = points[index]
            let length = hypot(b.x - a.x, b.y - a.y)
            let along = Heading(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
            if offsetMm > 0 {
                if let from = facing {
                    swing(round: a, from: from, to: along, offsetMm: offsetMm, into: &centres)
                } else {
                    centres.append(shifted(a, along, by: offsetMm))
                }
                centres.append(shifted(b, along, by: offsetMm))
            }
            facing = along
        }
        heading = facing
        return offsetMm > 0 ? PathSegment(points: centres, isTravel: false) : path
    }

    private static func shifted(_ point: PlotPoint, _ heading: Heading, by offset: Double) -> PlotPoint {
        PlotPoint(
            x: point.x + heading.x * offset, y: point.y + heading.y * offset,
            pressure: point.pressure, feedMmMin: point.feedMmMin
        )
    }

    /// The holder turns about the blade's tip, which stays on `pivot`, the short way round.
    private static func swing(
        round pivot: PlotPoint, from: Heading, to: Heading, offsetMm: Double, into centres: inout [PlotPoint]
    ) {
        let start = atan2(from.y, from.x)
        var turn = atan2(to.y, to.x) - start
        while turn > .pi { turn -= 2 * .pi }
        while turn <= -.pi { turn += 2 * .pi }
        // The cut before ended on the first position of the swing.
        if centres.isEmpty { centres.append(shifted(pivot, from, by: offsetMm)) }
        guard abs(turn) > 1e-9 else { return }
        let steps = max(1, Int((abs(turn) / swingStepRadians).rounded(.up)))
        for step in 1...steps {
            // The last step lands exactly on the new heading.
            let facing = step == steps
                ? to
                : Heading(x: cos(start + turn * Double(step) / Double(steps)), y: sin(start + turn * Double(step) / Double(steps)))
            centres.append(shifted(pivot, facing, by: offsetMm))
        }
    }
}

extension PenPreset {
    /// Sets this tool up as a knife for a material: speed, passes, pressure and overcut.
    public mutating func useKnife(for material: KnifeMaterial) {
        if tool != .knife { name = "Knife" }
        tool = .knife
        knife.material = material
        knife.overcutMm = material.overcutMm
        drawFeed = material.cutFeed
        passes = material.passes
        pressure = material.pressure
        // A cut is one depth and one speed, in the order and direction the knife needs.
        handwritingMotion = false
        handwritingGeometryVariation = false
        strokeDirection = .any
    }

    /// Back to a pen, with a pen's speed and a single pass.
    public mutating func usePen() {
        guard tool != .pen else { return }
        let pen = PenPreset.ballpoint
        tool = .pen
        name = pen.name
        drawFeed = pen.drawFeed
        passes = pen.passes
        pressure = pen.pressure
        handwritingMotion = pen.handwritingMotion
    }
}

/// A small cut for setting a knife up before a real job.
public enum KnifeTestCut {
    public static let sideMm = 10.0

    /// A square with a triangle inside it.
    ///
    /// Cut well, the triangle drops out and the square lifts away with sharp corners.
    /// Rounded corners mean the blade offset is too small, hooked corners that it is too
    /// large, and a piece that hangs on means more pressure, passes or overcut.
    public static var artwork: PathArtwork {
        let s = sideMm
        return PathArtwork(
            widthMm: s, heightMm: s,
            strokes: [
                [0, 0, s, 0, s, s, 0, s, 0, 0],
                [s * 0.25, s * 0.25, s * 0.75, s * 0.25, s * 0.5, s * 0.75, s * 0.25, s * 0.25],
            ]
        )
    }
}
