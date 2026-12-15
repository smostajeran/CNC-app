import Foundation

/// The steps of setting up a plotter, in the order they are done.
public enum SetupStep: Int, CaseIterable, Identifiable, Sendable {
    case power, direction, home, bedSize, pen, finish

    public var id: Int { rawValue }

    /// The short name on the step strip.
    public var name: String {
        switch self {
        case .power: return "Power"
        case .direction: return "Direction"
        case .home: return "Home"
        case .bedSize: return "Bed size"
        case .pen: return "Pen"
        case .finish: return "Finish"
        }
    }

    public var next: SetupStep? { SetupStep(rawValue: rawValue + 1) }
    public var previous: SetupStep? { SetupStep(rawValue: rawValue - 1) }
}

/// One of the two rails the pen travels along.
public enum SetupAxis: String, CaseIterable, Identifiable, Sendable {
    case x, y

    public var id: String { rawValue }

    /// The axis's bit in the plotter's direction and homing direction settings.
    public var bit: Int {
        switch self {
        case .x: return 0
        case .y: return 1
        }
    }

    /// How the rail is named to someone standing in front of the plotter.
    public var name: String {
        switch self {
        case .x: return "left–right"
        case .y: return "front–back"
        }
    }

    public var title: String {
        switch self {
        case .x: return "Left–right"
        case .y: return "Front–back"
        }
    }

    /// The rail this one is not.
    public var other: SetupAxis { self == .x ? .y : .x }
}

/// How far the check of one rail's direction has got.
public enum DirectionCheck: Equatable, Sendable {
    /// Nothing has moved yet.
    case untested
    /// The pen was moved; the answer is still to come.
    case moved
    /// The pen moved away from the switch, as it should.
    case confirmed
    /// The plotter turned the rail around. It is moved once more to make sure.
    case reversed
    /// The pen did not move at all.
    case stuck
}

/// What someone watching the pen answers after a test move.
public enum DirectionAnswer: Sendable {
    case awayFromSwitch, towardSwitch, didNotMove
    /// The pen moved along the other rail: the plotter's X and Y motors are the other way
    /// round from Penlift's (the Bachin 3C TA4 drives its long rail with Y).
    case otherRail
}

/// What the app knows about the plotter while it is being set up.
public struct SetupFacts: Equatable, Sendable {
    public var connected = false
    /// The user said the power light is on. The link alone cannot tell.
    public var powerConfirmed = false
    /// The plotter is locked after a fault or a stop (Alarm).
    public var locked = false
    /// A plot or frame pass owns the plotter.
    public var jobRunning = false
    /// Home was found since the plotter was switched on.
    public var homed = false
    /// An end switch reports that it is pressed.
    public var switchPressed = false
    /// Where the pen is, in millimetres from the home corner. Nil when that is not known.
    public var headX: Double?
    public var headY: Double?
    /// The bed size the plotter has saved.
    public var bedX: Double = 0
    public var bedY: Double = 0
    /// The plotter's own edge guard (soft limits) is on.
    public var guardOn = false
    /// The guard refused a pen lift on this plotter, so it has to stay off.
    public var guardStopsPen = false
    /// The plotter's scale, when it has been read: motor steps per millimetre.
    public var stepsPerMmX: Double?
    public var stepsPerMmY: Double?
    /// A setup was finished on this plotter before.
    public var completedBefore = false
    /// How the plotter is connected: "USB", "The network link".
    public var link = "USB"

    public init() {}

    /// The guard is the way this plotter needs it for drawing.
    public var guardSettled: Bool { guardStopsPen ? !guardOn : guardOn }
}

/// A guided homing failure, keeping command refusals distinct from switch alarms.
public enum SetupHomeFailure: Equatable, Sendable {
    case stopped
    case switchDidNotRelease
    case switchNotFound
    case hardLimit
    case other(String)

