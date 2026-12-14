import Foundation

/// One evaluated motion / event from modal G-code interpretation.
public struct GCodeSegment: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case rapid
        case feed
        case penChange
        case dwell
        case other
    }

    public var kind: Kind
    public var x: Double
    public var y: Double
    public var z: Double
    public var lineIndex: Int
    public var raw: String
    public var feed: Double?

    public init(kind: Kind, x: Double, y: Double, z: Double, lineIndex: Int, raw: String, feed: Double? = nil) {
        self.kind = kind
        self.x = x
        self.y = y
        self.z = z
        self.lineIndex = lineIndex
        self.raw = raw
        self.feed = feed
    }
}

public struct GCodeParseResult: Equatable, Sendable {
    public var segments: [GCodeSegment]
    public var bounds: PlotBounds
    public var minZ: Double
    public var maxZ: Double
    public var penChangeCount: Int
    public var usedInches: Bool
    public var usedRelative: Bool
    public var unsupported: [String]
    /// Commands that must block Start (homing cycles, arcs, alternate WCS, spindle, etc.).
    public var blocking: [String]
    public var estimatedSeconds: Double
    public var plotJob: PlotJob
    /// For each command in `plotJob`, the index of the streamed line that produced it.
    public var commandLineIndices: [Int]
    /// The highest pen height the job asks for by name (an absolute `Z` word). Nil when
    /// it has none.
    public var highestCommandedZ: Double?
    /// The lowest pen height the job asks for by name. Nil when it has none.
    public var lowestCommandedZ: Double?
    /// The pen heights the job asks for by name, lowest to highest. Nil when it has none.
    public var commandedPenHeights: ClosedRange<Double>? {
        guard let low = lowestCommandedZ, let high = highestCommandedZ else { return nil }
        return low...high
    }
    /// The job moves relative to wherever the head is when it starts (`G91` before any
    /// absolute move on that axis), so its path is only known once that position is.
    public var dependsOnStartPosition: Bool
    public var dependsOnStartXY: Bool
    public var dependsOnStartZ: Bool
    /// An executable block followed M2 or M30 and cannot share the first program's modal state.
    public var hasCommandsAfterProgramEnd: Bool

    public init(
        segments: [GCodeSegment],
        bounds: PlotBounds,
        minZ: Double,
        maxZ: Double,
        penChangeCount: Int,
        usedInches: Bool,
        usedRelative: Bool,
        unsupported: [String],
        blocking: [String] = [],
        estimatedSeconds: Double,
        plotJob: PlotJob,
        commandLineIndices: [Int] = [],
        highestCommandedZ: Double? = nil,
        lowestCommandedZ: Double? = nil,
        dependsOnStartPosition: Bool = false,
        dependsOnStartXY: Bool = false,
        dependsOnStartZ: Bool = false,
        hasCommandsAfterProgramEnd: Bool = false
    ) {
        self.segments = segments
        self.bounds = bounds
        self.minZ = minZ
        self.maxZ = maxZ
        self.penChangeCount = penChangeCount
        self.usedInches = usedInches
        self.usedRelative = usedRelative
        self.unsupported = unsupported
        self.blocking = blocking
        self.estimatedSeconds = estimatedSeconds
        self.plotJob = plotJob
        self.commandLineIndices = commandLineIndices
        self.highestCommandedZ = highestCommandedZ
        self.lowestCommandedZ = lowestCommandedZ
        self.dependsOnStartPosition = dependsOnStartPosition
        self.dependsOnStartXY = dependsOnStartXY
        self.dependsOnStartZ = dependsOnStartZ
        self.hasCommandsAfterProgramEnd = hasCommandsAfterProgramEnd
    }

    /// Share of the plot commands produced by the first `ackedLines` streamed lines.
    ///
    /// Progress counts acknowledged lines, but many of those are pen lifts and setup
    /// that draw nothing, so the preview splits the path on this instead.
    public func plottedFraction(ackedLines: Int) -> Double {
        guard !commandLineIndices.isEmpty else { return 0 }
        let done = commandLineIndices.prefix { $0 < ackedLines }.count
        return Double(done) / Double(commandLineIndices.count)
    }
}

/// Modal G-code interpreter for preview, preflight, and bounds checks.
///
/// Lines are read the way GRBL reads them: spaces mean nothing, a line is a run of
/// letter-and-number words, and every word on it counts. `G90 G1X10Y5 M0` sets absolute
/// mode, draws to (10, 5), then pauses.
///
/// The job is read from GRBL's state after a reset (`GRBLClient.jobModalState`): rapid
/// motion, millimetres, absolute distances, and no feed rate. The plotter is put in that
/// state before a job is sent, so what is read here is what it will do.
public enum GCodeParser {
    /// The longest line GRBL reads, counted without spaces and comments (`error:11` beyond).
    public static let maxLineLength = 79

