import Foundation

public enum PreflightSeverity: String, Equatable, Sendable {
    case error
    case warning
    case info
}

/// What a finding is about, so the UI can send the user to the right place to fix it.
public enum PreflightScope: String, Sendable {
    /// The drawing or its G-code: fixed by changing the artwork, paper, or pen settings.
    case job
    /// The plotter's current state: fixed at the machine, not in the artwork.
    case machine
}

public struct PreflightIssue: Equatable, Sendable, Identifiable {
    public var id: String { "\(severity.rawValue)-\(message)" }
    public var severity: PreflightSeverity
    public var message: String
    public var scope: PreflightScope

    public init(severity: PreflightSeverity, message: String, scope: PreflightScope = .job) {
        self.severity = severity
        self.message = message
        self.scope = scope
    }
}

public struct JobPreflightReport: Equatable, Sendable {
    public var okToStart: Bool
    public var issues: [PreflightIssue]
    public var parse: GCodeParseResult
    public var estimatedRuntimeLabel: String

    public init(okToStart: Bool, issues: [PreflightIssue], parse: GCodeParseResult) {
        self.okToStart = okToStart
        self.issues = issues
        self.parse = parse
        let secs = max(0, parse.estimatedSeconds)
        if secs < 60 {
            self.estimatedRuntimeLabel = String(format: "~%.0f s", secs)
        } else {
            self.estimatedRuntimeLabel = String(format: "~%.0f min", secs / 60)
        }
    }
}

/// Validates a job against the live machine profile before Start.
public enum JobPreflight {
    /// Shown wherever a plot is blocked because the plotter's soft limits refuse the pen.
    public static let softLimitsBlockPenMessage =
        "The plotter's edge guard (its soft limits) does not let the pen rise, so nothing can be drawn while it is on. Open Move & calibrate › Set up and turn the edge guard off. Every job is still checked against the bed before it is sent."

    public static func assess(
        gcode: String,
        profile: MachineProfile,
        machineState: String? = nil,
        workZeroKnown: Bool = false,
        isBusy: Bool = false,
        /// When true, Start is blocked until X/Y have been homed this connection.
        requireHomed: Bool = false,
        isHomed: Bool = false,
        /// Live GRBL positions for machine-space envelope (soft limits alone are not enough).
        machinePosition: SIMD3<Double>? = nil,
        workPosition: SIMD3<Double>? = nil,
        /// Parsed status with WCO when available — preferred over raw mpos/wpos pair.
        status: GRBLStatus? = nil,
        /// When true, Start requires soft limits enabled on the profile (`$20`).
        requireSoftLimits: Bool = false,
        /// Drawn strokes must stay on the selected sheet, which can be smaller than the bed.
        paperBounds: PlotBounds? = nil
    ) -> JobPreflightReport {
        var issues: [PreflightIssue] = []
        var parse = GCodeParser.parse(gcode, defaultFeed: profile.drawFeed, defaultRapid: profile.jogFeed)
        if parse.dependsOnStartZ {
            issues.append(.init(
                severity: .error,
                message: "Set an absolute pen height (G90 with a Z move) before the first relative Z move. Starting a job can change the pen height."
            ))
        }
        if parse.dependsOnStartXY {
            // The job begins with relative moves: it draws from wherever the head is.
            let head: SIMD3<Double>?
            if let status {
                head = status.hasReliableWorkOffset ? status.wpos : nil
            } else {
                head = workPosition
            }
            if let head {
                parse = GCodeParser.parse(
                    gcode, defaultFeed: profile.drawFeed, defaultRapid: profile.jogFeed, start: head
                )
                issues.append(.init(
                    severity: .info,
                    message: String(
                        format: "The job starts with relative moves (G91), so it is checked from where the head is now: X %.1f, Y %.1f mm.",
                        head.x, head.y
                    )
                ))
            } else {
                issues.append(.init(
                    severity: .error,
                    message: "The job starts with relative moves (G91), so where it draws depends on where the head is. Connect and home the plotter, then check again.",
                    scope: .machine
                ))
            }
        }

        if gcode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(.init(severity: .error, message: "No G-code loaded."))
        }

        if isBusy {
            issues.append(.init(severity: .error, message: "Controller is busy with another operation.", scope: .machine))
        }

        if requireHomed && !isHomed {
            issues.append(.init(
                severity: .error,
                message: "Find home before Start (Move & calibrate). Without it the plotter does not know where the pen is and can drive past the open end of the bed.",
                scope: .machine
            ))
        }

