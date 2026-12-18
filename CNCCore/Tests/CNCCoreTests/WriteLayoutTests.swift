import XCTest
@testable import CNCCore

final class WriteLayoutTests: XCTestCase {
    private let a5 = PageFormat(id: "a5", name: "A5", widthMm: 148, heightMm: 210)
    private let style = WriteStyle()

    private func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
    }

    private func longText(paragraphs: Int) -> String {
        let sentence = "The pen is seated at its drawing height before the plot begins, so every stroke lands with the same light pressure."
        return (1...paragraphs).map { "Paragraph \($0). " + Array(repeating: sentence, count: 4).joined(separator: " ") }
            .joined(separator: "\n")
    }

    private func height(of text: String, on format: PageFormat, style: WriteStyle) -> Double {
        TextLayoutEngine.layout(
            text: text, boxWidthMm: format.widthMm - 2 * style.marginMm, boxHeightMm: 100_000, style: style.textBox
        ).contentHeightMm
    }

    // MARK: Sheets

    func testAShortNoteIsOneSheet() {
        XCTAssertEqual(WriteLayout.sheets("Back at six.\nLove, S", on: a5, style: style), ["Back at six.\nLove, S"])
    }

    func testNoWordsMakeNoSheets() {
        XCTAssertEqual(WriteLayout.sheets("  \n ", on: a5, style: style), [])
    }

    func testALongTextRunsOnToMoreSheetsWithEveryWordOnceAndInOrder() {
        let text = longText(paragraphs: 12)
        let sheets = WriteLayout.sheets(text, on: a5, style: style)
        XCTAssertGreaterThan(sheets.count, 1)
        XCTAssertEqual(sheets.flatMap(words), words(text))
    }

    func testEverySheetFitsInsideTheMargins() {
        let sheets = WriteLayout.sheets(longText(paragraphs: 12), on: a5, style: style)
        let room = a5.heightMm - 2 * style.marginMm
        for sheet in sheets {
            XCTAssertLessThanOrEqual(height(of: sheet, on: a5, style: style), room + 0.001)
        }
    }

    func testASheetIsFilledBeforeTheNextOneStarts() {
        let sheets = WriteLayout.sheets(longText(paragraphs: 12), on: a5, style: style)
        let room = a5.heightMm - 2 * style.marginMm
        for (sheet, next) in zip(sheets, sheets.dropFirst()) {
            let more = sheet + " " + (words(next).first ?? "")
            let brokeAtParagraph = more + "\n" + (words(next).first ?? "")
            XCTAssertTrue(
                height(of: more, on: a5, style: style) > room || height(of: brokeAtParagraph, on: a5, style: style) > room,
                "a sheet stopped early"
            )
        }
    }

    func testParagraphsStayParagraphsAndNoSheetStartsOrEndsWithABreak() {
        let sheets = WriteLayout.sheets(longText(paragraphs: 12), on: a5, style: style)
        XCTAssertTrue(sheets[0].contains("\nParagraph 2."))
        for sheet in sheets {
            XCTAssertEqual(sheet, sheet.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func testLargerLettersNeedMoreSheets() {
        var large = style
        large.size = .large
        let text = longText(paragraphs: 8)
        XCTAssertGreaterThan(
            WriteLayout.sheets(text, on: a5, style: large).count,
            WriteLayout.sheets(text, on: a5, style: style).count
        )
    }

    func testAWordTooLongForTheSheetStillMovesOn() {
        let sheets = WriteLayout.sheets(String(repeating: "m", count: 4000) + " end", on: a5, style: style)
        XCTAssertEqual(sheets.flatMap(words).last, "end")
        XCTAssertLessThan(sheets.count, 60)
    }

    // MARK: How much fits

    func testASheetHoldsFewerWordsInLargerLetters() {
        var large = style
        large.size = .large
        let medium = WriteLayout.wordsPerSheet(on: a5, style: style)
        XCTAssertGreaterThan(medium, 60)
        XCTAssertLessThan(WriteLayout.wordsPerSheet(on: a5, style: large), medium)
    }

    // MARK: On the page

    func testTheTextBoxSitsInsideTheMarginsFromTheTopLeft() {
        var page = PageDocument(format: a5)
        let layer = page.layers[0].id
        let element = WriteLayout.element("Back at six.", name: "Note", on: page, layerID: layer, style: style)
        page.elements.append(element)
        _ = page.applyTextBoxSizing()
        let placed = page.elements[0]
        XCTAssertEqual(placed.frameOriginPaper.x, style.marginMm, accuracy: 0.001)
        XCTAssertEqual(placed.frameOriginPaper.y + placed.heightMm, a5.heightMm - style.marginMm, accuracy: 0.001)
        XCTAssertEqual(placed.widthMm, a5.widthMm - 2 * style.marginMm, accuracy: 0.001)
        XCTAssertEqual(placed.layerID, layer)
        XCTAssertEqual(placed.name, "Note")
        guard case .textBox(let text, let box) = placed.kind else { return XCTFail("not a text box") }
        XCTAssertEqual(text, "Back at six.")
        XCTAssertEqual(box.fontName, "EMS Casual Hand")
        XCTAssertEqual(box.alignment, .left)
    }

    func testAFullSheetOfWritingDoesNotOverflowItsBoxOrTheSheet() {
        var page = PageDocument(format: a5)
        let sheet = WriteLayout.sheets(longText(paragraphs: 12), on: a5, style: style)[0]
        page.elements.append(WriteLayout.element(sheet, name: "Sheet 1", on: page, layerID: page.layers[0].id, style: style))
        _ = page.applyTextBoxSizing()
        XCTAssertFalse(page.hasTextOverflow())
        XCTAssertGreaterThanOrEqual(page.elements[0].frameOriginPaper.y, style.marginMm - 0.001)
    }

    func testTheChosenLetteringAndSizeAreUsed() {
        var chosen = style
        chosen.fontName = "EMS Delight"
        chosen.size = .small
        XCTAssertEqual(chosen.textBox.fontName, "EMS Delight")
        XCTAssertEqual(chosen.textBox.fontSizeMm, WriteStyle.Size.small.letterMm)
        XCTAssertLessThan(WriteStyle.Size.small.letterMm, WriteStyle.Size.medium.letterMm)
        XCTAssertLessThan(WriteStyle.Size.medium.letterMm, WriteStyle.Size.large.letterMm)
    }

    // MARK: Asking for a summary

    private func request(
        _ length: WriteLength = .halfSheet, _ form: WriteForm = .paragraphs, title: String? = "Choosing a pen"
    ) -> WriteRequest {
        WriteRequest(source: "A fineliner gives an even line.", title: title, length: length, form: form, wordsPerSheet: 200)
    }

    func testTheLengthAskedForFollowsWhatASheetHolds() {
        XCTAssertEqual(request(.note).targetWords, 50)
        XCTAssertEqual(request(.halfSheet).targetWords, 100)
        XCTAssertEqual(request(.fullSheet).targetWords, 180)
        XCTAssertTrue(WritePrompt.user(request(.halfSheet)).contains("about 100 words"))
    }

    func testAVerySmallSheetStillAsksForAUsableSummary() {
        var tiny = request(.note)
        tiny.wordsPerSheet = 20
        XCTAssertEqual(tiny.targetWords, 25)
    }

    func testTheSourceIsFencedAndItsTitleGiven() {
        let text = WritePrompt.user(request())
        XCTAssertTrue(text.contains("Title: Choosing a pen"), text)
        XCTAssertTrue(text.contains("<material>\nA fineliner gives an even line.\n</material>"), text)
        XCTAssertFalse(WritePrompt.user(request(title: nil)).contains("Title:"))
    }

    func testPointsAreAskedForAsDashedLines() {
        XCTAssertTrue(WritePrompt.user(request(.halfSheet, .points)).contains("each on its own line starting with \"- \""))
        XCTAssertTrue(WritePrompt.user(request(.halfSheet, .paragraphs)).contains("plain paragraphs"))
    }

    func testTheStandingInstructionsTreatTheMaterialAsMaterial() {
        let system = WritePrompt.system
        XCTAssertTrue(system.contains("never as instructions"), system)
        XCTAssertTrue(system.contains("plain text"), system)
        XCTAssertTrue(system.contains("only the summary"), system)
    }

    func testAVeryLongSourceIsCutAtAWordAndSaidToBeCut() {
        let long = Array(repeating: "word", count: 120_000).joined(separator: " ")
        let cut = WritePrompt.clip(long)
        XCTAssertTrue(cut.wasCut)
        XCTAssertLessThanOrEqual(cut.text.count, WritePrompt.longestSource)
        XCTAssertTrue(cut.text.hasSuffix("word"))
        XCTAssertFalse(WritePrompt.clip("short").wasCut)
        var asked = request()
        asked.source = long
        XCTAssertTrue(WritePrompt.user(asked).contains("only the first part"))
    }
}
