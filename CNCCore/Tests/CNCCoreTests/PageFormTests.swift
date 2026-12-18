import XCTest
@testable import CNCCore

final class PageFormTests: XCTestCase {
    private func form(_ width: Double = 210, _ height: Double = 297, fields: [FormField] = []) -> PageForm {
        PageForm(name: "Tax form", image: Data([1, 2, 3]), widthMm: width, heightMm: height, fields: fields)
    }

    private func page(_ form: PageForm) -> PageDocument {
        var page = PageDocument()
        page.use(form: form, travelXMm: 298, travelYMm: 199)
        return page
    }

    /// Where an element's box lands on the form as it is read: its four corners, upright.
    private func uprightCorners(_ element: PageElement, on form: PageForm) -> [PlotPoint] {
        let box = PlotBounds(minX: 0, minY: 0, maxX: element.widthMm, maxY: element.heightMm)
        return ElementGeometry.corners(of: element, box: box).map(form.upright)
    }

    // MARK: How the form lies

    func testAPortraitFormLiesTurnedAndALandscapeOneDoesNot() {
        XCTAssertTrue(form(210, 297).turned)
        XCTAssertFalse(form(297, 210).turned)
        XCTAssertFalse(form(150, 150).turned)
    }

    func testThePaperIsThePartOfTheLyingFormThePlotterReaches() {
        // A4 turned on a bed 298 × 199 mm: all of its length, 199 of its 210 mm.
        let reached = form(210, 297).sheet(travelXMm: 298, travelYMm: 199)
        XCTAssertEqual(reached.widthMm, 297)
        XCTAssertEqual(reached.heightMm, 199)
        XCTAssertEqual(reached.name, "Form, 210 × 297 mm")
        // A bed that takes the whole sheet.
        let whole = form(210, 297).sheet(travelXMm: 400, travelYMm: 300)
        XCTAssertEqual(whole.widthMm, 297)
        XCTAssertEqual(whole.heightMm, 210)
        XCTAssertEqual(form(297, 210).sheet(travelXMm: 298, travelYMm: 199).heightMm, 199)
        XCTAssertTrue(reached.fits(on: MachineProfile(travelX: 298, travelY: 199)))
    }

    func testATurnedFormHasItsTopEdgeAtTheSheetsLeft() {
        let turned = form(210, 297)
        // The form's top-left corner, as read, is the sheet's lower-left corner.
        XCTAssertEqual(turned.paper(PlotPoint(x: 0, y: 297)), PlotPoint(x: 0, y: 0))
        // Its bottom-right corner is the sheet's upper-right corner.
        XCTAssertEqual(turned.paper(PlotPoint(x: 210, y: 0)), PlotPoint(x: 297, y: 210))
        let flat = form(297, 210)
        XCTAssertEqual(flat.paper(PlotPoint(x: 12, y: 34)), PlotPoint(x: 12, y: 34))
    }

    func testPaperAndUprightUndoEachOther() {
        for made in [form(210, 297), form(297, 210)] {
            let point = PlotPoint(x: 41.5, y: 180.25)
            let back = made.upright(made.paper(point))
            XCTAssertEqual(back.x, point.x, accuracy: 1e-9)
            XCTAssertEqual(back.y, point.y, accuracy: 1e-9)
        }
    }

    func testUsingAFormSetsThePaperAndKeepsThePens() {
        var document = PageDocument()
        let pen = document.layers[0].id
        document.use(form: form(210, 297), travelXMm: 298, travelYMm: 199)
        XCTAssertEqual(document.format.widthMm, 297)
        XCTAssertEqual(document.format.heightMm, 199)
        XCTAssertEqual(document.form?.name, "Tax form")
        XCTAssertEqual(document.layers[0].id, pen)
        document.use(form: nil, travelXMm: 298, travelYMm: 199)
        XCTAssertNil(document.form)
        XCTAssertEqual(document.format.widthMm, 297, "taking the form away leaves the paper size")
    }