        if profile.softLimitsBlockPenLift {
            // The plotter has refused a pen lift because of them: no job can run while
            // they are on, whatever the caller requires.
            if profile.softLimitsEnabled {
                issues.append(.init(severity: .error, message: Self.softLimitsBlockPenMessage, scope: .machine))
            }
        } else if requireSoftLimits && !profile.softLimitsEnabled {
            issues.append(.init(
                severity: .error,
                message: "The bed size has not been saved on the plotter, so its edge guard (soft limits) is off. Open Move & calibrate › Set up and do the Bed size step before Start.",
                scope: .machine
            ))
        }

        if let machineState {
            let s = machineState.lowercased()
            if s.contains("alarm") {
                issues.append(.init(severity: .error, message: "Controller is in Alarm — unlock ($X) before starting.", scope: .machine))
            } else if s.contains("hold") {
                issues.append(.init(severity: .warning, message: "Controller is in Hold — Resume or reset before starting."))
            } else if !(s.contains("idle") || s == "unknown") {
                issues.append(.init(
                    severity: .warning,
                    message: "Controller state is \(machineState); prefer Idle before Start."
                ))
            }
        }

        if !workZeroKnown {
            issues.append(.init(
                severity: .warning,
                message: "Work zero has not been set in this session — Compose jobs use bed coordinates from home. Prefer leaving G54 at the homed origin unless you intend a paper-relative offset."
            ))
        }

        if parse.usedInches {
            issues.append(.init(severity: .warning, message: "Job uses inches (G20). Penlift assumes mm workspace."))
        }
        if parse.usedRelative, !parse.dependsOnStartPosition {
            issues.append(.init(
                severity: .info,
                message: "Job uses relative mode (G91) in places — preview interprets modally."
            ))
        }

        if let paperBounds, let drawing = parse.plotJob.drawBounds,
           !MotionSafety.fits(drawing, envelope: paperBounds, margin: ArtworkPlacement.toleranceMm) {
            issues.append(.init(severity: .error, message: "The drawing extends beyond the selected paper."))
        }

        let b = parse.bounds
        let margin: Double = 0.05

        // Resolve WCS offset before envelope checks. When a live status is supplied it must
        // include WCO (or both MPos and WPos) — never assume the missing vector is zero.
        let offset: (x: Double, y: Double)?
        var offsetZ: Double?
        if let status {
            offset = MotionSafety.workOffset(from: status)
            if offset != nil { offsetZ = status.sawWCO ? status.wco.z : status.mpos.z - status.wpos.z }
            if offset == nil {
                issues.append(.init(
                    severity: .error,
                    message: "The plotter has not reported its work offset yet, so travel cannot be checked against the bed. Home X/Y, then check again.",
                    scope: .machine
                ))
            }
        } else if let mpos = machinePosition, let wpos = workPosition {
            offset = MotionSafety.workOffset(machinePosition: mpos, workPosition: wpos)
            offsetZ = mpos.z - wpos.z
        } else {
            offset = nil
        }

        if b.width > 0 || b.height > 0 {
            if b.minX < -margin || b.minY < -margin
                || b.maxX > profile.travelX + margin
                || b.maxY > profile.travelY + margin {
                issues.append(.init(
                    severity: .error,
                    message: String(
                        format: "Path bounds %.1f×%.1f mm at (%.1f, %.1f)–(%.1f, %.1f) exceed bed %.0f×%.0f mm.",
                        b.width, b.height, b.minX, b.minY, b.maxX, b.maxY,
                        profile.travelX, profile.travelY
                    )
                ))
            }

            // Work-space bounds can look fine while G54 offset drives machine past travel.
            if let offset {
                let machineBounds = MotionSafety.machineBounds(
                    workBounds: b,
                    offsetX: offset.x,
                    offsetY: offset.y
                )
                if let envelope = profile.travelEnvelope {
                    if !MotionSafety.fits(machineBounds, envelope: envelope, margin: margin) {
                        var message = String(
                            format: "With the current work offset (G54 ≈ %.1f, %.1f mm) the job reaches machine positions (%.1f, %.1f)–(%.1f, %.1f). The plotter allows X %.1f to %.1f and Y %.1f to %.1f mm.",
                            offset.x, offset.y,
                            machineBounds.minX, machineBounds.minY,
                            machineBounds.maxX, machineBounds.maxY,
                            envelope.minX, envelope.maxX, envelope.minY, envelope.maxY
                        )
                        let highEnd = [(1, "X"), (2, "Y")]
                            .filter { profile.homingDirInvertMask & $0.0 == 0 }
                            .map { $0.1 }
                        if highEnd.isEmpty {
                            message += " Re-home and leave work zero at the homed corner, or move the page."
                        } else {
                            // GRBL only lets such an axis move in the negative direction from home.
                            message += " The plotter homes \(highEnd.joined(separator: " and ")) to the high end of its travel ($23), so it can only move back from home on that axis, and Penlift draws forward from the homed corner. Reverse \(highEnd.joined(separator: " and ")) in Calibrate (Home keeps seeking the same end), then home again."
                        }
                        issues.append(.init(severity: .error, message: message, scope: .machine))
                    }
                } else {
                    issues.append(.init(
                        severity: .error,
                        message: "The plotter has not yet shown where its machine zero is, so travel cannot be checked against the bed. Home X/Y, then check again.",
                        scope: .machine
                    ))
                }
            }
        }

