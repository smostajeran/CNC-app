import Foundation

public struct GCodeNormalizeResult: Equatable, Sendable {
    public var text: String
    public var substitutions: Int

    public init(text: String, substitutions: Int) {
        self.text = text
        self.substitutions = substitutions
    }
}

/// Rewrites common servo/laser pen commands into motor-Z moves for TA-4 style machines.
public enum GCodeNormalizer {
    /// Maps `M3`/`M03`/`SM03` → pen down, `M5`/`M05` → pen up.
    public static func normalizePenCommands(_ text: String, profile: MachineProfile) -> GCodeNormalizeResult {
        var out: [String] = []
        var subs = 0
        var absolute = true
        var metric = true
        var feedPerMinute = true
        var activeMetricFeed: String?
        let drawFeed = String(format: "F%.3f", profile.drawFeed)
        // The pen lands slowly; the last line is a move of no length that puts the
        // drawing feed back for the strokes that follow without one of their own.
        let penDown = (profile.penLanding(to: profile.penDownZ, drawFeed: profile.drawFeed)
            + [String(format: "G1 Z%.3f %@", profile.penDownZ, drawFeed)]).joined(separator: "\n")
        let penUp = String(format: "G0 Z%.3f", profile.penUpZ)

        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            let code = GCodeStreamer.sanitizeLine(line).uppercased().filter { !$0.isWhitespace }
            // Some exporters use SM03 for the otherwise standard M03.
            let command = code.hasPrefix("SM03") ? String(code.dropFirst()) : code
            guard let words = GCodeParser.words(in: command) else {
                out.append(line)
                continue
            }

            for word in words where word.letter == "G" {
                switch (word.value * 10).rounded() {
                case 900: absolute = true
                case 910: absolute = false
                case 210: metric = true
                case 200: metric = false
                case 940: feedPerMinute = true
                case 930: feedPerMinute = false
                default: break
                }
            }
            let inheritedFeed = activeMetricFeed
            let feed = words.firstIndex { $0.letter == "F" }
            let setsFeed = feed.map { words[$0].value > 0 } ?? false
            // Preserve the exact coordinate and feed literals without rounding.
            let boundaries = command.indices.filter { command[$0].isLetter } + [command.endIndex]
            let literals = zip(boundaries, boundaries.dropFirst()).map { command[$0..<$1] }
            if let feed {
                activeMetricFeed = metric && feedPerMinute && setsFeed ? String(literals[feed]) : nil
            }

            let penWords = words.indices.filter {
                let word = words[$0]
                return word.letter == "M" && (word.value == 3 || word.value == 5)
            }
            guard absolute, metric, feedPerMinute, penWords.count == 1, let pen = penWords.first,
                  words.filter({ $0.letter == "S" }).count <= 1 else {
                out.append(line)
                continue
            }

            let remaining = words.indices.filter { $0 != pen && words[$0].letter != "S" }
            let letters = remaining.map { words[$0].letter }
            let hasXY = letters.contains("X") || letters.contains("Y")
            let lowering = words[pen].value == 3
            let motion = remaining.first(where: { words[$0].letter == "G" }).map { words[$0].value }
            // Keeping the original command makes preflight reject blocks whose meaning
            // would change when the Z move is inserted, such as a pen-down rapid or mixed axes.
            guard letters.allSatisfy({ "NGXYF".contains($0) }), Set(letters).count == letters.count,
                  motion == nil || motion == 0 || motion == 1,
                  !hasXY || motion != nil,
                  !hasXY || !lowering || motion != 0,
                  feed == nil || setsFeed,
                  !hasXY || motion != 1 || inheritedFeed != nil || setsFeed else {
                out.append(line)
                continue
            }

            out.append(lowering ? penDown : penUp)
            var motionWords = remaining.map { String(literals[$0]) }
            if lowering, !setsFeed {
                if hasXY, let inheritedFeed {
                    motionWords.append(inheritedFeed)
                } else {
                    activeMetricFeed = drawFeed
                }
            }
            if !motionWords.isEmpty { out.append(motionWords.joined(separator: " ")) }
            subs += 1
        }

        return GCodeNormalizeResult(text: out.joined(separator: "\n"), substitutions: subs)
    }
}
