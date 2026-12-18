import Foundation

/// Where a plot that lost its link can be picked up again.
///
/// GRBL answers a line when it has queued it, not when it has drawn it, and it goes on to
/// run every line it received after the link dropped. So the plotter stops somewhere
/// between the last line it confirmed and the last line handed to the link, and the
/// exact line is not known. The plot is therefore picked up at the travel move that
/// begins the interrupted stroke: the pen is raised, the head goes back to where that
/// stroke starts, and the stroke is drawn again over itself.
///
/// The lines before that travel move are not sent again, so nothing in the rest of the
/// job may depend on them. A job in inches or with relative moves is refused, the travel
/// move must name both axes and run with the pen at its raised height, and the first
/// drawing move after it must carry its own feed rate.
public struct PlotResumePoint: Equatable, Sendable {
    /// The first line to send again.
    public let lineIndex: Int
    /// The plotter was waiting for a pen change; the line is that pause, not a travel move.
    public let isPause: Bool
    /// Lines the plotter had confirmed when the link dropped.
    public let confirmedLines: Int
    /// Pen changes finished before `lineIndex`. They are not asked for again.
    public let pausesBefore: Int
    /// The places the plotter may have come to rest, in work coordinates.
    public let stopCandidates: [SIMD2<Double>]

    public static func find(in parse: GCodeParseResult, confirmedLines: Int, sentLines: Int) -> PlotResumePoint? {
        guard !parse.usedRelative, !parse.usedInches, !parse.dependsOnStartPosition,
              !parse.hasCommandsAfterProgramEnd, let top = parse.highestCommandedZ,
              let lastLine = parse.segments.last?.lineIndex else { return nil }
        let confirmed = max(0, confirmedLines)
        let sent = max(confirmed, sentLines)
        let pauses = parse.segments.filter { $0.kind == .penChange }.map(\.lineIndex)

        func travel(_ segment: GCodeSegment) -> Bool {
            guard segment.kind == .rapid, abs(segment.z - top) < 0.001 else { return false }
            let words = segment.raw.uppercased()
            return words.contains("X") && words.contains("Y")
        }
        func point(at line: Int, isPause: Bool) -> PlotResumePoint? {
            // The feed rate set before this line is not sent again.
            if let draw = parse.segments.first(where: { $0.lineIndex >= line && $0.kind == .feed }),
               !draw.raw.uppercased().contains("F") {
                return nil
            }
            var candidates: [SIMD2<Double>] = []
            for received in confirmed...sent {
                guard let last = parse.segments.last(where: { $0.lineIndex < received }) else { continue }
                let position = SIMD2(last.x, last.y)
                if !candidates.contains(position) { candidates.append(position) }
            }
            return PlotResumePoint(
                lineIndex: line, isPause: isPause, confirmedLines: confirmed,
                pausesBefore: pauses.filter { $0 < line }.count, stopCandidates: candidates
            )
        }

        // A move of the pen lift alone, as before and after a pen is seated at a pen change.
        func liftOnly(_ segment: GCodeSegment) -> Bool {
            let words = segment.raw.uppercased()
            return segment.kind != .penChange && !words.contains("X") && !words.contains("Y")
        }
        // The plotter is waiting at a pen change, or was about to be sent one.
        if pauses.contains(confirmed) {
            guard let next = parse.segments.first(where: { $0.lineIndex > confirmed && !liftOnly($0) }),
                  travel(next) else { return nil }
            // A pen change that waits with the lift at the seating height got there by a
            // travel move to the sheet's margin: starting again from that move brings the
            // lift down again, so the pen can still be seated.
            let before = parse.segments.last { $0.lineIndex < confirmed && !liftOnly($0) }
            if let before, travel(before) {
                return point(at: before.lineIndex, isPause: true)
            }
            return point(at: confirmed, isPause: true)
        }
        for segment in parse.segments.reversed() where segment.lineIndex <= min(confirmed, lastLine) {
            // Going back past a finished pen change would draw with the wrong pen.
            if segment.kind == .penChange { return nil }
            if travel(segment) { return point(at: segment.lineIndex, isPause: false) }
        }
        return nil
    }

    /// Whether the plotter stands where the plot stopped. Nil while its report does not
    /// say enough to tell.
    ///
    /// GRBL leaves the work offset out of most status reports, and after the plotter is
    /// reached again the next one that carries it can be many seconds away. The offset
    /// the plot started with is kept in the plotter's own memory, so a report without
    /// one is read with that. An offset the report does carry always wins.
    ///
    /// A plotter at its own machine zero is taken to have been switched off: that is
    /// where one wakes, and where work zero is machine zero it is also where a job ends.
    public func stoodStill(at status: GRBLStatus, offsetAtStart: SIMD3<Double>?) -> Bool? {
        let offset: SIMD3<Double>?
        if status.sawWCO {
            offset = status.wco
        } else if status.sawMPos, status.sawWPos {
            offset = status.mpos - status.wpos
        } else {
            offset = offsetAtStart
        }
        let machine: SIMD3<Double>
        let work: SIMD3<Double>
        if status.sawMPos {
            guard let offset else { return nil }
            machine = status.mpos
            work = status.sawWPos ? status.wpos : status.mpos - offset
        } else if status.sawWPos {
            guard let offset else { return nil }
            work = status.wpos
            machine = status.wpos + offset
        } else {
            return nil
        }
        if abs(machine.x) < 0.001, abs(machine.y) < 0.001 { return false }
        return isStopPosition(x: work.x, y: work.y)
    }

    /// The plotter reports a place it could have stopped at. A plotter that restarted
    /// reports its own zero, and one that was jogged reports wherever it was left.
    public func isStopPosition(x: Double, y: Double, tolerance: Double = 0.05) -> Bool {
        stopCandidates.contains { abs($0.x - x) <= tolerance && abs($0.y - y) <= tolerance }
    }
}
