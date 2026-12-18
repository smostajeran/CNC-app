import Foundation

/// Gets words ready for the pen: a lettering has shapes for a limited set of
/// characters, and a pen cannot draw the rest.
public enum WriteText {
    public struct Plottable: Equatable, Sendable {
        /// The words as the pen will write them.
        public var text: String
        /// Characters the lettering has no shape for, left out, each listed once.
        public var dropped: [Character]
    }

    /// Stand-ins for marks many letterings lack.
    private static let standIns: [Character: String] = [
        "“": "\"", "”": "\"", "„": "\"", "«": "\"", "»": "\"", "″": "\"",
        "‘": "'", "’": "'", "‚": "'", "′": "'", "`": "'",
        "–": "-", "—": "-", "−": "-", "‐": "-", "‑": "-", "‒": "-", "―": "-",
        "…": "...", "•": "-", "·": "-", "‣": "-", "▪": "-", "●": "-", "◦": "-", "■": "-", "□": "-",
        "×": "x", "÷": "/", "©": "(c)", "®": "(R)", "™": "(TM)", "½": "1/2", "¼": "1/4", "¾": "3/4",
        "→": "->", "←": "<-", "≤": "<=", "≥": ">=", "≠": "!=", "≈": "~", "€": "EUR", "£": "GBP",
        "ß": "ss", "æ": "ae", "Æ": "AE", "œ": "oe", "Œ": "OE", "ø": "o", "Ø": "O",
    ]

    /// The text with every character the lettering lacks swapped for one it has, or
    /// left out and listed. A mark the lettering does have is kept as it is.
    public static func plottable(_ source: String, font: StrokeFont) -> Plottable {
        var dropped: [Character] = []
        var made = ""
        func has(_ text: String) -> Bool {
            text.allSatisfy { $0 == " " || font.hasGlyph(for: $0) }
        }
        for character in source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") {
            if character == "\n" {
                made.append("\n")
            } else if character == "\t" || character == "\u{00A0}" || character.isWhitespace {
                made.append(" ")
            } else if character.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .format }) {
                continue
            } else if font.hasGlyph(for: character) {
                made.append(character)
            } else if let standIn = standIns[character], has(standIn) {
                made += standIn
            } else if let plain = unaccented(character), has(plain) {
                made += plain
            } else if !dropped.contains(character) {
                dropped.append(character)
            }
        }
        return Plottable(text: ReadableText.tidyLines(made), dropped: dropped)
    }

    /// The letter without its accent, for a lettering that has only the plain letter.
    private static func unaccented(_ character: Character) -> String? {
        let plain = String(character).applyingTransform(.stripDiacritics, reverse: false) ?? ""
        return plain.isEmpty || plain == String(character) ? nil : plain
    }

    /// A model's reply as plain words: any Markdown it used anyway is taken out.
    public static func plain(reply: String) -> String {
        let lines = reply.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map { raw -> String in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if let heading = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                line.removeSubrange(heading)
            }
            if let quote = line.range(of: #"^>\s?"#, options: .regularExpression) {
                line.removeSubrange(quote)
            }
            if let bullet = line.range(of: #"^[*+•]\s+"#, options: .regularExpression) {
                line.replaceSubrange(bullet, with: "- ")
            }
            return line.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "*", with: "")
        }
        return ReadableText.tidyLines(lines.joined(separator: "\n"))
    }
}
