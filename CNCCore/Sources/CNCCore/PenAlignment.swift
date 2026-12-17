import Foundation

/// Where on the sheet a pen is seated, and where its test marks go.
///
/// The lift lowers a pen by a fixed distance. A pen fitted while the lift is raised sits
/// wherever the hand left it, and is then driven into the paper by that distance. So the
/// pen is fitted with the lift already down at the seating height: over a corner of the
/// sheet, the clamp is loosened, the tip rests on the paper, and the clamp is tightened.
/// A resting tip leaves a dot, and the test marks are short lines, so both go in the
/// margin, in the corner nearest home that the drawing leaves free.
public struct PenSeatSpot: Equatable, Sendable {
    public static let insetMm = 6.0
    public static let tickLengthMm = 5.0
    public static let tickPitchMm = 2.0
    public static let maxTicks = 6
    /// Kept clear between a test mark and the drawing.
    public static let clearanceMm = 2.0

    /// Where the pen is held for seating; the first test mark starts here.
    public let x: Double
    public let y: Double
    /// A test mark runs this far along X, signed, toward the middle of the sheet.
    public let tickDX: Double
    /// Each further mark is this far along Y from the one before, signed.
    public let tickDY: Double
    /// Marks that fit clear of the drawing. None when the drawing fills the sheet: the
    /// pen is still seated here, without a test mark.
    public let ticks: Int

    public static func choose(paper: PlotBounds, artwork: PlotBounds?) -> PenSeatSpot {
        let inset = min(insetMm, paper.width / 2, paper.height / 2)
        let roomX = paper.width - 2 * inset
        let roomY = paper.height - 2 * inset
        let fitting = roomX >= tickLengthMm
            ? min(maxTicks, Int((roomY / tickPitchMm).rounded(.down)) + 1)
            : 0
        struct Corner {
            var x: Double, y: Double, dx: Double, dy: Double
            // Work zero is the home corner, where the head rests between jobs.
            var fromHome: Double { x * x + y * y }
        }
        var corners = [
            Corner(x: paper.minX + inset, y: paper.minY + inset, dx: 1, dy: 1),
            Corner(x: paper.maxX - inset, y: paper.minY + inset, dx: -1, dy: 1),
            Corner(x: paper.minX + inset, y: paper.maxY - inset, dx: 1, dy: -1),
            Corner(x: paper.maxX - inset, y: paper.maxY - inset, dx: -1, dy: -1),
        ]
        corners.sort { $0.fromHome < $1.fromHome }

        func spot(_ c: Corner, ticks: Int) -> PenSeatSpot {
            PenSeatSpot(x: c.x, y: c.y, tickDX: c.dx * tickLengthMm, tickDY: c.dy * tickPitchMm, ticks: ticks)
        }
        func free(_ c: Corner) -> Bool {
            guard let artwork else { return true }
            let farX = c.x + c.dx * tickLengthMm
            let farY = c.y + c.dy * tickPitchMm * Double(max(fitting - 1, 0))
            let minX = min(c.x, farX) - clearanceMm
            let maxX = max(c.x, farX) + clearanceMm
            let minY = min(c.y, farY) - clearanceMm
            let maxY = max(c.y, farY) + clearanceMm
            return maxX < artwork.minX || minX > artwork.maxX || maxY < artwork.minY || minY > artwork.maxY
        }
        if fitting > 0, let corner = corners.first(where: free) {
            return spot(corner, ticks: fitting)
        }
        return spot(corners[0], ticks: 0)
    }

    /// The ends of test mark `index`, counted from zero.
    public func tick(_ index: Int) -> (from: SIMD2<Double>, to: SIMD2<Double>) {
        let ty = y + tickDY * Double(index)
        return (SIMD2(x, ty), SIMD2(x + tickDX, ty))
    }
}

