import Foundation

/// Default and live settings for a Bachin T-A4 style pen plotter.
public struct MachineProfile: Equatable, Sendable, Codable {
    public var name: String
    public var baudRate: Int
    public var travelX: Double
    public var travelY: Double
    public var travelZ: Double
    public var penUpZ: Double
    public var penDownZ: Double
    /// Z at no pressure: the height the pen is seated at, its tip resting on the paper.
    /// Always `penSeatZ`; kept as a field because saved profiles carry it.
    public var pressureMinZ: Double
    /// Z at full pressure: `penDownZ`, the lowest height a pen draws at.
    public var pressureMaxZ: Double
    public var jogFeed: Double
    public var drawFeed: Double
    public var invertX: Bool
    public var invertY: Bool
    public var invertZ: Bool
    public var stepsPerMmX: Double?
    public var stepsPerMmY: Double?
    public var stepsPerMmZ: Double?
    public var buildInfo: String?
    public var penHeadType: PenHeadType
    /// Servo head: raised angle (degrees). Ignored for motor heads.
    public var penUpAngle: Double
    /// Servo head: writing angle (degrees). Ignored for motor heads.
    public var penDownAngle: Double
    /// Soft limits enabled on controller (`$20`).
    public var softLimitsEnabled: Bool
    /// Hard limits enabled on controller (`$21`).
    public var hardLimitsEnabled: Bool
    /// Homing cycle enabled on controller (`$22`).
    public var homingEnabled: Bool
    /// GRBL `$23` homing direction invert mask (bit0=X, bit1=Y, bit2=Z).
    /// Independent of `$3` jog/motion invert — wrong `$23` sends `$H` away from the switches.
    public var homingDirInvertMask: Int
    /// Whether the firmware makes the homed corner machine zero (`HOMING_FORCE_SET_ORIGIN`,
    /// option `Z` in `$I`). Nil until the plotter has shown it, by its build options or
    /// by where it reports the head after homing. It decides which machine positions
    /// GRBL's soft limits allow.
    public var homingForcesOrigin: Bool?
    /// The plotter refused a pen lift as beyond its soft limits (`error:15`). GRBL's soft
    /// limits cover the pen axis too, and it is never homed, so on such a plotter the pen
    /// cannot be used while they are on. Cleared when the user switches them on again.
    public var softLimitsBlockPenLift: Bool
    /// How far the drawing height of the pen now in the clamp was nudged after its test
    /// mark, in millimetres (negative is lower). It belongs to one seating of one pen and
    /// is never saved.
    public var penHeightTrimMm: Double = 0
    /// True after the controlled commissioning wizard completes successfully.
    public var commissioningComplete: Bool
    /// The plotter's X and Y motors are the other way round from the bed axes: its long
    /// left–right rail is driven by Y, as on the Bachin 3C TA4. Penlift then exchanges X
    /// and Y on every line to and from the plotter (`AxisSwap`), and everything else,
    /// settings included, is in bed axes.
    public var axesSwapped: Bool
    /// The pen is up when the plotter is switched on, and is lowered from there to draw,
    /// as on the Bachin 3C TA4. Its soft limits let the pen lift go down from that height
    /// but never above it. Penlift then keeps the plotter's work offset (G54 Z) at minus
    /// `penUpZ`, so pen up is the switch-on height and pen down is below it. Off, pen down
    /// is the switch-on height and the offset is left as it is.
    public var penUpAtPowerOn: Bool

    /// Conservative starting safe travel for many T-A4 units (do not assume full 200×300).
    public static let conservativeTravelX: Double = 195
    public static let conservativeTravelY: Double = 285

    /// Minimum pressure delta before emitting a new Z word in G-code (limits Z chatter).
    public static let pressureEpsilon: Double = 0.08