    public init(_ error: Error) {
        guard let error = error as? GRBLClientError else {
            self = .other(error.localizedDescription)
            return
        }
        switch error {
        case .interrupted:
            self = .stopped
        case let .alarm(command, reply) where command == "$H":
            switch GRBLCodes.number(in: reply) {
            case 1: self = .hardLimit
            case 6: self = .stopped
            case 8: self = .switchDidNotRelease
            case 9: self = .switchNotFound
            default: self = .other(error.localizedDescription)
            }
        default:
            self = .other(error.localizedDescription)
        }
    }

    public var message: String {
        switch self {
        case .stopped:
            return "Homing was stopped before it finished."
        case .switchDidNotRelease:
            return "A switch stayed active after the head backed away (ALARM:8). Check that the switch clicks and releases, then check the inputs here. If it stays active with the head clear, check the wiring and homing pull-off."
        case .switchNotFound:
            return "Homing did not find an end switch (ALARM:9). If the head moved toward the switch, check the switch input and wiring. If it moved away, choose that rail below."
        case .hardLimit:
            return "An end switch was hit (ALARM:1). Check the switch inputs before finding home again."
        case .other(let message):
            return message
        }
    }

    public var requiresSwitchCheck: Bool { self == .switchDidNotRelease || self == .hardLimit }
    public var canReverseDirection: Bool { self == .switchNotFound }
}

/// What has been done in the setup that is open now.
public struct SetupProgress: Equatable, Sendable {
    public var directionX = DirectionCheck.untested
    public var directionY = DirectionCheck.untested
    /// Why home was not found on the last try.
    public var homeProblem: SetupHomeFailure?
    /// The rail that was turned around after home went the wrong way.
    public var homeTurned: SetupAxis?
    /// Penlift started exchanging X and Y because a test move went along the other rail.
    public var railsExchanged = false
    /// The far corner is being measured.
    public var measuring = false
    /// The edge guard was on before measuring began, and goes back on if it is cancelled.
    public var guardWasOn = false
    public var bedSaved = false
    public var penSet = false
    /// The two test lines were drawn and wait to be measured.
    public var linesDrawn = false
    /// The scale was corrected from the measured lines.
    public var sizeCorrected = false

    public init() {}

    public func direction(_ axis: SetupAxis) -> DirectionCheck {
        axis == .x ? directionX : directionY
    }

    public mutating func setDirection(_ axis: SetupAxis, _ check: DirectionCheck) {
        switch axis {
        case .x: directionX = check
        case .y: directionY = check
        }
    }
}

/// The size read from where the pen stands when the far corner is measured.
public enum BedMeasurement: Equatable, Sendable {
    case ready(x: Double, y: Double)
    /// The pen is not far enough from home yet, or its position is not known.
    case notYet(String)
}

/// What to do with the lengths measured on the two test lines.
public enum RulerPlan: Equatable, Sendable {
    /// Both lines are the right length.
    case fine
    /// A number cannot be right, or something needed is missing.
    case unusable(String)
    /// New scale and bed size. A nil scale means that axis stays as it is.
    case correct(stepsX: Double?, stepsY: Double?, bedX: Double, bedY: Double)
}

/// One line of the setup summary.
public struct SetupSummaryRow: Equatable, Identifiable, Sendable {
    public var step: SetupStep
    public var value: String
    public var done: Bool

    public var id: Int { step.rawValue }
}

/// The rules and wording of the plotter setup: which step is done, what stops a step,
/// and what each one says. The views draw this; they decide nothing themselves.
public enum PlotterSetup {
    /// The distance of a direction test move, in millimetres.
    public static let testMove: Double = 10
    /// The length of each ruler test line, in millimetres.
    public static let rulerLine: Double = 100
    /// The smallest bed that can be saved, per axis.
    public static let smallestBed: Double = 50
    /// The largest bed a measurement is believed for.
    public static let largestBed: Double = 2000

    // MARK: Progress

