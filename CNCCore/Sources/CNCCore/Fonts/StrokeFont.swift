import Foundation

/// A single-stroke font: every letter is a set of pen paths, not a filled outline, so a
/// plotter writes it in one pass.
///
/// Glyphs are in em units. The baseline is y = 0 and a capital letter is 1.0 tall, so a
/// text height in millimetres is the height of a capital letter.
public struct StrokeFont: Sendable, Identifiable, Equatable {
    public struct Glyph: Sendable, Equatable {
        public var advance: Double
        public var strokes: [[PlotPoint]]

        public init(advance: Double, strokes: [[PlotPoint]]) {
            self.advance = advance
            self.strokes = strokes
        }
    }

    /// How a font picker groups the fonts.
    public enum Category: String, Sendable, CaseIterable {
        /// Unjoined writing, as with a pen held in the hand.
        case handwriting
        /// Joined, slanted writing.
        case script
        /// Plain upright letters.
        case print
        /// The Hershey letterings and the stick font.
        case classic

        public var title: String {
            switch self {
            case .handwriting: return "Handwriting"
            case .script: return "Script"
            case .print: return "Print"
            case .classic: return "Classic"
            }
        }
    }

    /// Everything read from a font's data: its letters and what is measured from them.
    struct Letters: Sendable {
        var glyphs: [Character: Glyph]
        var spaceAdvance: Double
        var ascentEm: Double
        var descentEm: Double

        static let none = Letters(glyphs: [:], spaceAdvance: 0.5, ascentEm: 1, descentEm: 0)
    }

    /// Reads a font's letters the first time they are needed, so a font that is never
    /// used costs nothing.
    final class Source: @unchecked Sendable {
        private let lock = NSLock()
        private var letters: Letters?
        private let read: @Sendable () -> Letters

        init(_ read: @escaping @Sendable () -> Letters) {
            self.read = read
        }

        var value: Letters {
            lock.lock()
            defer { lock.unlock() }
            if let letters { return letters }
            let made = read()
            letters = made
            return made
        }
    }

    /// The name stored in `TextBoxStyle.fontName`.
    public let id: String
    /// Short name for a font picker.
    public let displayName: String
    public let summary: String
    public let category: Category
    /// Extra space between letters that suits the font. Fonts whose letters join need 0.
    public let naturalLetterSpacingEm: Double
    /// A font without lowercase forms draws them from its capitals.
    let usesCapitalsForLowercase: Bool
    private let source: Source

    init(
        id: String,
        displayName: String,
        summary: String,
        category: Category,
        naturalLetterSpacingEm: Double,
        usesCapitalsForLowercase: Bool,
        source: Source
    ) {
        self.id = id
        self.displayName = displayName
        self.summary = summary
        self.category = category
        self.naturalLetterSpacingEm = naturalLetterSpacingEm
        self.usesCapitalsForLowercase = usesCapitalsForLowercase
        self.source = source
    }

    var glyphs: [Character: Glyph] { source.value.glyphs }
    public var spaceAdvance: Double { source.value.spaceAdvance }
    /// How far letters reach above the baseline. 1 for a font whose tallest letters are
    /// its capitals; more for handwriting with tall loops and flourishes.
    public var ascentEm: Double { source.value.ascentEm }
    /// How far letters reach below the baseline.
    public var descentEm: Double { source.value.descentEm }

    public static func == (lhs: StrokeFont, rhs: StrokeFont) -> Bool {
        lhs.id == rhs.id
    }

    public func glyph(for character: Character) -> Glyph? {
        let glyphs = self.glyphs
        if let glyph = glyphs[character] { return glyph }
        guard usesCapitalsForLowercase, let upper = character.uppercased().first else { return nil }
        return glyphs[upper]
    }

    public func hasGlyph(for character: Character) -> Bool {
        if character == " " || character == "\n" || character == "\t" { return true }
        return glyph(for: character) != nil
    }

    /// Characters the font can draw, in ASCII order. For showing what a font covers.
    public var supportedCharacters: [Character] {
        glyphs.keys.sorted()
    }
}