    public init(
        name: String = "TA-4",
        baudRate: Int = 115_200,
        travelX: Double = 390,
        travelY: Double = 200,
        travelZ: Double = 50,
        penUpZ: Double = 5,
        penDownZ: Double = 0,
        pressureMinZ: Double? = nil,
        pressureMaxZ: Double? = nil,
        jogFeed: Double = 2_000,
        drawFeed: Double = 1_500,
        invertX: Bool = false,
        invertY: Bool = false,
        invertZ: Bool = false,
        stepsPerMmX: Double? = nil,
        stepsPerMmY: Double? = nil,
        stepsPerMmZ: Double? = nil,
        buildInfo: String? = nil,
        penHeadType: PenHeadType = .motor,
        penUpAngle: Double = 90,
        penDownAngle: Double = 40,
        softLimitsEnabled: Bool = false,
        hardLimitsEnabled: Bool = false,
        homingEnabled: Bool = false,
        homingDirInvertMask: Int = 0,
        homingForcesOrigin: Bool? = nil,
        softLimitsBlockPenLift: Bool = false,
        commissioningComplete: Bool = false,
        axesSwapped: Bool = false,
        penUpAtPowerOn: Bool = false
    ) {
        self.name = name
        self.baudRate = baudRate
        self.travelX = travelX
        self.travelY = travelY
        self.travelZ = travelZ
        self.penUpZ = penUpZ
        self.penDownZ = penDownZ
        // Light = slightly above default pen-down; hard = slightly below (clamped).
        self.pressureMinZ = pressureMinZ ?? (penDownZ + 1.5)
        self.pressureMaxZ = pressureMaxZ ?? (penDownZ - 0.5)
        self.jogFeed = jogFeed
        self.drawFeed = drawFeed
        self.invertX = invertX
        self.invertY = invertY
        self.invertZ = invertZ
        self.stepsPerMmX = stepsPerMmX
        self.stepsPerMmY = stepsPerMmY
        self.stepsPerMmZ = stepsPerMmZ
        self.buildInfo = buildInfo
        self.penHeadType = penHeadType
        self.penUpAngle = penUpAngle
        self.penDownAngle = penDownAngle
        self.softLimitsEnabled = softLimitsEnabled
        self.hardLimitsEnabled = hardLimitsEnabled
        self.homingEnabled = homingEnabled
        self.homingDirInvertMask = homingDirInvertMask & 0b111
        self.homingForcesOrigin = homingForcesOrigin
        self.softLimitsBlockPenLift = softLimitsBlockPenLift
        self.commissioningComplete = commissioningComplete
        self.axesSwapped = axesSwapped
        self.penUpAtPowerOn = penUpAtPowerOn
        clampPressureRange()
    }

    public static let ta4 = MachineProfile()

    private static let defaultsKey = "penlift.machineProfile"
    private static let legacyDefaultsKeys = ["quill.machineProfile", "ta4host.machineProfile"]

    /// The most a pen is pressed into the paper: the lift sets a height, not a force, and
    /// the clamp holds the pen rigidly, so every tenth of a millimetre bends the tip.
    public static let maxPressMm = 0.5
    /// How far a seated pen's drawing height may be nudged after a test mark: down as far
    /// as the lowest drawing height, and a little up for a pen seated with a heavy hand.
    public static let penTrimRange: ClosedRange<Double> = -0.5...0.3
    /// The last stretch of every pen-down, taken slowly.
    public static let landingMm = 1.0
    public static let landingFeed = 300.0

    /// The height the lift holds while a pen is seated: the tip rests on the paper here.
    /// Drawing heights are counted down from it, so no setting lifts a seated pen off the
    /// paper and none presses it more than `maxPressMm` into it.
    public var penSeatZ: Double {
        min(penDownZ + Self.maxPressMm, max(penUpZ, penDownZ))
    }

    /// The pressure range follows the pen heights; a range saved by an earlier version,
    /// which put a light pen above the paper, is replaced.
    public mutating func clampPressureRange() {
        pressureMinZ = penSeatZ
        pressureMaxZ = penDownZ
    }

    /// The drawing height for a pressure of `0...1`: the seated height at none, the lowest
    /// drawing height at full, moved by the trim found with a test mark.
    public func z(forPressure p: Double) -> Double {
        let t = min(max(p, 0), 1)
        let base = penSeatZ - (penSeatZ - penDownZ) * t
        let trim = min(max(penHeightTrimMm, Self.penTrimRange.lowerBound), Self.penTrimRange.upperBound)
        return min(max(base + trim, penDownZ), penSeatZ + Self.penTrimRange.upperBound)
    }

    /// The G-code that puts the pen down at `z`: fast to a millimetre above, then slowly,
    /// so the tip is set on the paper instead of driven into it. The move that follows
    /// must name its own feed rate. A pen that draws slower than the landing lands at
    /// its drawing speed.
    public func penLanding(to z: Double, drawFeed: Double? = nil) -> [String] {
        let feed = min(Self.landingFeed, drawFeed.map { max($0, 1) } ?? Self.landingFeed)
        let slow = String(format: "G1 Z%.3f F%.3f", z, feed)
        let approach = z + Self.landingMm
        guard approach < penUpZ - 0.001 else { return [slow] }
        return [String(format: "G0 Z%.3f", approach), slow]
    }

