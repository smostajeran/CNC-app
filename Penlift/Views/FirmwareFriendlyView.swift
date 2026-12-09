import CNCCore
import SwiftUI

/// What the firmware check found, in plain words.
struct FirmwareFriendlyView: View {
    let assessment: FirmwareAssessment

    var body: some View {
        HelpCard(
            title: title,
            message: bodyMessage,
            tone: tone
        )
    }

    private var title: String {
        switch assessment.verdict {
        case .compatible: return "Firmware looks good (\(assessment.versionLabel))"
        case .caution: return "Firmware needs care (\(assessment.versionLabel))"
        case .incompatibleHint: return "Firmware may not match (\(assessment.versionLabel))"
        case .unknown: return "Firmware not checked yet"
        }
    }

    private var bodyMessage: String {
        var parts = [assessment.summary]
        if !assessment.notes.isEmpty {
            parts.append(assessment.notes.joined(separator: " "))
        }
        switch assessment.verdict {
        case .unknown:
            parts.append("Connect the plotter, then choose Check machine.")
        case .compatible:
            parts.append("Next: in Move & calibrate, pick 10 mm and jog once to confirm direction.")
        case .caution, .incompatibleHint:
            parts.append("Next: in Move & calibrate, jog 10 mm carefully. Use Emergency Stop if it runs away.")
        }
        return parts.joined(separator: " ")
    }

    private var tone: HelpTone {
        switch assessment.verdict {
        case .compatible: return .ok
        case .caution: return .caution
        case .incompatibleHint: return .danger
        case .unknown: return .info
        }
    }
}