    public static func isDone(_ step: SetupStep, _ facts: SetupFacts, _ progress: SetupProgress) -> Bool {
        switch step {
        case .power:
            return facts.connected && facts.powerConfirmed
        case .direction:
            return SetupAxis.allCases.allSatisfy { directionDone($0, facts, progress) }
        case .home:
            return facts.homed && !facts.locked && !facts.switchPressed && progress.homeProblem?.requiresSwitchCheck != true
        case .bedSize:
            guard !progress.measuring else { return false }
            return (progress.bedSaved || facts.completedBefore) && facts.guardSettled
        case .pen:
            return progress.penSet || facts.completedBefore
        case .finish:
            return facts.completedBefore
        }
    }

    private static func directionDone(_ axis: SetupAxis, _ facts: SetupFacts, _ progress: SetupProgress) -> Bool {
        switch progress.direction(axis) {
        case .confirmed: return true
        // A plotter that was set up before keeps its directions until one is tested again.
        case .untested: return facts.completedBefore
        case .moved, .reversed, .stuck: return false
        }
    }

    /// The step to open the setup at: the first one that still needs doing.
    public static func firstOpenStep(_ facts: SetupFacts, _ progress: SetupProgress) -> SetupStep {
        for step in SetupStep.allCases where step != .finish {
            if !isDone(step, facts, progress) { return step }
        }
        return .finish
    }

    /// Everything before Finish is done.
    public static func readyToFinish(_ facts: SetupFacts, _ progress: SetupProgress) -> Bool {
        SetupStep.allCases.filter { $0 != .finish }.allSatisfy { isDone($0, facts, progress) }
    }

    /// Why the controls of a step cannot be used right now. Nil when they can.
    public static func blocker(_ step: SetupStep, _ facts: SetupFacts, _ progress: SetupProgress) -> String? {
        guard facts.connected else {
            return "The plotter is not connected. Close this and connect it first."
        }
        if step == .power || step == .finish { return nil }
        guard facts.powerConfirmed else {
            return "Do the Power step first. Without power the motors do not move."
        }
        if facts.jobRunning {
            return "A plot is running. Wait until it has finished."
        }
        if (step == .home || step == .bedSize), facts.switchPressed || progress.homeProblem?.requiresSwitchCheck == true {
            return "Check the X and Y switch inputs in Home. Both must be clear before finding home or measuring the bed."
        }
        switch step {
        case .power, .finish, .home:
            return nil
        case .direction, .pen:
            return facts.locked ? "The plotter is locked. Unlock it to go on." : nil
        case .bedSize:
            if facts.locked { return "The plotter is locked. Go back to Home and find home again." }
            if !facts.homed { return "Find home first. The bed is measured from the home corner." }
            return nil
        }
    }

    // MARK: Direction

    /// What the answer makes of a rail's check, whether the plotter must turn the rail
    /// around, and whether Penlift must exchange X and Y. `.reversed` is set by the caller
    /// once the plotter confirms it. After an exchange both rails are tested again.
    public static func answer(_ answer: DirectionAnswer) -> (check: DirectionCheck, reverse: Bool, exchangeRails: Bool) {
        switch answer {
        case .awayFromSwitch: return (.confirmed, false, false)
        case .towardSwitch: return (.moved, true, false)
        case .didNotMove: return (.stuck, false, false)
        case .otherRail: return (.untested, false, true)
        }
    }

    public static func directionNote(_ check: DirectionCheck) -> String {
        switch check {
        case .untested:
            return "Not checked yet."
        case .moved:
            return "Which way did the pen go?"
        case .confirmed:
            return "Moves the right way."
        case .reversed:
            return "Penlift turned this rail around on the plotter. Move the pen once more to make sure."
        case .stuck:
            return "Check that the power supply is plugged in and switched on, and that the motor cables are pushed in all the way. Then move the pen again."
        }
    }

    // MARK: Bed size