    /// Merge GRBL `$$` settings into this profile when present.
    public mutating func applyGRBLSettings(_ settings: [String: Double]) {
        if let v = settings["$130"] { travelX = v }
        if let v = settings["$131"] { travelY = v }
        if let v = settings["$132"] { travelZ = v }
        if let v = settings["$100"] { stepsPerMmX = v }
        if let v = settings["$101"] { stepsPerMmY = v }
        if let v = settings["$102"] { stepsPerMmZ = v }
        if let v = settings["$20"] { softLimitsEnabled = v >= 1 }
        if let v = settings["$21"] { hardLimitsEnabled = v >= 1 }
        if let v = settings["$22"] { homingEnabled = v >= 1 }
        if let v = settings["$23"] { homingDirInvertMask = Int(v) & 0b111 }
        if let dir = settings["$3"] {
            let mask = Int(dir)
            invertX = (mask & 1) != 0
            invertY = (mask & 2) != 0
            invertZ = (mask & 4) != 0
        }
        clampPressureRange()
    }

    /// The machine positions the plotter's soft limits allow on X and Y. Nil when that
    /// depends on a firmware option the plotter has not shown yet.
    public var travelEnvelope: PlotBounds? {
        MotionSafety.travelEnvelope(
            travelX: travelX,
            travelY: travelY,
            homingDirInvertMask: homingDirInvertMask,
            homingForcesOrigin: homingForcesOrigin
        )
    }

    /// The machine Z positions the plotter's soft limits allow.
    public var travelRangeZ: ClosedRange<Double>? {
        MotionSafety.axisRange(travel: travelZ, homesLow: homingDirInvertZ, forcesOrigin: homingForcesOrigin)
    }

    /// Whether the plotter's soft limits are set the way a plot needs them: on, so the
    /// plotter itself stops a move beyond its travel, unless it has shown that they do
    /// not let the pen rise. They must then be off, and the check every job gets
    /// against the bed before it is sent is the only one.
    public var softLimitsSetForPlotting: Bool {
        softLimitsBlockPenLift ? !softLimitsEnabled : softLimitsEnabled
    }

    /// The speed asked of a pen lift. GRBL caps it at the pen axis's own top rate.
    public var penLiftFeed: Double { max(jogFeed, drawFeed) }

    public var homingDirInvertX: Bool { (homingDirInvertMask & 1) != 0 }
    public var homingDirInvertY: Bool { (homingDirInvertMask & 2) != 0 }
    public var homingDirInvertZ: Bool { (homingDirInvertMask & 4) != 0 }

    public mutating func toggleHomingDirInvert(axisBit: Int) {
        let bit = 1 << axisBit
        homingDirInvertMask ^= bit
        homingDirInvertMask &= 0b111
    }

    /// Correct steps/mm after a distance check: `new = current × (commanded / measured)`.
    /// When measured &lt; commanded the machine moved too little → increase steps/mm.
    public static func correctedStepsPerMm(
        current: Double,
        commandedMm: Double,
        measuredMm: Double
    ) -> Double? {
        guard current > 0, commandedMm > 0, measuredMm > 0.1 else { return nil }
        return current * (commandedMm / measuredMm)
    }

    /// Fallback steps/mm when Probe has not filled `$100`/`$101` yet (typical TA-4).
    public static let defaultStepsPerMm: Double = 80

    /// The plotter's work offset for Z (G54) that puts `penUpZ` at the switch-on height,
    /// when `penUpAtPowerOn`. Nil when Penlift leaves the offset alone.
    public var penWorkOffsetZ: Double? {
        penUpAtPowerOn ? -penUpZ : nil
    }

    /// Starts or stops exchanging X and Y with the plotter (`axesSwapped`). What the
    /// profile knows about each axis (travel, scale, direction, homing end) belonged to the
    /// old axes, so it moves across with them.
    public mutating func setAxesSwapped(_ swapped: Bool) {
        guard swapped != axesSwapped else { return }
        axesSwapped = swapped
        swap(&travelX, &travelY)
        swap(&stepsPerMmX, &stepsPerMmY)
        swap(&invertX, &invertY)
        let mask = homingDirInvertMask
        homingDirInvertMask = (mask & ~0b11) | ((mask & 1) << 1) | ((mask & 2) >> 1)
    }

    /// GRBL `$3` direction invert mask (bit0=X, bit1=Y, bit2=Z).
    public var directionInvertMask: Int {
        var mask = 0
        if invertX { mask |= 1 }
        if invertY { mask |= 2 }
        if invertZ { mask |= 4 }
        return mask
    }

