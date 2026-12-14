import Foundation

/// What the plotter is doing, read from the state word of a status report.
public enum GRBLActivity: Equatable, Sendable {
    case idle
    /// Locked after a fault or a reset; settings can still be changed.
    case alarm
    /// Jogging, running a move, or homing.
    case moving
    /// Feed hold: motion is paused part-way.
    case held
    /// Door, check mode, sleep, or a state this app does not know.
    case other
}

public extension GRBLStatus {
    /// GRBL 1.1 reports Hold:1 while decelerating and Hold:0 at rest.
    /// Older controllers report only Hold.
    static func isSettledHold(_ state: String) -> Bool {
        let value = state.lowercased()
        return value == "hold:0" || value == "hold"
    }

    var activity: GRBLActivity {
        let word = state.split(separator: ":").first.map { $0.lowercased() } ?? ""
        switch word {
        case "idle": return .idle
        case "alarm": return .alarm
        case "run", "jog", "home": return .moving
        case "hold": return .held
        default: return .other
        }
    }
}

/// Plain meanings for the `error:N` and `ALARM:N` replies of GRBL 1.1.
public enum GRBLCodes {
    /// The number in a reply such as `error:8` or `ALARM:9`.
    public static func number(in reply: String) -> Int? {
        guard let colon = reply.firstIndex(of: ":") else { return nil }
        let digits = reply[reply.index(after: colon)...].prefix { $0.isNumber }
        return Int(digits)
    }

    public static func errorMeaning(_ code: Int) -> String {
        switch code {
        case 1, 2: return "The plotter could not read the command."
        case 3: return "The plotter does not know this command."
        case 4: return "The value must not be negative."
        case 5: return "Homing is switched off on the plotter ($22=0)."
        case 7: return "The plotter's saved settings were damaged and have been reset to defaults."
        case 8: return "The plotter is not ready for this: it is moving, paused, or locked (Alarm)."
        case 9: return "The plotter is locked (Alarm) or still jogging, so it refused to move."
        case 10: return "Soft limits need homing to be switched on first."
        case 11: return "The command was too long for the plotter."
        case 12: return "The value is higher than the plotter's step rate allows."
        case 13: return "The safety door input is open."
        case 15: return "That move would go past the plotter's travel limit, so it was not made."
        case 16: return "The plotter rejected the jog command."
        case 17: return "Laser mode needs a PWM output."
        case 20: return "The plotter does not support this G-code command."
        case 21: return "Two commands in the line conflict with each other."
        case 22: return "No feed rate has been set."
        case 23...38: return "The plotter rejected the G-code line."
        default: return "The plotter rejected the command."
        }
    }

    public static func alarmMeaning(_ code: Int) -> String {
        switch code {
        case 1: return "An end switch was hit during a move. The position is no longer known."
        case 2: return "A move was aimed past the plotter's travel limit."
        case 3: return "The plotter was reset while moving. The position is no longer known."
        case 4, 5: return "The probe did not behave as expected."
        case 6: return "Homing was stopped by a reset."
        case 7: return "The safety door opened during homing."
        case 8: return "Homing could not back off the end switch. Check the switch wiring and the pull-off distance ($27)."
        case 9: return "Homing did not find an end switch. The head may be seeking the wrong end, or a switch is not connected."
        default: return "The plotter raised an alarm."
        }
    }

    /// A reply with its meaning, for example "No feed rate has been set. (error:22)".
    public static func describe(_ reply: String) -> String {
        let trimmed = reply.trimmingCharacters(in: .whitespaces)
        guard let code = number(in: trimmed) else { return trimmed }
        if trimmed.lowercased().hasPrefix("error") {
            return "\(errorMeaning(code)) (error:\(code))"
        }
        if trimmed.uppercased().hasPrefix("ALARM") {
            return "\(alarmMeaning(code)) (ALARM:\(code))"
        }
        return trimmed
    }
}
