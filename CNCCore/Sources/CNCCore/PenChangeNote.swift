import Foundation

/// What to tell the operator when a job pauses for a pen.
///
/// A pause is an `M0` line. The comment written just before it says why: the pen to
/// load ("Fineliner 0.3 mm, black"), a colour from an imported drawing ("#ff0000"), or
/// a plain pause the operator asked for ("Pause before Outline").
public enum PenChangeNote {
    private static let marker = "PEN CHANGE:"

    /// One entry per pause in the job, in order: the label written before it, if any.
    public static func labels(in gcode: String) -> [String?] {
        var labels: [String?] = []
        var pending: String?
        for raw in gcode.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let found = label(inComment: line) {
                pending = found
                continue
            }
            if GCodeParser.isPenChange(line.uppercased()) {
                labels.append(pending)
            }
            pending = nil
        }
        return labels
    }

    private static func label(inComment line: String) -> String? {
        guard line.hasPrefix(";") || line.hasPrefix("("), let range = line.range(of: marker) else { return nil }
        var text = String(line[range.upperBound...])
        if let tail = text.range(of: " — click Resume") { text = String(text[..<tail.lowerBound]) }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " )"))
        return text.isEmpty ? nil : text
    }

    static func isPlainPause(_ label: String) -> Bool {
        label.lowercased().hasPrefix("pause ")
    }

    /// The pen to load at this pause, or nil when the pause is not for a pen.
    public static func penName(for label: String?) -> String? {
        guard let label = label?.trimmingCharacters(in: .whitespaces), !label.isEmpty, !isPlainPause(label) else {
            return nil
        }
        if label.hasPrefix("#"), let colour = PenPreset(name: "", colorHex: label).colorName {
            return "the \(colour) pen"
        }
        return label
    }

    /// One line for the pause notice.
    public static func instruction(for label: String?) -> String {
        if let pen = penName(for: label) { return "Load \(pen), then Resume" }
        if let label = label?.trimmingCharacters(in: .whitespaces), isPlainPause(label) {
            return "Paused \(label.dropFirst("pause ".count)). Resume when ready"
        }
        return "Change the pen, then Resume"
    }
}

extension PlotJob {
    /// The job cut at each change of pen: one part per pen, in plotting order.
    /// A plain pause stays inside its part.
    public func partsByPen() -> [PlotJob] {
        var parts: [[PlotCommand]] = [[]]
        for command in commands {
            if case .penChange(let label) = command, !PenChangeNote.isPlainPause(label) {
                parts.append([])
            } else {
                parts[parts.count - 1].append(command)
            }
        }
        return parts.map { PlotJob(commands: $0) }
    }
}
