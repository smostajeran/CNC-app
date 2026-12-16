import Foundation

/// What a notification says when a plot stops and waits for someone: the pen to load, or
/// why it paused. Its button is "Continue".
public struct PenChangeAlert: Equatable, Sendable {
    public var title: String
    public var body: String

    /// - Parameter label: what the job wrote before the pause, as `PenChangeNote.labels` reads it.
    public static func make(for label: String?) -> PenChangeAlert {
        if let pen = PenChangeNote.penName(for: label) {
            return PenChangeAlert(title: "Swap the pen", body: "Load \(pen), then tap Continue.")
        }
        if let label = label?.trimmingCharacters(in: .whitespaces), PenChangeNote.isPlainPause(label) {
            return PenChangeAlert(
                title: "Plot paused",
                body: "Paused \(label.dropFirst("pause ".count)). Tap Continue when ready."
            )
        }
        return PenChangeAlert(title: "Swap the pen", body: "Change the pen, then tap Continue.")
    }

    /// True for a job that will stop and wait at least once.
    public static func isNeeded(for gcode: String) -> Bool {
        !PenChangeNote.labels(in: gcode).isEmpty
    }
}