    func testAPageWithAFormSurvivesSavingAndAnOlderPageStillOpens() throws {
        let saved = try JSONEncoder().encode(page(form(210, 297, fields: [
            FormField(id: 0, name: "Name", kind: .text, xMm: 30, yMm: 250, widthMm: 80, heightMm: 8),
        ])))
        let opened = try JSONDecoder().decode(PageDocument.self, from: saved)
        XCTAssertEqual(opened.form?.fields.first?.name, "Name")
        XCTAssertEqual(opened.form?.image, Data([1, 2, 3]))

        var older = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(PageDocument())) as? [String: Any])
        older.removeValue(forKey: "form")
        let reopened = try JSONDecoder().decode(PageDocument.self, from: JSONSerialization.data(withJSONObject: older))
        XCTAssertNil(reopened.form)
    }

    // MARK: Writing at a point

    func testWritingStartsAtThePointAndReadsAlongTheForm() throws {
        for made in [form(210, 297), form(297, 210)] {
            let document = page(made)
            let tap = PlotPoint(x: 60, y: 120)
            let element = try XCTUnwrap(FormFill.text("Sasan", at: tap, on: document, layerID: document.layers[0].id))
            let corners = uprightCorners(element, on: made)
            // The box's own lower-left and lower-right run left to right along the form.
            XCTAssertEqual(corners[0].x, tap.x, accuracy: 0.01)
            XCTAssertGreaterThan(corners[1].x, corners[0].x + 5)
            XCTAssertEqual(corners[1].y, corners[0].y, accuracy: 0.01)
            // Its top is above its bottom as read, and the point is at its middle height.
            XCTAssertGreaterThan(corners[3].y, corners[0].y)
            XCTAssertEqual((corners[0].y + corners[3].y) / 2, tap.y, accuracy: 0.01)
            guard case .textBox(let words, let style) = element.kind else { return XCTFail("not a text box") }
            XCTAssertEqual(words, "Sasan")
            XCTAssertEqual(style.fontSizeMm, FormFill.letterMm)
            XCTAssertEqual(style.alignment, .left)
        }
    }

    func testWritingNeedsAFormAndSomeWords() {
        let plain = PageDocument()
        XCTAssertNil(FormFill.text("Sasan", at: PlotPoint(x: 1, y: 1), on: plain, layerID: plain.layers[0].id))
        let document = page(form())
        XCTAssertNil(FormFill.text("  ", at: PlotPoint(x: 1, y: 1), on: document, layerID: document.layers[0].id))
    }

    func testTheBoxIsWideEnoughForItsWordsOnOneLine() throws {
        let document = page(form())
        let element = try XCTUnwrap(FormFill.text(
            "A much longer answer than a name", at: PlotPoint(x: 20, y: 200), on: document, layerID: document.layers[0].id
        ))
        var scratch = document
        scratch.elements = [element]
        XCTAssertFalse(scratch.hasTextOverflow())
        guard case .textBox(let words, let style) = element.kind else { return XCTFail("not a text box") }
        let lines = TextLayoutEngine.layout(
            text: words, boxWidthMm: element.widthMm, boxHeightMm: 1000, style: style
        ).lines.filter { !$0.text.isEmpty }
        XCTAssertEqual(lines.count, 1)
    }

    // MARK: Ticks and crosses

    func testATickIsCentredOnThePointAndRightWayUpAsRead() throws {
        for made in [form(210, 297), form(297, 210)] {
            let document = page(made)
            let tap = PlotPoint(x: 100, y: 50)
            let element = try XCTUnwrap(FormFill.mark(.tick, at: tap, on: document, layerID: document.layers[0].id))
            let corners = uprightCorners(element, on: made)
            XCTAssertEqual((corners[0].x + corners[2].x) / 2, tap.x, accuracy: 0.01)
            XCTAssertEqual((corners[0].y + corners[2].y) / 2, tap.y, accuracy: 0.01)
            XCTAssertEqual(corners[1].x - corners[0].x, FormFill.markMm, accuracy: 0.01)
            XCTAssertGreaterThan(corners[3].y, corners[0].y)
            guard case .paths(let art) = element.kind else { return XCTFail("not line art") }
            // A tick's low point is left of centre and its long stroke ends high on the right.
            let stroke = try XCTUnwrap(art.strokes.first)
            XCTAssertEqual(stroke.count, 6)
            XCTAssertLessThan(stroke[2], art.widthMm / 2)
            XCTAssertLessThan(stroke[3], stroke[1])
            XCTAssertGreaterThan(stroke[5], stroke[1])
        }
    }

    func testACrossIsTwoStrokes() throws {
        let document = page(form())
        let element = try XCTUnwrap(FormFill.mark(.cross, at: PlotPoint(x: 9, y: 9), on: document, layerID: document.layers[0].id))
        guard case .paths(let art) = element.kind else { return XCTFail("not line art") }
        XCTAssertEqual(art.strokes.count, 2)
    }

    // MARK: Fields of a fillable form

    private let nameField = FormField(id: 3, name: "Full name", kind: .text, xMm: 30, yMm: 250, widthMm: 80, heightMm: 8)
    private let box = FormField(id: 4, name: "Agree", kind: .checkbox, xMm: 30, yMm: 230, widthMm: 4, heightMm: 4)

    func testWritingInAFieldStaysInsideIt() throws {
        let made = form(fields: [nameField, box])
        let document = page(made)
        let element = try XCTUnwrap(FormFill.text("Sasan M", in: nameField, on: document, layerID: document.layers[0].id))
        XCTAssertEqual(element.name, FormFill.name(of: nameField))
        for corner in uprightCorners(element, on: made) {
            XCTAssertGreaterThanOrEqual(corner.x, nameField.xMm - 0.01)
            XCTAssertLessThanOrEqual(corner.x, nameField.xMm + nameField.widthMm + 0.01)
            XCTAssertGreaterThanOrEqual(corner.y, nameField.yMm - 0.01)
            XCTAssertLessThanOrEqual(corner.y, nameField.yMm + nameField.heightMm + 0.01)
        }
        guard case .textBox(_, let style) = element.kind else { return XCTFail("not a text box") }
        XCTAssertLessThanOrEqual(style.fontSizeMm, nameField.heightMm * 0.6)
        XCTAssertGreaterThanOrEqual(style.fontSizeMm, 2)
    }

    func testWordsTooLongForAFieldAreWrittenSmallerToFit() throws {
        let document = page(form(fields: [nameField]))
        let long = try XCTUnwrap(FormFill.text(
            "An answer far too long for a field this narrow", in: nameField, on: document, layerID: document.layers[0].id
        ))
        let short = try XCTUnwrap(FormFill.text("Ok", in: nameField, on: document, layerID: document.layers[0].id))
        guard case .textBox(_, let longStyle) = long.kind, case .textBox(_, let shortStyle) = short.kind else {
            return XCTFail("not text boxes")
        }
        XCTAssertLessThan(longStyle.fontSizeMm, shortStyle.fontSizeMm)
        XCTAssertLessThanOrEqual(long.widthMm, nameField.widthMm)
    }

    func testATickInACheckboxSitsInsideIt() throws {
        let made = form(fields: [box])
        let document = page(made)
        let element = try XCTUnwrap(FormFill.mark(.tick, in: box, on: document, layerID: document.layers[0].id))
        XCTAssertEqual(element.name, FormFill.name(of: box))
        for corner in uprightCorners(element, on: made) {
            XCTAssertGreaterThanOrEqual(corner.x, box.xMm - 0.01)
            XCTAssertLessThanOrEqual(corner.x, box.xMm + box.widthMm + 0.01)
            XCTAssertGreaterThanOrEqual(corner.y, box.yMm - 0.01)
            XCTAssertLessThanOrEqual(corner.y, box.yMm + box.heightMm + 0.01)
        }
    }

    func testAFieldsElementIsFoundAgainByItsName() throws {
        var document = page(form(fields: [nameField, box]))
        XCTAssertNil(FormFill.element(for: nameField, on: document))
        let element = try XCTUnwrap(FormFill.text("Sasan", in: nameField, on: document, layerID: document.layers[0].id))
        document.elements.append(element)
        XCTAssertEqual(FormFill.element(for: nameField, on: document)?.id, element.id)
        XCTAssertNil(FormFill.element(for: box, on: document))
    }

    // MARK: Reach

    func testThePartOfAFormBeyondThePaperIsKnown() {
        // A4 turned on a bed 199 mm deep: the last 11 mm of the form's right edge.
        let a4 = form(210, 297)
        let strip = a4.beyond(a4.sheet(travelXMm: 298, travelYMm: 199))
        XCTAssertEqual(strip.rightMm, 11, accuracy: 0.001)
        XCTAssertEqual(strip.topMm + strip.bottomMm + strip.leftMm, 0, accuracy: 0.001)
        XCTAssertFalse(strip.isEmpty)
        // A bed shorter than the form is long loses the form's bottom.
        XCTAssertEqual(a4.beyond(a4.sheet(travelXMm: 280, travelYMm: 199)).bottomMm, 17, accuracy: 0.001)
        // A wide form that is not turned loses its top and its right.
        let letter = form(279.4, 215.9)
        let lost = letter.beyond(letter.sheet(travelXMm: 270, travelYMm: 199))
        XCTAssertEqual(lost.topMm, 16.9, accuracy: 0.001)
        XCTAssertEqual(lost.rightMm, 9.4, accuracy: 0.001)
        let small = form(150, 100)
        XCTAssertTrue(small.beyond(small.sheet(travelXMm: 298, travelYMm: 199)).isEmpty)
    }
}