    public func saveToDefaults(_ defaults: UserDefaults = .standard) {
        var copy = self
        copy.clampPressureRange()
        if let data = try? JSONEncoder().encode(copy) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    public static func loadFromDefaults(_ defaults: UserDefaults = .standard) -> MachineProfile? {
        let data = defaults.data(forKey: defaultsKey)
            ?? legacyDefaultsKeys.lazy.compactMap { defaults.data(forKey: $0) }.first
        guard let data else { return nil }
        var profile = try? JSONDecoder().decode(MachineProfile.self, from: data)
        profile?.clampPressureRange()
        return profile
    }

    enum CodingKeys: String, CodingKey {
        case name, baudRate, travelX, travelY, travelZ
        case penUpZ, penDownZ, pressureMinZ, pressureMaxZ
        case jogFeed, drawFeed, invertX, invertY, invertZ
        case stepsPerMmX, stepsPerMmY, stepsPerMmZ, buildInfo
        case penHeadType, penUpAngle, penDownAngle
        case softLimitsEnabled, hardLimitsEnabled, homingEnabled, homingDirInvertMask, commissioningComplete
        case homingForcesOrigin, softLimitsBlockPenLift, axesSwapped, penUpAtPowerOn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "TA-4"
        baudRate = try c.decodeIfPresent(Int.self, forKey: .baudRate) ?? 115_200
        travelX = try c.decodeIfPresent(Double.self, forKey: .travelX) ?? 390
        travelY = try c.decodeIfPresent(Double.self, forKey: .travelY) ?? 200
        travelZ = try c.decodeIfPresent(Double.self, forKey: .travelZ) ?? 50
        penUpZ = try c.decodeIfPresent(Double.self, forKey: .penUpZ) ?? 5
        penDownZ = try c.decodeIfPresent(Double.self, forKey: .penDownZ) ?? 0
        pressureMinZ = try c.decodeIfPresent(Double.self, forKey: .pressureMinZ) ?? (penDownZ + 1.5)
        pressureMaxZ = try c.decodeIfPresent(Double.self, forKey: .pressureMaxZ) ?? (penDownZ - 0.5)
        jogFeed = try c.decodeIfPresent(Double.self, forKey: .jogFeed) ?? 2_000
        drawFeed = try c.decodeIfPresent(Double.self, forKey: .drawFeed) ?? 1_500
        invertX = try c.decodeIfPresent(Bool.self, forKey: .invertX) ?? false
        invertY = try c.decodeIfPresent(Bool.self, forKey: .invertY) ?? false
        invertZ = try c.decodeIfPresent(Bool.self, forKey: .invertZ) ?? false
        stepsPerMmX = try c.decodeIfPresent(Double.self, forKey: .stepsPerMmX)
        stepsPerMmY = try c.decodeIfPresent(Double.self, forKey: .stepsPerMmY)
        stepsPerMmZ = try c.decodeIfPresent(Double.self, forKey: .stepsPerMmZ)
        buildInfo = try c.decodeIfPresent(String.self, forKey: .buildInfo)
        penHeadType = try c.decodeIfPresent(PenHeadType.self, forKey: .penHeadType) ?? .motor
        penUpAngle = try c.decodeIfPresent(Double.self, forKey: .penUpAngle) ?? 90
        penDownAngle = try c.decodeIfPresent(Double.self, forKey: .penDownAngle) ?? 40
        softLimitsEnabled = try c.decodeIfPresent(Bool.self, forKey: .softLimitsEnabled) ?? false
        hardLimitsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hardLimitsEnabled) ?? false
        homingEnabled = try c.decodeIfPresent(Bool.self, forKey: .homingEnabled) ?? false
        homingDirInvertMask = (try c.decodeIfPresent(Int.self, forKey: .homingDirInvertMask) ?? 0) & 0b111
        homingForcesOrigin = try c.decodeIfPresent(Bool.self, forKey: .homingForcesOrigin)
        softLimitsBlockPenLift = try c.decodeIfPresent(Bool.self, forKey: .softLimitsBlockPenLift) ?? false
        commissioningComplete = try c.decodeIfPresent(Bool.self, forKey: .commissioningComplete) ?? false
        axesSwapped = try c.decodeIfPresent(Bool.self, forKey: .axesSwapped) ?? false
        penUpAtPowerOn = try c.decodeIfPresent(Bool.self, forKey: .penUpAtPowerOn) ?? false
        clampPressureRange()
    }
}
