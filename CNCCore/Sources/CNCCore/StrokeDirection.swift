import Foundation

/// How a pen's strokes are directed when a page is turned into a job.
public enum StrokeDirectionMode: String, Equatable, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    /// Each stroke is drawn the way its artwork gives it.
    case any
    /// Each stroke starts from the same side. No stroke is split.
    case consistent
    /// As `consistent`, and a stroke that turns back is split there, so the nib never leads.
    case pullOnly

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .any: return "Any"
        case .consistent: return "Consistent"
        case .pullOnly: return "Pull only"
        }
    }

    public var detail: String {
        switch self {
        case .any:
            return "Strokes are drawn the way the artwork gives them."
        case .consistent:
            return "Every stroke starts from the same side, like a hand would draw it. No extra pen lifts."
        case .pullOnly:
            return "The nib is never pushed. Strokes that turn back are split there, which adds pen lifts."
        }
    }
}

/// Which way the pen is pulled across the bed, as the bed preview shows it.
public enum PullDirection: String, Equatable, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    case right, left, up, down

    public var id: String { rawValue }

    public var dx: Double {
        switch self {
        case .right: return 1
        case .left: return -1
        case .up, .down: return 0
        }
    }

    public var dy: Double {
        switch self {
        case .up: return 1
        case .down: return -1
        case .right, .left: return 0
        }
    }

    public var label: String {
        switch self {
        case .right: return "Right"
        case .left: return "Left"
        case .up: return "Up"
        case .down: return "Down"
        }
    }

    public var arrow: String {
        switch self {
        case .right: return "→"
        case .left: return "←"
        case .up: return "↑"
        case .down: return "↓"
        }
    }
}

/// Turns strokes round, and splits them where asked, so a pen is drawn the way it is pulled.
public enum StrokeDirector {
    /// A segment within this of square-on to the pull counts as sideways (about 10 degrees).
    static let sidewaysCosine = 0.17
    /// A turn-back shorter than this, measured along the pull, is a wobble and not worth a pen lift.
    static let wobbleMm = 0.5

    public static func direct(_ job: PlotJob, mode: StrokeDirectionMode, pull: PullDirection) -> PlotJob {
        guard mode != .any else { return job }
        var commands: [PlotCommand] = []
        var stroke: [PlotPoint] = []

        func flush() {
            defer { stroke = [] }
            guard stroke.count > 1 else { return }
            let path = PathSegment(points: stroke, isTravel: false)
            let pieces = mode == .pullOnly ? pullOnly(path, pull: pull) : [consistent(path, pull: pull)]
            for piece in pieces {
                guard let first = piece.points.first else { continue }
                commands.append(.move(first))
                commands.append(contentsOf: piece.points.dropFirst().map(PlotCommand.line))
            }
        }

        for command in job.commands {
            switch command {
            case .move(let point):
                flush()
                stroke = [point]
            case .line(let point):
                stroke.append(point)
            case .penChange:
                flush()
                commands.append(command)
            }
        }
        flush()
        return PlotJob(commands: commands)
    }

    /// The stroke, turned round if it ends further back along the pull than it starts.
    public static func consistent(_ path: PathSegment, pull: PullDirection) -> PathSegment {
        guard let start = path.start, let end = path.end else { return path }
        let along = (end.x - start.x) * pull.dx + (end.y - start.y) * pull.dy
        return along < -1e-6 ? path.reversed() : path
    }

    /// The stroke as pieces that are each drawn with the pull or sideways to it.
    public static func pullOnly(_ path: PathSegment, pull: PullDirection) -> [PathSegment] {
        let points = path.points
        guard points.count > 1 else { return [path] }

        // Each segment is with the pull (+1), against it (-1) or sideways (0).
        var along: [Double] = []
        var signs: [Int] = []
        for (a, b) in zip(points, points.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = hypot(dx, dy)
            let travel = dx * pull.dx + dy * pull.dy
            along.append(travel)
            if length <= 0 || abs(travel) / length <= sidewaysCosine {
                signs.append(0)
            } else {
                signs.append(travel > 0 ? 1 : -1)
            }
        }

        // A short turn-back is a wobble: treat it as sideways so it does not cost a pen lift.
        for run in runs(of: signs) where run.sign != 0 {
            let travel = run.segments.map { along[$0] }.reduce(0, +)
            if abs(travel) < wobbleMm {
                for index in run.segments { signs[index] = 0 }
            }
        }

        var groups = runs(of: signs)
        guard groups.count > 1 else {
            return [groups.first?.sign == -1 ? path.reversed() : path]
        }

        var pieces = groups.map { run -> [PlotPoint] in
            // Segment i joins point i to point i + 1, so a run of segments owns one more point.
            Array(points[run.segments.lowerBound...(run.segments.upperBound + 1)])
        }
        // A closed shape that starts mid-run: join its last piece to its first.
        if let first = points.first, let last = points.last,
           hypot(first.x - last.x, first.y - last.y) < 1e-6,
           groups.count > 2, groups[0].sign == groups[groups.count - 1].sign {
            pieces[0] = pieces[pieces.count - 1] + pieces[0].dropFirst()
            pieces.removeLast()
            groups.removeLast()
        }
        return zip(pieces, groups).map { piece, run in
            PathSegment(points: run.sign == -1 ? piece.reversed() : piece, isTravel: false)
        }
    }

    /// Consecutive segments going the same way, with sideways segments joined to the run they follow
    /// (or, at the start of a stroke, to the run they lead into).
    private static func runs(of signs: [Int]) -> [(sign: Int, segments: ClosedRange<Int>)] {
        var out: [(sign: Int, segments: ClosedRange<Int>)] = []
        var start = 0
        var current = 0
        for (index, sign) in signs.enumerated() {
            if sign != 0, current != 0, sign != current {
                out.append((current, start...(index - 1)))
                start = index
                current = sign
            } else if sign != 0 {
                current = sign
            }
        }
        if !signs.isEmpty { out.append((current, start...(signs.count - 1))) }
        return out
    }
}