        // GRBL's soft limits cover Z as well, and Z is not homed on this plotter.
        if profile.softLimitsEnabled, let offsetZ, let rangeZ = profile.travelRangeZ, parse.maxZ > parse.minZ || parse.maxZ != 0 {
            let low = parse.minZ + offsetZ
            let high = parse.maxZ + offsetZ
            if low < rangeZ.lowerBound - margin || high > rangeZ.upperBound + margin {
                issues.append(.init(
                    severity: .warning,
                    message: String(
                        format: "Pen moves reach machine Z %.1f to %.1f mm. With soft limits on, standard GRBL allows Z %.1f to %.1f mm. The pen is raised as a test move before the job: if the plotter refuses it, the job is not sent and the plotter stays unlocked.",
                        low, high, rangeZ.lowerBound, rangeZ.upperBound
                    ),
                    scope: .machine
                ))
            }
        }

        let softFloor = max(profile.penDownZ - 1.0, 0)
        let softCeil = min(profile.penUpZ + 1.0, profile.travelZ)
        if parse.maxZ > profile.travelZ + 0.1 {
            issues.append(.init(
                severity: .error,
                message: String(format: "Z reaches %.2f mm above travel limit %.0f mm.", parse.maxZ, profile.travelZ)
            ))
        }
        if parse.minZ < softFloor - 0.05 {
            issues.append(.init(
                severity: .error,
                message: String(
                    format: "Z reaches %.2f mm — below safe floor %.2f mm (pen/pressure).",
                    parse.minZ, softFloor
                )
            ))
        }
        if parse.maxZ > softCeil + 0.5 {
            issues.append(.init(
                severity: .warning,
                message: String(format: "Z up to %.2f mm is unusually high vs pen-up %.2f mm.", parse.maxZ, profile.penUpZ)
            ))
        }

        if parse.penChangeCount > 0 {
            issues.append(.init(
                severity: .info,
                message: "\(parse.penChangeCount) pen-change pause(s) (M0) — host will wait for Resume."
            ))
        }

        for item in parse.blocking.prefix(12) {
            issues.append(.init(
                severity: .error,
                message: "Blocked command (unsafe or unsupported for plotting): \(item)"
            ))
        }
        for item in parse.unsupported.prefix(12) {
            issues.append(.init(severity: .warning, message: "Unsupported or risky command: \(item)"))
        }

        let hasError = issues.contains { $0.severity == .error }
        return JobPreflightReport(okToStart: !hasError && !gcode.isEmpty, issues: issues, parse: parse)
    }

    /// Bounding box path as raised pen frame moves (for Frame Job).
    public static func frameGCode(
        bounds: PlotBounds,
        profile: MachineProfile,
        margin: Double = 0,
        returnTo start: PlotPoint? = nil
    ) -> String {
        let minX = max(bounds.minX - margin, 0)
        let minY = max(bounds.minY - margin, 0)
        let maxX = min(bounds.maxX + margin, profile.travelX)
        let maxY = min(bounds.maxY + margin, profile.travelY)
        let outline = """
        ; Penlift frame job (pen up)
        G21
        G90
        G0 Z\(fmt(profile.penUpZ))
        G0 X\(fmt(minX)) Y\(fmt(minY))
        G0 X\(fmt(maxX)) Y\(fmt(minY))
        G0 X\(fmt(maxX)) Y\(fmt(maxY))
        G0 X\(fmt(minX)) Y\(fmt(maxY))
        G0 X\(fmt(minX)) Y\(fmt(minY))
        """
        if let start {
            return outline + "\nG0 X\(fmt(start.x)) Y\(fmt(start.y))"
        }
        return outline
    }

    private static func fmt(_ v: Double) -> String {
        String(format: "%.3f", v)
    }
}