    /// The bed size read from where the pen stands. Whole millimetres, rounded down: the
    /// part that is dropped keeps the pen off the very end of the rail.
    public static func measuredBed(_ facts: SetupFacts) -> BedMeasurement {
        guard let x = facts.headX, let y = facts.headY else {
            return .notYet("Waiting for the plotter to say where the pen is.")
        }
        if x < -1 || y < -1 {
            return .notYet("The pen is on the wrong side of home. Go back to Home and find home again.")
        }
        guard x >= smallestBed, y >= smallestBed else {
            return .notYet(String(
                format: "Move the pen farther from home. It is %.0f mm along left–right and %.0f mm along front–back; each needs at least %.0f mm.",
                max(0, x), max(0, y), smallestBed
            ))
        }
        guard x <= largestBed, y <= largestBed else {
            return .notYet("That is larger than any bed Penlift knows. Find home again, then measure once more.")
        }
        return .ready(x: x.rounded(.down), y: y.rounded(.down))
    }

    /// An arrow press while measuring, cut short so that the pen does not go back past
    /// the home corner, where the switches are. Nothing moves until the plotter has
    /// said where the pen is.
    public static func measuringMove(dx: Double, dy: Double, facts: SetupFacts) -> (dx: Double, dy: Double) {
        guard let x = facts.headX, let y = facts.headY else { return (0, 0) }
        func trimmed(_ delta: Double, from position: Double) -> Double {
            if delta < 0 { return -min(-delta, max(0, position)) }
            return min(delta, max(0, largestBed - position))
        }
        return (trimmed(dx, from: x), trimmed(dy, from: y))
    }

    public static func sizeText(_ x: Double, _ y: Double) -> String {
        String(format: "%.0f × %.0f mm", x, y)
    }

    /// What the plotter's own edge guard is doing, in one sentence.
    public static func guardText(_ facts: SetupFacts) -> String {
        if facts.guardStopsPen {
            return facts.guardOn
                ? "The plotter's edge guard is on, but on this plotter it also stops the pen from lifting. It has to be off to draw."
                : "The plotter's edge guard stays off, because on this plotter it also stops the pen from lifting. Penlift checks every drawing against the bed before sending it."
        }
        return facts.guardOn
            ? "The plotter's edge guard is on: it refuses any move past the bed."
            : "The plotter's edge guard is off. Save the bed size to turn it on."
    }

    // MARK: Ruler check

    /// Works out the correction from the measured lengths of the two test lines.
    ///
    /// A line that came out long means the plotter takes too many steps per millimetre.
    /// The bed was measured with the old scale, so its size changes by the same ratio.
    public static func rulerPlan(measuredX: Double, measuredY: Double, facts: SetupFacts) -> RulerPlan {
        let drawn = rulerLine
        for (measured, axis) in [(measuredX, SetupAxis.x), (measuredY, SetupAxis.y)] {
            guard measured > 0 else {
                return .unusable("Type the length of the \(axis.name) line in millimetres.")
            }
            guard measured >= drawn * 0.8, measured <= drawn * 1.25 else {
                return .unusable(String(
                    format: "%.1f mm is a long way from %.0f mm for the %@ line. Measure it again from end to end.",
                    measured, drawn, axis.name
                ))
            }
        }
        let offX = abs(measuredX - drawn) > 0.5
        let offY = abs(measuredY - drawn) > 0.5
        guard offX || offY else { return .fine }

        var stepsX: Double?
        var stepsY: Double?
        if offX {
            guard let current = facts.stepsPerMmX,
                  let corrected = MachineProfile.correctedStepsPerMm(
                      current: current, commandedMm: drawn, measuredMm: measuredX
                  )
            else {
                return .unusable("Penlift has not read the plotter's scale yet. Close this, reconnect, and try again.")
            }
            stepsX = corrected
        }
        if offY {
            guard let current = facts.stepsPerMmY,
                  let corrected = MachineProfile.correctedStepsPerMm(
                      current: current, commandedMm: drawn, measuredMm: measuredY
                  )
            else {
                return .unusable("Penlift has not read the plotter's scale yet. Close this, reconnect, and try again.")
            }
            stepsY = corrected
        }
        let bedX = offX ? (facts.bedX * measuredX / drawn).rounded(.down) : facts.bedX
        let bedY = offY ? (facts.bedY * measuredY / drawn).rounded(.down) : facts.bedY
        guard bedX >= smallestBed, bedY >= smallestBed else {
            return .unusable("The bed would come out too small. Measure the bed again first.")
        }
        return .correct(stepsX: stepsX, stepsY: stepsY, bedX: bedX, bedY: bedY)
    }