/// The single-stroke fonts built into Penlift.
public enum StrokeFontLibrary {
    public static let defaultFontName = "Penlift Stick"

    /// The original Penlift letters: straight strokes, capitals and small capitals.
    public static let penliftStick = StrokeFont(
        id: defaultFontName,
        displayName: "Stick",
        summary: "Plain straight strokes. Fastest to plot.",
        category: .classic,
        naturalLetterSpacingEm: 0.15,
        usesCapitalsForLowercase: true,
        source: StrokeFont.Source {
            StrokeFont.Letters(glyphs: PenliftStickGlyphs.make(), spaceAdvance: 0.5, ascentEm: 1, descentEm: 0)
        }
    )

    public static let sans = hershey(
        "Hershey Sans", "Sans", "Clean, rounded letters for most things.", HersheyFontData.sans
    )
    public static let sansBold = hershey(
        "Hershey Sans Bold", "Sans bold", "Double-stroked letters for headings.", HersheyFontData.sansBold
    )
    public static let serif = hershey(
        "Hershey Serif", "Serif", "Book-style letters with serifs.", HersheyFontData.serif
    )
    public static let serifItalic = hershey(
        "Hershey Serif Italic", "Serif italic", "Slanted book-style letters.", HersheyFontData.serifItalic
    )
    public static let script = hershey(
        "Hershey Script", "Script", "Joined handwriting for cards and names.", HersheyFontData.script
    )
    public static let scriptBold = hershey(
        "Hershey Script Bold", "Script bold", "Joined handwriting with heavier strokes.", HersheyFontData.scriptBold
    )
    public static let cursive = hershey(
        "Hershey Cursive", "Cursive", "Light, upright joined writing.", HersheyFontData.cursive
    )
    public static let gothic = hershey(
        "Hershey Gothic", "Gothic", "Blackletter for certificates and titles.", HersheyFontData.gothic
    )

    /// The Hershey letterings and the stick font.
    public static let classic: [StrokeFont] = [
        sans, sansBold, serif, serifItalic, script, scriptBold, cursive, gothic, penliftStick,
    ]

    /// Every font, the one-pass handwriting first.
    public static let all: [StrokeFont] = HandFonts.all + classic

    public static func fonts(in category: StrokeFont.Category) -> [StrokeFont] {
        all.filter { $0.category == category }
    }