/// Seating one pen, from "not seated" to "seated", as the person at the plotter sees it.
///
/// The app moves the plotter between the steps; this only keeps the order, the nudge to
/// the drawing height, and how many test marks were drawn.
public struct PenSeating: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// The pen in the clamp has not been seated for this job.
        case needed
        /// The head is going to the margin and the lift is coming down.
        case lowering
        /// The lift holds at the seating height, waiting for the pen to be seated.
        case holding
        /// A test mark is being drawn.
        case marking
        /// A test mark is on the sheet, waiting to be judged.
        case judging
        case seated

        /// True while the lift is down or moving for the seating.
        public var isActive: Bool {
            switch self {
            case .lowering, .holding, .marking, .judging: return true
            case .needed, .seated: return false
            }
        }
    }

    public enum Verdict: Equatable, Sendable {
        case good, tooFaint, tooHeavy
    }

    public static let trimStepMm = 0.1

    public private(set) var phase: Phase = .needed
    /// The nudge to this pen's drawing height, in millimetres; negative is lower.
    public private(set) var trimMm = 0.0
    public private(set) var ticksDrawn = 0
    /// Why the pen is being seated a second time, when it is.
    public private(set) var note: String?

    public init() {}

    /// True while the lift is down or moving for the seating: nothing else may move the plotter.
    public var isActive: Bool { phase.isActive }

    /// Starts over: the head goes to the margin and the lift comes down.
    public mutating func begin() {
        phase = .lowering
        trimMm = 0
        ticksDrawn = 0
        note = nil
    }

    public mutating func lowered() {
        if phase == .lowering { phase = .holding }
    }

    /// The pen was seated. Returns true when a test mark is to be drawn next.
    public mutating func confirmSeated(ticksAvailable: Int) -> Bool {
        guard phase == .holding else { return false }
        if ticksDrawn < ticksAvailable {
            phase = .marking
            return true
        }
        phase = .seated
        return false
    }

    public mutating func marked() {
        guard phase == .marking else { return }
        ticksDrawn += 1
        phase = .judging
    }

    /// The test mark was judged. `canLower` and `canRaise` say whether the drawing height
    /// has a step left in that direction. Afterwards the phase is `.seated`, `.marking`
    /// (draw another mark at the new height) or `.lowering` (seat the pen again).
    public mutating func judge(_ verdict: Verdict, canLower: Bool, canRaise: Bool, ticksAvailable: Int) {
        guard phase == .judging else { return }
        switch verdict {
        case .good:
            phase = .seated
            note = nil
        case .tooFaint:
            nudge(-Self.trimStepMm, allowed: canLower, ticksAvailable: ticksAvailable,
                  otherwise: "The pen is as low as it goes. Seat it again so its tip rests on the paper.")
        case .tooHeavy:
            nudge(Self.trimStepMm, allowed: canRaise, ticksAvailable: ticksAvailable,
                  otherwise: "The pen is as high as it goes. Seat it again, resting lightly on the paper.")
        }
    }

    private mutating func nudge(_ step: Double, allowed: Bool, ticksAvailable: Int, otherwise: String) {
        guard allowed else {
            begin()
            note = otherwise
            return
        }
        guard ticksDrawn < ticksAvailable else {
            begin()
            note = "There is no room for another test mark. Seat the pen again."
            return
        }
        trimMm = ((trimMm + step) * 10).rounded() / 10
        phase = .marking
    }

    /// The pen was seated earlier and has not been touched.
    public mutating func skip() {
        guard !isActive else { return }
        phase = .seated
        note = nil
    }

    /// A different pen is in the clamp, or the plotter was disconnected.
    public mutating func reset() {
        self = PenSeating()
    }

    /// The pen that was loaded at a pen-change pause was seated there.
    public mutating func seatedAtPenChange() {
        phase = .seated
        trimMm = 0
        ticksDrawn = 0
        note = nil
    }
}

/// The heights and the place for seating one pen: where the lift holds while the pen is
/// fitted, and where its test marks are drawn.
public struct PenSeatPlan: Equatable, Sendable {
    public let spot: PenSeatSpot
    /// The lift holds here while the pen is seated.
    public let seatZ: Double
    /// Test marks that may be drawn. None for a knife, which would cut the material.
    public let ticks: Int
    private let baseDrawZ: Double
    private let floorZ: Double
    private let adjustable: Bool

    /// A pen layer of a page: seated at the touch height, drawing a little below it.
    ///
    /// `jobLowestZ` is the lowest height this pen's strokes go to in the job as composed
    /// without a trim. A stroke's height follows its pressure, so that can differ a little
    /// from the pen's own setting; the test mark is drawn there, at the heaviest contact
    /// the job will make.
    public static func forPen(
        _ pen: PenPreset,
        profile: MachineProfile,
        paper: PlotBounds,
        artwork: PlotBounds?,
        jobLowestZ: Double? = nil
    ) -> PenSeatPlan {
        var heights = profile
        heights.penHeightTrimMm = 0
        if let down = pen.penDownZ { heights.penDownZ = down }
        if let up = pen.penUpZ { heights.penUpZ = up }
        let spot = PenSeatSpot.choose(paper: paper, artwork: artwork)
        return PenSeatPlan(
            spot: spot,
            seatZ: heights.penSeatZ,
            ticks: pen.tool == .knife ? 0 : spot.ticks,
            baseDrawZ: min(max(jobLowestZ ?? heights.z(forPressure: pen.pressure), heights.penDownZ), heights.penSeatZ),
            floorZ: heights.penDownZ,
            adjustable: true
        )
    }

    /// A G-code file sets its own heights: the pen is seated at the lowest one it names,
    /// which is where it draws, and that height cannot be nudged.
    public static func forFile(lowestZ: Double?, profile: MachineProfile, paper: PlotBounds, artwork: PlotBounds?) -> PenSeatPlan {
        let spot = PenSeatSpot.choose(paper: paper, artwork: artwork)
        let z = lowestZ ?? profile.penSeatZ
        return PenSeatPlan(
            spot: spot, seatZ: z, ticks: lowestZ == nil ? 0 : spot.ticks,
            baseDrawZ: z, floorZ: z, adjustable: false
        )
    }

    /// The height a test mark is drawn at, which is the height the job draws at.
    public func drawZ(trim: Double) -> Double {
        guard adjustable else { return baseDrawZ }
        let limited = min(max(trim, MachineProfile.penTrimRange.lowerBound), MachineProfile.penTrimRange.upperBound)
        return min(max(baseDrawZ + limited, floorZ), seatZ + MachineProfile.penTrimRange.upperBound)
    }

    public func canLower(trim: Double) -> Bool {
        let next = trim - PenSeating.trimStepMm
        return adjustable && next >= MachineProfile.penTrimRange.lowerBound - 1e-6 && baseDrawZ + next >= floorZ - 1e-6
    }

    public func canRaise(trim: Double) -> Bool {
        adjustable && trim + PenSeating.trimStepMm <= MachineProfile.penTrimRange.upperBound + 1e-6
    }
}