    public static func parse(
        _ text: String,
        defaultFeed: Double = 1_500,
        defaultRapid: Double = 3_000,
        /// Z below this is treated as pen-down. Use `profile.penUpZ - 0.5` so light
        /// pressure (often Z≈1.5) still counts as drawing, not travel.
        penDownZThreshold: Double = 4.0,
        /// Where the head is when the job starts, in work coordinates. Only a job that
        /// begins with relative moves depends on it.
        start: SIMD3<Double> = SIMD3(0, 0, 0)
    ) -> GCodeParseResult {
        let lines = GCodeStreamer.normalize(text)
        var absolute = true
        var inches = false
        var x = start.x, y = start.y, z = start.z
        // An axis is placed once an absolute move has named it.
        var placedX = false, placedY = false, placedZ = false
        var dependsOnStartXY = false
        var dependsOnStartZ = false
        var programEnded = false
        var hasCommandsAfterProgramEnd = false
        var highestCommandedZ: Double?
        var lowestCommandedZ: Double?
        var feed = defaultFeed
        // GRBL has no feed rate after a reset and refuses to draw without one.
        var feedSet = false
        // GRBL starts in G0; a move with no motion word before it is a rapid.
        var motion: Int? = 0
        var segments: [GCodeSegment] = []
        var plotCommands: [PlotCommand] = []
        var commandLines: [Int] = []
        var unsupported: [String] = []
        var blocking: [String] = []
        var penChanges = 0
        var usedRelative = false
        var usedInches = false
        var minZ = 0.0
        var maxZ = 0.0
        var haveZ = false
        var estSeconds = 0.0
        var penDown = false
        let downThreshold = penDownZThreshold

        for (idx, raw) in lines.enumerated() {
            if programEnded {
                hasCommandsAfterProgramEnd = true
                blocking.append("\(raw.prefix(79)) (after M2/M30; use one program per file)")
                break
            }
            let upper = raw.uppercased()
            // Settings, homing, unlock and jogs have no place in a job: they change what
            // the travel check was made against, or are refused while a job runs.
            if upper.hasPrefix("$") {
                blocking.append(raw)
                continue
            }
            if lengthForController(raw) > maxLineLength {
                blocking.append("\(raw.prefix(40))… (longer than the \(maxLineLength) characters the plotter reads)")
                continue
            }
            guard let words = words(in: upper) else {
                blocking.append("\(raw) (not readable as G-code)")
                continue
            }

            var wx: Double?, wy: Double?, wz: Double?
            var dwell = false
            var dwellSeconds = 0.0
            var pause = false
            var blocked = false
            var warned = false
            var arc = false

            for word in words {
                switch word.letter {
                case "G":
                    switch Int((word.value * 10).rounded()) {
                    case 0: motion = 0
                    case 10: motion = 1
                    case 20, 30: arc = true
                    case 40: dwell = true
                    case 170, 400, 540, 610, 940: break
                    case 200: inches = true; usedInches = true
                    case 210: inches = false
                    case 800: motion = nil
                    case 900: absolute = true
                    case 910: absolute = false; usedRelative = true
                    case 431, 490, 180, 190, 930: warned = true
                    // Offsets (G10, G92), machine-coordinate moves (G53), stored positions
                    // (G28, G30), other work systems and probing all move the job away
                    // from the coordinates the travel check was made in.
                    default: blocked = true
                    }
                case "M":
                    switch Int(word.value.rounded()) {
                    case 0: pause = true
                    case 1: break
                    case 2, 30:
                        if word.value == 2 || word.value == 30 {
                            programEnded = true
                        } else {
                            blocked = true
                        }
                    case 7, 8, 9: warned = true
                    default: blocked = true
                    }
                case "X": wx = word.value
                case "Y": wy = word.value
                case "Z": wz = word.value
                case "F":
                    feed = word.value * (inches ? 25.4 : 1)
                    feedSet = true
                case "P": dwellSeconds = word.value
                case "N", "S", "I", "J", "K", "L", "R": break
                // A tool word, or a letter GRBL does not know.
                default: blocked = true
                }
            }

            if arc {
                // Arcs are not tessellated — chord bounds under-report travel. Block Start.
                blocking.append("Arc \(raw) (G2/G3 not supported — bounds would be incomplete)")
                continue
            }
            if blocked {
                blocking.append(raw)
                continue
            }
            if warned { unsupported.append(raw) }

            if dwell {
                estSeconds += max(0, dwellSeconds)
            } else if wx != nil || wy != nil || wz != nil {
                guard let motion else {
                    // Axis words after G80: GRBL refuses the line.
                    blocking.append(raw)
                    continue
                }
                if motion == 1, !feedSet {
                    // GRBL answers error:22, or draws at whatever speed an earlier
                    // command left behind.
                    blocking.append("\(raw) (draws before the job has set a feed rate, F)")
                    continue
                }
                if absolute {
                    if wx != nil { placedX = true }
                    if wy != nil { placedY = true }
                    if wz != nil { placedZ = true }
                } else {
                    if (wx != nil && !placedX) || (wy != nil && !placedY) { dependsOnStartXY = true }
                    if wz != nil && !placedZ { dependsOnStartZ = true }
                }
                let scale = inches ? 25.4 : 1.0
                if absolute, let wz {
                    highestCommandedZ = max(highestCommandedZ ?? -.infinity, wz * scale)
                    lowestCommandedZ = min(lowestCommandedZ ?? .infinity, wz * scale)
                }
                let nx = wx.map { absolute ? $0 * scale : x + $0 * scale } ?? x
                let ny = wy.map { absolute ? $0 * scale : y + $0 * scale } ?? y
                let nz = wz.map { absolute ? $0 * scale : z + $0 * scale } ?? z

                let dist = hypot(nx - x, ny - y) + abs(nz - z) * 0.25
                let rate = motion == 0 ? defaultRapid : max(feed, 1)
                estSeconds += (dist / rate) * 60.0

                let previous = PlotPoint(x: x, y: y)
                x = nx; y = ny; z = nz
                if !haveZ { minZ = z; maxZ = z; haveZ = true }
                minZ = min(minZ, z)
                maxZ = max(maxZ, z)

                let kind: GCodeSegment.Kind = motion == 0 ? .rapid : .feed
                segments.append(GCodeSegment(kind: kind, x: x, y: y, z: z, lineIndex: idx, raw: raw, feed: feed))

                // Pen heuristic: below pen-up band ⇒ drawing (includes light pressure Z≈1.5).
                if wz != nil {
                    penDown = z <= downThreshold
                }
                if wx != nil || wy != nil {
                    let p = PlotPoint(x: x, y: y)
                    let drawing = penDown && motion == 1
                    if drawing {
                        switch plotCommands.last {
                        case nil, .some(.penChange(_)):
                            // A first stroke (or one resumed after a pause) starts at
                            // the previous position, even without a separate XY move.
                            plotCommands.append(.move(previous))
                            commandLines.append(idx)
                        default: break
                        }
                    }
                    plotCommands.append(drawing ? .line(p) : .move(p))
                    commandLines.append(idx)
                }
            }

            // GRBL runs the move on a line before the pause on the same line.
            if pause {
                penChanges += 1
                segments.append(GCodeSegment(kind: .penChange, x: x, y: y, z: z, lineIndex: idx, raw: raw))
                plotCommands.append(.penChange(raw))
                commandLines.append(idx)
            }
        }

        let job = PlotJob(commands: plotCommands)
        return GCodeParseResult(
            segments: segments,
            bounds: job.bounds,
            minZ: haveZ ? minZ : 0,
            maxZ: haveZ ? maxZ : 0,
            penChangeCount: penChanges,
            usedInches: usedInches,
            usedRelative: usedRelative,
            unsupported: Array(Set(unsupported)).sorted(),
            blocking: Array(Set(blocking)).sorted(),
            estimatedSeconds: estSeconds,
            plotJob: job,
            commandLineIndices: commandLines,
            highestCommandedZ: highestCommandedZ,
            lowestCommandedZ: lowestCommandedZ,
            dependsOnStartPosition: dependsOnStartXY || dependsOnStartZ,
            dependsOnStartXY: dependsOnStartXY,
            dependsOnStartZ: dependsOnStartZ,
            hasCommandsAfterProgramEnd: hasCommandsAfterProgramEnd
        )
    }