    private static let byName: [String: StrokeFont] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.id, $0) }
    )

    /// The font with this name, or nil when Penlift does not have it.
    public static func font(named name: String) -> StrokeFont? {
        byName[name]
    }

    /// The font with this name. A name Penlift does not know draws in the stick font;
    /// `PageComposer` reports that as a warning.
    public static func resolve(_ name: String) -> StrokeFont {
        byName[name] ?? penliftStick
    }

    /// Must be shown wherever the Hershey font data is distributed, including in the app.
    public static let hersheyAcknowledgement = """
    The Hershey Fonts were originally created by Dr. A. V. Hershey while working at the \
    U. S. National Bureau of Standards. The format of the font data was originally created \
    by James Hurt, Cognition, Inc., 900 Technology Park Drive, Billerica, MA 01821 \
    (mit-eddie!ci-dandelion!hurt).
    """

    /// Height of a Hershey capital letter in the font's own units.
    private static let hersheyCapHeight = 21.0
    /// The baseline's y in Hershey units, which grow downward from the letter R's centre.
    private static let hersheyBaseline = 9.0

    private static func hershey(
        _ id: String,
        _ displayName: String,
        _ summary: String,
        _ data: [String]
    ) -> StrokeFont {
        StrokeFont(
            id: id,
            displayName: displayName,
            summary: summary,
            category: .classic,
            naturalLetterSpacingEm: 0,
            usesCapitalsForLowercase: false,
            source: StrokeFont.Source { hersheyLetters(data) }
        )
    }

    private static func hersheyLetters(_ data: [String]) -> StrokeFont.Letters {
        var glyphs: [Character: StrokeFont.Glyph] = [:]
        var spaceAdvance = 0.6
        var descent = 0.0
        for (index, encoded) in data.enumerated() {
            guard let scalar = Unicode.Scalar(UInt32(32 + index)) else { continue }
            let character = Character(scalar)
            let glyph = decodeHershey(encoded)
            if character == " " {
                spaceAdvance = glyph.advance
                continue
            }
            glyphs[character] = glyph
            if character.isLowercase {
                for stroke in glyph.strokes {
                    for point in stroke {
                        descent = max(descent, -point.y)
                    }
                }
            }
        }
        return StrokeFont.Letters(glyphs: glyphs, spaceAdvance: spaceAdvance, ascentEm: 1, descentEm: descent)
    }

    private static func decodeHershey(_ encoded: String) -> StrokeFont.Glyph {
        let values = encoded.unicodeScalars.map { Double($0.value) - 82 }
        guard values.count >= 2 else { return StrokeFont.Glyph(advance: 0.5, strokes: []) }
        let left = values[0]
        let right = values[1]
        var strokes: [[PlotPoint]] = []
        var current: [PlotPoint] = []
        var index = 2
        while index + 1 < values.count {
            let x = values[index]
            let y = values[index + 1]
            index += 2
            // " R" lifts the pen: a space is -50, far outside any letter.
            if x == -50, y == 0 {
                if current.count > 1 { strokes.append(current) }
                current = []
                continue
            }
            current.append(PlotPoint(
                x: (x - left) / hersheyCapHeight,
                y: (hersheyBaseline - y) / hersheyCapHeight
            ))
        }
        if current.count > 1 { strokes.append(current) }
        return StrokeFont.Glyph(advance: (right - left) / hersheyCapHeight, strokes: strokes)
    }
}

