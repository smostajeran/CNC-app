import XCTest
@testable import CNCCore

final class HandFontTests: XCTestCase {
    private let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

    func testEveryFontFileIsReadWhole() throws {
        XCTAssertEqual(HandFonts.entries.count, 23)
        for entry in HandFonts.entries {
            let text = try XCTUnwrap(HandFonts.fileText(entry.file), "\(entry.file).svg is not in the bundle")
            let parsed = try XCTUnwrap(SVGStrokeFont.parse(text), entry.file)
            XCTAssertEqual(parsed.family, entry.name)
            XCTAssertEqual(parsed.unreadable, [], "\(entry.name) has glyphs this reader cannot follow")
            XCTAssertGreaterThan(parsed.glyphs.count, 200, entry.name)
            XCTAssertNotNil(parsed.spaceAdvance, entry.name)
        }
    }

    func testCreditsMatchTheFontFiles() throws {
        for entry in HandFonts.entries {
            let text = try XCTUnwrap(HandFonts.fileText(entry.file))
            func field(_ name: String) -> String? {
                text.components(separatedBy: "\n")
                    .first { $0.hasPrefix(name + ":") }
                    .map { String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) }
            }
            XCTAssertEqual(field("Font name"), entry.name)
            XCTAssertEqual(field("A derivative of"), entry.derivedFrom, entry.name)
            XCTAssertTrue(field("Designer")?.hasPrefix(entry.designer) ?? false, entry.name)
            XCTAssertEqual(field("License"), "SIL Open Font License http://scripts.sil.org/OFL", entry.name)
            XCTAssertEqual(field("Created by"), "Sheldon B. Michaels", entry.name)
        }
        XCTAssertEqual(HandFonts.credits.count, HandFonts.entries.count)
        XCTAssertTrue(HandFonts.licenceText?.contains("SIL OPEN FONT LICENSE Version 1.1") ?? false)
    }

    func testFontsAreInTheLibraryByCategory() {
        XCTAssertEqual(StrokeFontLibrary.all.count, 32)
        XCTAssertEqual(StrokeFontLibrary.fonts(in: .handwriting).count, 10)
        XCTAssertEqual(StrokeFontLibrary.fonts(in: .script).count, 9)
        XCTAssertEqual(StrokeFontLibrary.fonts(in: .print).count, 4)
        XCTAssertEqual(StrokeFontLibrary.fonts(in: .classic).count, 9)
        XCTAssertEqual(StrokeFontLibrary.font(named: "EMS Casual Hand")?.displayName, "Casual Hand")
        XCTAssertEqual(StrokeFontLibrary.resolve("EMS Allure").category, .script)
    }

    func testCapitalsAreAboutOneEmAndMetricsCoverTheLetters() {
        for font in HandFonts.all {
            let tops = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".compactMap { character in
                font.glyph(for: character)?.strokes.flatMap { $0.map(\.y) }.max()
            }.sorted()
            XCTAssertEqual(tops.count, 26, font.id)
            XCTAssertEqual(tops[13], 1, accuracy: 0.0001, "\(font.id) capital height")
            XCTAssertGreaterThanOrEqual(font.ascentEm, 1, font.id)
            XCTAssertLessThan(font.ascentEm, 2, font.id)
            XCTAssertGreaterThan(font.descentEm, 0.1, font.id)
            XCTAssertLessThan(font.descentEm, 1.2, font.id)
            XCTAssertGreaterThan(font.spaceAdvance, 0.1, font.id)
            for character in letters {
                let ys = font.glyph(for: character)?.strokes.flatMap { $0.map(\.y) } ?? []
                XCTAssertLessThanOrEqual(ys.max() ?? 0, font.ascentEm + 1e-9, "\(font.id) \(character)")
                XCTAssertGreaterThanOrEqual(ys.min() ?? 0, -font.descentEm - 1e-9, "\(font.id) \(character)")
            }
        }
    }

    func testAccentedLettersHaveShapes() {
        for font in HandFonts.all {
            XCTAssertEqual(
                TextLayoutEngine.missingGlyphs(in: "Café Zoë, Señor Müller: à bientôt! £5 €9", font: font),
                [], font.id
            )
        }
    }

    func testTextStaysInsideItsBox() {
        for font in HandFonts.all {
            var style = TextBoxStyle(fontSizeMm: 8, heightMode: .automatic)
            style.fontName = font.id
            style.letterSpacingEm = font.naturalLetterSpacingEm
            let layout = TextLayoutEngine.layout(
                text: "Thank you for the lovely gift\nBilly, Quentin & Yvonne",
                boxWidthMm: 120, boxHeightMm: 10, style: style
            )
            XCTAssertFalse(layout.overflows, font.id)
            XCTAssertEqual(layout.missingGlyphs, [], font.id)
            let job = TextLayoutEngine.plotJob(layout: layout, style: style)
            guard let bounds = job.drawBounds else { XCTFail("\(font.id) drew nothing"); continue }
            let boxHeight = layout.contentHeightMm + 2 * style.paddingMm
            XCTAssertGreaterThanOrEqual(bounds.minY, 0, "\(font.id) reaches below its box")
            XCTAssertLessThanOrEqual(bounds.maxY, boxHeight, "\(font.id) reaches above its box")
        }
    }

    func testFontsLoadQuickly() {
        let started = Date()
        var glyphs = 0
        for entry in HandFonts.entries {
            guard let text = HandFonts.fileText(entry.file), let parsed = SVGStrokeFont.parse(text) else { continue }
            glyphs += SVGStrokeFont.letters(parsed).glyphs.count
        }
        let seconds = Date().timeIntervalSince(started)
        print("hand fonts: \(glyphs) glyphs read in \(String(format: "%.3f", seconds)) s")
        XCTAssertLessThan(seconds, 5)
    }

    func testReaderHandlesPathForms() throws {
        let font = """
        <svg><defs><font id="T" horiz-adv-x="400"><font-face font-family="Test" units-per-em="1000"/>
        <glyph unicode=" " horiz-adv-x="300"/>
        <glyph unicode="A" horiz-adv-x="600" d="M 0 0 L 300 700 L 600 0 M 150 300 L 450 300"/>
        <glyph unicode="&#x42;" d="M0 0L0 1e+03M0 700C100 700 200 600 200 500"/>
        <glyph unicode="&amp;" d="m 10 10 l 20 0 l 0 20 z"/>
        <glyph unicode="fi" d="M 0 0 L 1 1"/>
        <glyph unicode="Q" d="M 0 0 A 5 5 0 0 1 10 10"/>
        </font></defs></svg>
        """
        let parsed = try XCTUnwrap(SVGStrokeFont.parse(font))
        XCTAssertEqual(parsed.family, "Test")
        XCTAssertEqual(parsed.spaceAdvance, 300)
        XCTAssertEqual(parsed.glyphs["A"]?.advance, 600)
        XCTAssertEqual(parsed.glyphs["A"]?.strokes.count, 2)
        XCTAssertEqual(parsed.glyphs["B"]?.advance, 400)
        XCTAssertEqual(parsed.glyphs["B"]?.strokes.first, [PlotPoint(x: 0, y: 0), PlotPoint(x: 0, y: 1000)])
        XCTAssertEqual(parsed.glyphs["B"]?.strokes.last?.count, 9)
        XCTAssertEqual(parsed.glyphs["B"]?.strokes.last?.last, PlotPoint(x: 200, y: 500))
        XCTAssertEqual(parsed.glyphs["&"]?.strokes.first, [
            PlotPoint(x: 10, y: 10), PlotPoint(x: 30, y: 10), PlotPoint(x: 30, y: 30), PlotPoint(x: 10, y: 10),
        ])
        XCTAssertNil(parsed.glyphs["f"])
        XCTAssertEqual(parsed.unreadable, ["Q"])
        XCTAssertNil(SVGStrokeFont.parse("<svg></svg>"))
    }
}
