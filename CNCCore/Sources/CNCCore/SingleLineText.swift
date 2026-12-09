import Foundation

/// Single-line (stroke font) text for writing-machine jobs.
public enum SingleLineText {
    public static func plotJob(
        text: String,
        heightMm: Double = 12,
        origin: PlotPoint = PlotPoint(x: 10, y: 100),
        letterSpacing: Double = 0.2,
        wordSpacingExtraEm: Double = 0,
        font: StrokeFont = StrokeFontLibrary.penliftStick
    ) -> PlotJob {
        let scale = heightMm / 1.0
        var commands: [PlotCommand] = []
        var cursorX = origin.x
        var baseline = origin.y
        let lineAdvance = heightMm * (font.ascentEm + 0.2 + font.descentEm)

        for ch in text {
            if ch == "\n" {
                cursorX = origin.x
                baseline -= lineAdvance
                continue
            }
            if ch == " " {
                cursorX += scale * (font.spaceAdvance + letterSpacing + wordSpacingExtraEm)
                continue
            }
            guard let glyph = font.glyph(for: ch) else {
                cursorX += scale * (font.spaceAdvance + letterSpacing)
                continue
            }
            for stroke in glyph.strokes {
                guard let first = stroke.first else { continue }
                commands.append(.move(PlotPoint(x: cursorX + first.x * scale, y: baseline + first.y * scale)))
                for p in stroke.dropFirst() {
                    commands.append(.line(PlotPoint(x: cursorX + p.x * scale, y: baseline + p.y * scale)))
                }
            }
            cursorX += scale * (glyph.advance + letterSpacing)
        }
        return PlotJob(commands: commands)
    }

    public static func gcode(
        text: String,
        profile: MachineProfile,
        heightMm: Double = 12,
        origin: PlotPoint = PlotPoint(x: 10, y: 100),
        handwriting: HandwritingConfig? = .ballpointNeat
    ) -> String {
        let job = plotJob(text: text, heightMm: heightMm, origin: origin)
        if let handwriting {
            return HandwritingSimulator.gcode(job: job, profile: profile, config: handwriting)
        }
        return SVGToGCode.gcode(from: job, profile: profile)
    }

    /// Em-unit advance width for a character. Missing glyphs return `nil`.
    public static func glyphAdvance(
        for character: Character,
        font: StrokeFont = StrokeFontLibrary.penliftStick
    ) -> Double? {
        if character == " " { return font.spaceAdvance }
        if character == "\n" || character == "\t" { return 0 }
        return font.glyph(for: character)?.advance
    }

    public static func hasGlyph(
        for character: Character,
        font: StrokeFont = StrokeFontLibrary.penliftStick
    ) -> Bool {
        font.hasGlyph(for: character)
    }

    /// Width in mm of a single line (no wrapping).
    public static func measureWidthMm(
        _ text: String,
        heightMm: Double,
        letterSpacing: Double = 0.2,
        wordSpacingExtraEm: Double = 0,
        font: StrokeFont = StrokeFontLibrary.penliftStick
    ) -> Double {
        let scale = heightMm / 1.0
        var width = 0.0
        for ch in text {
            if ch == " " {
                width += scale * (font.spaceAdvance + letterSpacing + wordSpacingExtraEm)
                continue
            }
            let advance = glyphAdvance(for: ch, font: font) ?? font.spaceAdvance
            width += scale * (advance + letterSpacing)
        }
        return width
    }
}