    /// True when the line holds a program pause (`M0`) anywhere on it.
    public static func isPenChange(_ upper: String) -> Bool {
        guard upper.contains("M"), !upper.hasPrefix("$") else { return false }
        guard let words = words(in: upper.uppercased()) else { return false }
        return words.contains { $0.letter == "M" && $0.value == 0 }
    }

    /// How long GRBL counts the line: without spaces.
    public static func lengthForController(_ line: String) -> Int {
        line.unicodeScalars.reduce(0) { $0 + ($1.value > 32 ? 1 : 0) }
    }

    /// Splits an upper-case line into its words. Nil when it is not a run of letters each
    /// followed by a number, which GRBL answers with `error:1` or `error:2`.
    static func words(in upper: String) -> [(letter: Character, value: Double)]? {
        var result: [(letter: Character, value: Double)] = []
        let scalars = Array(upper.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if scalar.value <= 32 { i += 1; continue }
            guard scalar.value >= 65, scalar.value <= 90 else { return nil }
            i += 1
            var number = ""
            while i < scalars.count {
                let c = scalars[i]
                if c.value <= 32 { i += 1; continue }
                guard (c.value >= 48 && c.value <= 57) || c == "-" || c == "+" || c == "." else { break }
                number.unicodeScalars.append(c)
                i += 1
            }
            guard let value = Double(number) else { return nil }
            result.append((Character(scalar), value))
        }
        return result
    }
}
