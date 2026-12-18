import Foundation

/// How a piece of writing looks on the sheet.
public struct WriteStyle: Equatable, Sendable {
    public enum Size: String, CaseIterable, Sendable, Identifiable {
        case small, medium, large

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .small: return "Small"
            case .medium: return "Medium"
            case .large: return "Large"
            }
        }

        /// The height of a capital letter.
        public var letterMm: Double {
            switch self {
            case .small: return 3.5
            case .medium: return 4.5
            case .large: return 6.5
            }
        }
    }

    public static let defaultFontName = "EMS Casual Hand"

    /// A lettering from `StrokeFontLibrary`, by the name a text box stores.
    public var fontName: String
    public var size: Size
    /// Clear paper kept on every side of the writing.
    public var marginMm: Double

    public init(fontName: String = WriteStyle.defaultFontName, size: Size = .medium, marginMm: Double = 12) {
        self.fontName = fontName
        self.size = size
        self.marginMm = max(0, marginMm)
    }

    public var font: StrokeFont { StrokeFontLibrary.resolve(fontName) }

    /// The text box settings that give this look: lines set like ruled paper, from the left.
    public var textBox: TextBoxStyle {
        let letter = size.letterMm
        var style = TextBoxStyle(fontSizeMm: letter, heightMode: .automatic)
        style.fontName = fontName
        style.letterSpacingEm = font.naturalLetterSpacingEm
        style.alignment = .left
        style.lineSpacingMm = letter * 0.7
        style.paragraphSpacingMm = letter * 0.6
        style.paddingMm = 0
        return style
    }
}

/// Lays writing out on sheets of paper: as much as fits on one, then on to the next.
public enum WriteLayout {
    /// One word of the text, and whether a new paragraph starts at it.
    private struct Word {
        var text: Substring
        var startsParagraph: Bool
    }

    /// The text divided into sheets. A sheet takes as many whole words as fit inside
    /// the margins; nothing is dropped and nothing is repeated.
    public static func sheets(_ text: String, on format: PageFormat, style: WriteStyle) -> [String] {
        var words: [Word] = []
        for line in text.split(whereSeparator: \.isNewline) {
            for (index, word) in line.split(whereSeparator: { $0 == " " || $0 == "\t" }).enumerated() {
                words.append(Word(text: word, startsParagraph: index == 0))
            }
        }
        guard !words.isEmpty else { return [] }

        let width = max(1, format.widthMm - 2 * style.marginMm)
        let room = max(1, format.heightMm - 2 * style.marginMm)
        let box = style.textBox
        func joined(_ range: Range<Int>) -> String {
            var made = ""
            for index in range {
                if index > range.lowerBound { made += words[index].startsParagraph ? "\n" : " " }
                made += words[index].text
            }
            return made
        }
        func fits(_ range: Range<Int>) -> Bool {
            TextLayoutEngine.layout(text: joined(range), boxWidthMm: width, boxHeightMm: 1_000_000, style: box)
                .contentHeightMm <= room
        }

        var sheets: [String] = []
        var start = 0
        while start < words.count {
            // Widen until it no longer fits, then close in on the last word that does.
            var fitting = start + 1
            var step = 32
            var over = words.count + 1
            while fitting < words.count {
                let next = min(words.count, fitting + step)
                if fits(start..<next) {
                    fitting = next
                    step *= 2
                } else {
                    over = next
                    break
                }
            }
            while over <= words.count, over - fitting > 1 {
                let middle = (fitting + over) / 2
                if fits(start..<middle) { fitting = middle } else { over = middle }
            }
            sheets.append(joined(start..<fitting))
            start = fitting
        }
        return sheets
    }

    private static let sample = Array(
        repeating: "The quick brown fox jumps over the lazy dog and then sits by the river to watch "
            + "the boats go by until evening comes and it is time to walk home again.",
        count: 60
    ).joined(separator: " ")

    /// About how many words of ordinary English fill one sheet.
    public static func wordsPerSheet(on format: PageFormat, style: WriteStyle) -> Int {
        let first = sheets(sample, on: format, style: style).first ?? ""
        return first.split(separator: " ").count
    }

    /// One sheet's writing as a text box that starts at the top left margin and grows
    /// down the sheet as far as its words need.
    public static func element(
        _ text: String, name: String, on page: PageDocument, layerID: UUID, style: WriteStyle
    ) -> PageElement {
        let format = page.format
        return PageElement(
            name: name,
            kind: .textBox(text: text, style: style.textBox),
            xMm: style.marginMm,
            yMm: format.heightMm - style.marginMm,
            widthMm: max(1, format.widthMm - 2 * style.marginMm),
            heightMm: style.size.letterMm * 2,
            anchor: .topLeft,
            layerID: layerID,
            zOrder: DesignStudio.nextZOrder(in: page)
        )
    }
}
