import XCTest
@testable import CNCCore

final class StrokeFontTests: XCTestCase {
    func testEveryFontCoversPrintableASCII() {
        let ascii = (33...126).compactMap { UnicodeScalar($0).map(Character.init) }
        for font in StrokeFontLibrary.all where font.id != StrokeFontLibrary.defaultFontName {
            for character in ascii {
                let glyph = font.glyph(for: character)
                XCTAssertNotNil(glyph, "\(font.id) has no glyph for \(character)")
                XCTAssertGreaterThan(glyph?.advance ?? 0, 0, "\(font.id) \(character)")
                XCTAssertFalse(glyph?.strokes.isEmpty ?? true, "\(font.id) \(character) draws nothing")
            }
        }
    }

    func testFontNamesAreUniqueAndResolve() {
        let names = StrokeFontLibrary.all.map(\.id)
        XCTAssertEqual(Set(names).count, names.count)
        for name in names {
            XCTAssertEqual(StrokeFontLibrary.font(named: name)?.id, name)
        }
        XCTAssertNil(StrokeFontLibrary.font(named: "No such font"))
        XCTAssertEqual(StrokeFontLibrary.resolve("No such font").id, StrokeFontLibrary.defaultFontName)
        XCTAssertEqual(TextBoxStyle().fontName, StrokeFontLibrary.defaultFontName)
    }

    func testCapitalHeightIsOneEm() {
        for font in StrokeFontLibrary.classic {
            guard let glyph = font.glyph(for: "H") else { return XCTFail("\(font.id) has no H") }
            let ys = glyph.strokes.flatMap { $0.map(\.y) }
            XCTAssertEqual(ys.min() ?? -1, 0, accuracy: 0.06, "\(font.id) baseline")
            XCTAssertEqual(ys.max() ?? -1, 1, accuracy: 0.06, "\(font.id) cap height")
        }
    }

    func testLowercaseDiffersFromCapitalsInHersheyFonts() {
        XCTAssertNotEqual(StrokeFontLibrary.sans.glyph(for: "a"), StrokeFontLibrary.sans.glyph(for: "A"))
        XCTAssertGreaterThan(StrokeFontLibrary.sans.descentEm, 0.2)
        XCTAssertEqual(StrokeFontLibrary.penliftStick.descentEm, 0)
    }

    func testMeasuredWidthMatchesDrawnWidth() {
        for font in StrokeFontLibrary.all {
            let text = "Hello, World 42"
            let measured = SingleLineText.measureWidthMm(
                text, heightMm: 10, letterSpacing: font.naturalLetterSpacingEm, font: font
            )
            let job = SingleLineText.plotJob(
                text: text, heightMm: 10, origin: PlotPoint(x: 0, y: 0),
                letterSpacing: font.naturalLetterSpacingEm, font: font
            )
            guard let bounds = job.drawBounds else { return XCTFail("\(font.id) drew nothing") }
            XCTAssertGreaterThan(bounds.width, measured * 0.8, font.id)
            XCTAssertLessThanOrEqual(bounds.maxX, measured + 10 * 0.25, font.id)
        }
    }

    func testStickFontLayoutIsUnchanged() {
        let style = TextBoxStyle(fontSizeMm: 5)
        let layout = TextLayoutEngine.layout(text: "AB\nCD", boxWidthMm: 60, boxHeightMm: 40, style: style)
        XCTAssertEqual(layout.lines.count, 2)
        // Two 5 mm lines, a line gap and a paragraph gap; the stick font has nothing
        // below the baseline, so its lines are no taller than they were.
        XCTAssertEqual(layout.contentHeightMm, 10 + style.lineSpacingMm + style.paragraphSpacingMm, accuracy: 0.001)
    }

    func testHersheyTextWrapsInsideItsBoxAndLeavesRoomForDescenders() {
        var style = TextBoxStyle(fontSizeMm: 6, heightMode: .automatic)
        style.fontName = StrokeFontLibrary.script.id
        style.letterSpacingEm = 0
        let layout = TextLayoutEngine.layout(
            text: "A longer greeting that has to wrap onto several lines",
            boxWidthMm: 70, boxHeightMm: 10, style: style
        )
        XCTAssertGreaterThan(layout.lines.count, 2)
        XCTAssertFalse(layout.overflows)
        let job = TextLayoutEngine.plotJob(layout: layout, style: style)
        guard let bounds = job.drawBounds else { return XCTFail("no strokes") }
        XCTAssertGreaterThanOrEqual(bounds.minX, -0.01)
        XCTAssertLessThanOrEqual(bounds.maxX, 70.01)
        // The box is the content plus its padding on every side.
        let boxHeight = layout.contentHeightMm + 2 * style.paddingMm
        XCTAssertGreaterThanOrEqual(bounds.minY, 0, "descenders must stay inside the box")
        XCTAssertLessThanOrEqual(bounds.maxY, boxHeight)
    }

    func testUnknownFontIsReportedWhenComposing() throws {
        var page = PageDocument(format: .placeCard, bedOriginX: 0, bedOriginY: 0)
        var style = TextBoxStyle(fontSizeMm: 5, heightMode: .automatic)
        style.fontName = "Comic Sans"
        page.elements = [PageElement(
            name: "T", kind: .textBox(text: "Hi", style: style),
            xMm: 10, yMm: 10, widthMm: 60, heightMm: 12, layerID: page.defaultLayerID
        )]
        let composed = try PageComposer.compose(page, profile: .ta4)
        XCTAssertTrue(composed.warnings.contains { $0.contains("Comic Sans") })
    }
}
