import Foundation

/// The one-pass handwriting, script and print fonts: the EMS single-line fonts from
/// https://gitlab.com/oskay/svg-fonts, shipped unchanged in `HandFonts/` under the
/// SIL Open Font License 1.1. Each file carries its own credit and licence notice.
public enum HandFonts {
    public struct Entry: Sendable, Equatable {
        /// The font's own name, as in its file. Stored in `TextBoxStyle.fontName`.
        public let name: String
        /// The file in `HandFonts/`, without `.svg`.
        public let file: String
        public let displayName: String
        public let summary: String
        public let category: StrokeFont.Category
        /// The open font this one was drawn from, and who designed that font.
        public let derivedFrom: String
        public let designer: String
    }

    public static let entries: [Entry] = [
        entry("Casual Hand", "CasualHand", .handwriting, "Quick, upright everyday handwriting.",
              "Covered By Your Grace", "Kimberly Geswein"),
        entry("Tech", "Tech", .handwriting, "Neat capitals-and-small-letters hand, like a drawing note.",
              "Architects Daughter", "Kimberly Geswein"),
        entry("Pancakes", "Pancakes", .handwriting, "Round, friendly printing.",
              "Short Stack", "James Grieshaber, Typeco"),
        entry("Delight", "Delight", .handwriting, "Soft, clear letters that stay easy to read.",
              "Delius", "Natalia Raices"),
        entry("Neato", "Neato", .handwriting, "Narrow, slanted quick writing.",
              "Bad Script", "Roman Shchyukin, Gaslight"),
        entry("Pepita", "Pepita", .handwriting, "Loose, flowing personal handwriting.",
              "Pecita", "Philippe Cochy"),
        entry("Bird", "Bird", .handwriting, "Tall, lightly slanted pen writing.",
              "Bilbo", "Rob Leuschke, TypeSETit"),
        entry("Felix", "Felix", .handwriting, "Slanted italic hand with a calligraphy feel.",
              "Felipa", "Fontstage"),
        entry("Elfin", "Elfin", .handwriting, "Playful, bouncy letters for cards.",
              "Mountains of Christmas", "Crystal Kluge, Tart Workshop"),
        entry("Little Princess", "LittlePrincess", .handwriting, "Storybook letters with curls.",
              "Princess Sofia", "Crystal Kluge, Tart Workshop"),

        entry("Allure", "Allure", .script, "Flowing joined script for names and greetings.",
              "Allura", "Rob Leuschke, TypeSETit"),
        entry("Brush", "Brush", .script, "Wide, sweeping script with large capitals.",
              "Alex Brush", "Rob Leuschke, TypeSETit"),
        entry("Capitol", "Capitol", .script, "Upright looped script, like a signature.",
              "Sacramento", "Brian J. Bonislawsky, Astigmatic One Eye Typographic Institute"),
        entry("Decorous Script", "DecorousScript", .script, "Formal, wide copperplate script.",
              "Petit Formal Script", "Impallari Type"),
        entry("Invite", "Invite", .script, "Light, slanted script for invitations.",
              "Tangerine", "Toshi Omagari"),
        entry("League", "League", .script, "Round, generous joined writing.",
              "League Script", "Haley Fiege, the League of Moveable Type"),
        entry("Qwandry", "Qwandry", .script, "Lively script with tall strokes.",
              "Qwigley", "Rob Leuschke, TypeSETit"),
        entry("Society", "Society", .script, "Fine signature script with large capitals.",
              "Mrs Saint Delafield", "Alejandro Paul, Sudtipos"),
        entry("Swiss", "Swiss", .script, "Narrow, elegant slanted script.",
              "Italianno", "Rob Leuschke, TypeSETit"),

        entry("Readability", "Readability", .print, "Plain one-pass letters for addresses and small text.",
              "Source Sans Pro-Light", "Paul D. Hunt, Adobe"),
        entry("Readability Italic", "ReadabilityItalic", .print, "The same plain letters, slanted.",
              "Source Sans Pro-Light", "Paul D. Hunt, Adobe"),
        entry("Herculean", "Herculean", .print, "Light, round letters with an Art Deco look.",
              "Poiret One", "Denis Masharov"),
        entry("Nixish", "Nixish", .print, "Thin typewriter-style letters with serifs.",
              "Nixie One", "Jovanny Lemonad"),
    ]

    static let all: [StrokeFont] = entries.map { entry in
        StrokeFont(
            id: entry.name,
            displayName: entry.displayName,
            summary: entry.summary,
            category: entry.category,
            naturalLetterSpacingEm: 0,
            usesCapitalsForLowercase: false,
            source: StrokeFont.Source { letters(file: entry.file) }
        )
    }

    /// Must be shown wherever these fonts are distributed, including in the app.
    public static let acknowledgement = """
    The handwriting, script and print letterings are the EMS single-line fonts, created \
    by Sheldon B. Michaels with SVG font conversion by Windell H. Oskay, and used under \
    the SIL Open Font License 1.1 (https://scripts.sil.org/OFL). Each is a derivative of \
    an open font by the designer named below.
    """

    /// One line per font: its name, the font it was drawn from, and that font's designer.
    public static var credits: [String] {
        entries.map { "\($0.name): from \($0.derivedFrom) by \($0.designer)." }
    }

    /// The SIL Open Font License, as shipped beside the font files.
    public static var licenceText: String? {
        guard let url = Bundle.module.url(forResource: "OFL", withExtension: "txt", subdirectory: "HandFonts"),
              let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The text of a font's file, or nil when the app was built without it.
    static func fileText(_ file: String) -> String? {
        guard let url = Bundle.module.url(forResource: file, withExtension: "svg", subdirectory: "HandFonts"),
              let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func letters(file: String) -> StrokeFont.Letters {
        guard let text = fileText(file), let parsed = SVGStrokeFont.parse(text) else { return .none }
        return SVGStrokeFont.letters(parsed)
    }

    private static func entry(
        _ displayName: String,
        _ file: String,
        _ category: StrokeFont.Category,
        _ summary: String,
        _ derivedFrom: String,
        _ designer: String
    ) -> Entry {
        Entry(
            name: "EMS \(displayName)",
            file: "EMS\(file)",
            displayName: displayName,
            summary: summary,
            category: category,
            derivedFrom: derivedFrom,
            designer: designer
        )
    }
}