    /// The test lines start 10 mm from home and need room for their length.
    public static func rulerLinesFit(_ facts: SetupFacts) -> Bool {
        facts.bedX >= rulerLine + 20 && facts.bedY >= rulerLine + 20
    }

    // MARK: Wording

    public static func title(_ step: SetupStep) -> String {
        switch step {
        case .power: return "Is the plotter switched on?"
        case .direction: return "Which way does the pen move?"
        case .home: return "Find home"
        case .bedSize: return "How big is the bed?"
        case .pen: return "Set the pen"
        case .finish: return "Ready to draw"
        }
    }

    public static func lead(_ step: SetupStep, _ facts: SetupFacts, _ progress: SetupProgress) -> String {
        switch step {
        case .power:
            return "Plug in the plotter's power supply and switch it on. \(facts.link) alone does not run the motors, and Penlift cannot see the power from here."
        case .direction:
            let lead = "Each rail has a small switch at one end. Penlift moves the pen \(Int(testMove)) mm along one rail at a time; you say which way it went. If the pen is close to an end of a rail, push it gently toward the middle by hand first."
            return progress.railsExchanged
                ? lead + " Penlift has exchanged the two rails, because the pen moved along the other one: move each rail again."
                : lead
        case .home:
            return "The pen travels to the corner where the two switches are and stops there. That corner is home, and everything is measured from it. Keep your hands clear. Find home again each time the plotter has been switched off."
        case .bedSize:
            if progress.measuring {
                return "Use the arrows to move the pen to the corner opposite home, as far as it can go without touching the end of a rail. Stop a few millimetres short. While you measure, the plotter's own edge guard is off."
            }
            return "The plotter has \(sizeText(facts.bedX, facts.bedY)) saved as its bed. Keep that if it is right, or measure it: you move the pen to the far corner and Penlift reads the size. Either way the pen goes back home once."
        case .pen:
            return "Lower the pen. Loosen the pen holder, let the tip of the pen rest on the paper, and tighten it again. Then raise the pen: the tip should lift clear of the paper."
        case .finish:
            return readyToFinish(facts, progress)
                ? "The plotter is set up. Tap Done, then place your paper and draw."
                : "Some steps still need doing. Tap one to go back to it."
        }
    }

    /// The setup at a glance, for the summary and the last step.
    public static func summary(_ facts: SetupFacts, _ progress: SetupProgress) -> [SetupSummaryRow] {
        func row(_ step: SetupStep, _ yes: String, _ no: String) -> SetupSummaryRow {
            let done = isDone(step, facts, progress)
            return SetupSummaryRow(step: step, value: done ? yes : no, done: done)
        }
        let bed = sizeText(facts.bedX, facts.bedY)
        let guardNote = facts.guardStopsPen ? "edge guard off for the pen" : "edge guard on"
        return [
            row(.power, "On", "Not confirmed"),
            row(.direction, "Checked", "Not checked"),
            row(.home, "Found", "Not found since the plotter was switched on"),
            row(.bedSize, "\(bed), \(guardNote)", "\(bed), not saved yet"),
            row(.pen, "Set", "Not set"),
        ]
    }
}