enum PenliftStickGlyphs {
    static func make() -> [Character: StrokeFont.Glyph] {
        typealias Glyph = StrokeFont.Glyph
        func p(_ x: Double, _ y: Double) -> PlotPoint { PlotPoint(x: x, y: y) }
        var g: [Character: Glyph] = [:]

        g["A"] = Glyph(advance: 0.7, strokes: [[p(0, 0), p(0.35, 1), p(0.7, 0)], [p(0.15, 0.4), p(0.55, 0.4)]])
        g["B"] = Glyph(advance: 0.6, strokes: [[p(0, 0), p(0, 1), p(0.4, 1), p(0.55, 0.85), p(0.55, 0.6), p(0.4, 0.5), p(0, 0.5)], [p(0.4, 0.5), p(0.6, 0.35), p(0.6, 0.15), p(0.4, 0), p(0, 0)]])
        g["C"] = Glyph(advance: 0.65, strokes: [[p(0.6, 0.85), p(0.35, 1), p(0.1, 0.85), p(0, 0.5), p(0.1, 0.15), p(0.35, 0), p(0.6, 0.15)]])
        g["D"] = Glyph(advance: 0.65, strokes: [[p(0, 0), p(0, 1), p(0.35, 1), p(0.6, 0.75), p(0.6, 0.25), p(0.35, 0), p(0, 0)]])
        g["E"] = Glyph(advance: 0.55, strokes: [[p(0.55, 1), p(0, 1), p(0, 0), p(0.55, 0)], [p(0, 0.5), p(0.4, 0.5)]])
        g["F"] = Glyph(advance: 0.55, strokes: [[p(0, 0), p(0, 1), p(0.55, 1)], [p(0, 0.5), p(0.4, 0.5)]])
        g["G"] = Glyph(advance: 0.7, strokes: [[p(0.65, 0.85), p(0.35, 1), p(0.1, 0.85), p(0, 0.5), p(0.1, 0.15), p(0.35, 0), p(0.65, 0.15), p(0.65, 0.45), p(0.4, 0.45)]])
        g["H"] = Glyph(advance: 0.65, strokes: [[p(0, 0), p(0, 1)], [p(0.65, 0), p(0.65, 1)], [p(0, 0.5), p(0.65, 0.5)]])
        g["I"] = Glyph(advance: 0.25, strokes: [[p(0.12, 0), p(0.12, 1)]])
        g["J"] = Glyph(advance: 0.5, strokes: [[p(0.45, 1), p(0.45, 0.25), p(0.3, 0), p(0.1, 0), p(0, 0.2)]])
        g["K"] = Glyph(advance: 0.6, strokes: [[p(0, 0), p(0, 1)], [p(0.55, 1), p(0, 0.5), p(0.6, 0)]])
        g["L"] = Glyph(advance: 0.55, strokes: [[p(0, 1), p(0, 0), p(0.55, 0)]])
        g["M"] = Glyph(advance: 0.8, strokes: [[p(0, 0), p(0, 1), p(0.4, 0.45), p(0.8, 1), p(0.8, 0)]])
        g["N"] = Glyph(advance: 0.65, strokes: [[p(0, 0), p(0, 1), p(0.65, 0), p(0.65, 1)]])
        g["O"] = Glyph(advance: 0.7, strokes: [[p(0.35, 0), p(0.1, 0.15), p(0, 0.5), p(0.1, 0.85), p(0.35, 1), p(0.6, 0.85), p(0.7, 0.5), p(0.6, 0.15), p(0.35, 0)]])
        g["P"] = Glyph(advance: 0.55, strokes: [[p(0, 0), p(0, 1), p(0.4, 1), p(0.55, 0.85), p(0.55, 0.6), p(0.4, 0.45), p(0, 0.45)]])
        g["Q"] = Glyph(advance: 0.7, strokes: [[p(0.35, 0), p(0.1, 0.15), p(0, 0.5), p(0.1, 0.85), p(0.35, 1), p(0.6, 0.85), p(0.7, 0.5), p(0.6, 0.15), p(0.35, 0)], [p(0.4, 0.3), p(0.7, 0)]])
        g["R"] = Glyph(advance: 0.6, strokes: [[p(0, 0), p(0, 1), p(0.4, 1), p(0.55, 0.85), p(0.55, 0.6), p(0.4, 0.45), p(0, 0.45)], [p(0.3, 0.45), p(0.6, 0)]])
        g["S"] = Glyph(advance: 0.55, strokes: [[p(0.5, 0.85), p(0.3, 1), p(0.1, 0.9), p(0.1, 0.7), p(0.45, 0.45), p(0.5, 0.25), p(0.35, 0), p(0.1, 0.1)]])
        g["T"] = Glyph(advance: 0.65, strokes: [[p(0, 1), p(0.65, 1)], [p(0.325, 1), p(0.325, 0)]])
        g["U"] = Glyph(advance: 0.65, strokes: [[p(0, 1), p(0, 0.25), p(0.15, 0), p(0.5, 0), p(0.65, 0.25), p(0.65, 1)]])
        g["V"] = Glyph(advance: 0.7, strokes: [[p(0, 1), p(0.35, 0), p(0.7, 1)]])
        g["W"] = Glyph(advance: 0.9, strokes: [[p(0, 1), p(0.2, 0), p(0.45, 0.7), p(0.7, 0), p(0.9, 1)]])
        g["X"] = Glyph(advance: 0.65, strokes: [[p(0, 1), p(0.65, 0)], [p(0.65, 1), p(0, 0)]])
        g["Y"] = Glyph(advance: 0.65, strokes: [[p(0, 1), p(0.325, 0.5), p(0.65, 1)], [p(0.325, 0.5), p(0.325, 0)]])
        g["Z"] = Glyph(advance: 0.6, strokes: [[p(0, 1), p(0.6, 1), p(0, 0), p(0.6, 0)]])

        for (ch, glyph) in Array(g) {
            guard let lowerChar = ch.lowercased().first, lowerChar != ch else { continue }
            // Lowercase is the capital drawn smaller.
            g[lowerChar] = Glyph(
                advance: glyph.advance * 0.9,
                strokes: glyph.strokes.map { stroke in
                    stroke.map { PlotPoint(x: $0.x * 0.9, y: $0.y * 0.75) }
                }
            )
        }

        g["0"] = Glyph(advance: 0.6, strokes: [[p(0.3, 0), p(0.05, 0.2), p(0.05, 0.8), p(0.3, 1), p(0.55, 0.8), p(0.55, 0.2), p(0.3, 0)]])
        g["1"] = Glyph(advance: 0.35, strokes: [[p(0.05, 0.8), p(0.2, 1), p(0.2, 0)]])
        g["2"] = Glyph(advance: 0.55, strokes: [[p(0.05, 0.8), p(0.25, 1), p(0.5, 0.8), p(0.5, 0.6), p(0.05, 0), p(0.55, 0)]])
        g["3"] = Glyph(advance: 0.55, strokes: [[p(0.05, 1), p(0.5, 1), p(0.25, 0.55), p(0.5, 0.35), p(0.5, 0.15), p(0.25, 0), p(0.05, 0.15)]])
        g["4"] = Glyph(advance: 0.6, strokes: [[p(0.45, 0), p(0.45, 1), p(0.05, 0.4), p(0.55, 0.4)]])
        g["5"] = Glyph(advance: 0.55, strokes: [[p(0.5, 1), p(0.1, 1), p(0.05, 0.55), p(0.4, 0.55), p(0.55, 0.35), p(0.5, 0.1), p(0.25, 0), p(0.05, 0.15)]])
        g["6"] = Glyph(advance: 0.55, strokes: [[p(0.45, 1), p(0.15, 0.85), p(0.05, 0.4), p(0.2, 0), p(0.45, 0.1), p(0.5, 0.35), p(0.35, 0.55), p(0.1, 0.45)]])
        g["7"] = Glyph(advance: 0.55, strokes: [[p(0.05, 1), p(0.55, 1), p(0.2, 0)]])
        g["8"] = Glyph(advance: 0.55, strokes: [[p(0.275, 0.55), p(0.05, 0.7), p(0.05, 0.9), p(0.275, 1), p(0.5, 0.9), p(0.5, 0.7), p(0.275, 0.55), p(0.05, 0.35), p(0.05, 0.1), p(0.275, 0), p(0.5, 0.1), p(0.5, 0.35), p(0.275, 0.55)]])
        g["9"] = Glyph(advance: 0.55, strokes: [[p(0.1, 0), p(0.4, 0.15), p(0.5, 0.6), p(0.35, 1), p(0.1, 0.9), p(0.05, 0.65), p(0.2, 0.45), p(0.45, 0.55)]])

        g["."] = Glyph(advance: 0.25, strokes: [[p(0.1, 0), p(0.15, 0.05), p(0.1, 0.1), p(0.05, 0.05), p(0.1, 0)]])
        g[","] = Glyph(advance: 0.25, strokes: [[p(0.15, 0.1), p(0.1, 0), p(0.05, -0.15)]])
        g["-"] = Glyph(advance: 0.45, strokes: [[p(0.05, 0.5), p(0.4, 0.5)]])
        g["'"] = Glyph(advance: 0.2, strokes: [[p(0.1, 1), p(0.1, 0.75)]])
        g["?"] = Glyph(advance: 0.5, strokes: [[p(0.05, 0.8), p(0.2, 1), p(0.4, 0.85), p(0.25, 0.55)], [p(0.25, 0.15), p(0.25, 0.05)]])
        g["!"] = Glyph(advance: 0.2, strokes: [[p(0.1, 1), p(0.1, 0.3)], [p(0.1, 0.1), p(0.1, 0)]])
        g[":"] = Glyph(advance: 0.2, strokes: [[p(0.1, 0.7), p(0.1, 0.6)], [p(0.1, 0.2), p(0.1, 0.1)]])
        g["/"] = Glyph(advance: 0.45, strokes: [[p(0.4, 1), p(0.05, 0)]])

        return g
    }
}
