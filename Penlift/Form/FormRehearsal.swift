import CNCCore
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// A made-up form for the fixtures and the rehearsal.
@MainActor
enum FormSample {
    static let name = "Membership form"
    /// The fields' boxes in PDF points from the page's lower-left corner.
    static let nameBox = CGRect(x: 150, y: 700, width: 300, height: 24)
    static let notesBox = CGRect(x: 150, y: 560, width: 300, height: 100)
    static let agreeBox = CGRect(x: 150, y: 520, width: 14, height: 14)

    /// A two-page A4 PDF: a small fillable form, then a page with no fields.
    static func pdf(fillable: Bool = true) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595.276, height: 841.89)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        func write(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 12) {
            let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attributed = NSAttributedString(
                string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        context.beginPDFPage(nil)
        write("Membership form", 72, 770, size: 20)
        write("Name", 72, 707)
        write("Notes", 72, 645)
        write("I agree to the rules", 172, 522)
        context.setLineWidth(0.8)
        for rect in [nameBox, notesBox, agreeBox] { context.stroke(rect) }
        context.endPDFPage()
        context.beginPDFPage(nil)
        write("Page two", 72, 770, size: 20)
        context.endPDFPage()
        context.closePDF()
        guard fillable, let document = PDFDocument(data: data as Data), let page = document.page(at: 0) else {
            return data as Data
        }
        let name = PDFAnnotation(bounds: nameBox, forType: .widget, withProperties: nil)
        name.widgetFieldType = .text
        name.fieldName = "Name"
        let notes = PDFAnnotation(bounds: notesBox, forType: .widget, withProperties: nil)
        notes.widgetFieldType = .text
        notes.fieldName = "Notes"
        notes.isMultiline = true
        let agree = PDFAnnotation(bounds: agreeBox, forType: .widget, withProperties: nil)
        agree.widgetFieldType = .button
        agree.widgetControlType = .checkBoxControl
        agree.fieldName = "Agree"
        // Out of reading order on purpose: the reader sorts them.
        [agree, notes, name].forEach(page.addAnnotation)
        return document.dataRepresentation() ?? (data as Data)
    }

    /// A plain picture of a sheet: white with a grey band, `width` × `height` pixels.
    static func picture(width: Int, height: Int) -> Data {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return Data() }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.6, green: 0.6, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: width / 10, y: height * 8 / 10, width: width * 8 / 10, height: height / 20))
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }
}

/// Fills in a form the way a person would, against a form made here: nothing is read
/// from disk and nothing reaches a plotter.
@MainActor
enum FormRehearsal {
    static func run(on model: AppModel) -> [String] {
        var failures: [String] = []
        func expect(_ passed: Bool, _ step: String) {
            if !passed { failures.append(step) }
        }
        func near(_ a: Double, _ b: Double, _ slack: Double = 0.5) -> Bool { abs(a - b) <= slack }
        let mm = 25.4 / 72
        func upright(_ element: PageElement, _ form: PageForm) -> [PlotPoint] {
            let box = PlotBounds(minX: 0, minY: 0, maxX: element.widthMm, maxY: element.heightMm)
            return ElementGeometry.corners(of: element, box: box).map(form.upright)
        }
        func inside(_ element: PageElement?, _ rect: CGRect, _ form: PageForm) -> Bool {
            guard let element else { return false }
            return upright(element, form).allSatisfy {
                $0.x >= Double(rect.minX) * mm - 0.1 && $0.x <= Double(rect.maxX) * mm + 0.1
                    && $0.y >= Double(rect.minY) * mm - 0.1 && $0.y <= Double(rect.maxY) * mm + 0.1
            }
        }

        model.openStudio(.form)
        expect(model.page.form == nil && !model.formTapWrites, "a form was there before one was opened")
        model.formOpen(pdf: Data("not a pdf".utf8), name: "Junk")
        expect(model.page.form == nil && model.formNotice != nil, "a file that is no PDF was accepted")

        // A fillable PDF.
        let source = FormSample.pdf()
        model.formOpen(pdf: source, name: FormSample.name)
        guard let form = model.page.form else { return failures + ["the form's PDF was not opened: \(model.formNotice ?? "no notice")"] }
        expect(model.formNotice == nil, "opening the form left a notice")
        expect(near(form.widthMm, 210) && near(form.heightMm, 297), "the form measures \(form.widthMm) × \(form.heightMm) mm")
        expect(form.turned, "a portrait form does not lie turned")
        let reached = form.sheet(travelXMm: model.machine.travelX, travelYMm: model.machine.travelY)
        expect(model.page.format == reached && model.pageFitsBed, "the paper is \(model.page.format.widthMm) × \(model.page.format.heightMm) mm")
        expect(near(model.page.format.widthMm, 297) && model.page.format.heightMm <= 210, "the paper is not the lying form: \(model.page.format.widthMm) × \(model.page.format.heightMm) mm")
        expect(form.pageNumber == 1 && form.pageCount == 2, "the form is page \(form.pageNumber) of \(form.pageCount)")
        expect(!model.paperOriginConfirmed, "a new sheet did not ask for its corner to be checked again")
        expect(form.fields.map(\.name) == ["Name", "Notes", "Agree"], "the fields were read as \(form.fields.map(\.name))")
        expect(form.fields.map(\.kind) == [.text, .text, .checkbox], "the kinds of field are \(form.fields.map(\.kind))")
        expect(form.fields.map(\.multiline) == [false, true, false], "the Notes field is not known to take several lines")
        if let name = form.fields.first {
            expect(
                near(name.xMm, Double(FormSample.nameBox.minX) * mm) && near(name.yMm, Double(FormSample.nameBox.minY) * mm)
                    && near(name.widthMm, Double(FormSample.nameBox.width) * mm) && near(name.heightMm, Double(FormSample.nameBox.height) * mm),
                "the Name field is at \(name.xMm), \(name.yMm), \(name.widthMm) × \(name.heightMm) mm"
            )
        }
        let picture = FormPicture.image(for: form.image)
        expect((picture?.height ?? 0) > (picture?.width ?? 1), "the form's picture is not upright")

        // On screen the turned form is shown the way it is read.
        let layout = StudioSheetLayout(
            size: CGSize(width: 600, height: 800), format: model.page.format, inset: 20, form: form
        )
        expect(layout.sheet.height > layout.sheet.width, "the turned form is drawn lying down")
        let topLeft = layout.point(form.paper(PlotPoint(x: 0, y: form.heightMm)))
        expect(near(Double(topLeft.x), Double(layout.sheet.minX), 0.01) && near(Double(topLeft.y), Double(layout.sheet.minY), 0.01), "the form's top-left corner is drawn at \(topLeft)")
        let there = layout.paper(layout.point(PlotPoint(x: 41, y: 77)))
        expect(near(there.x, 41, 0.001) && near(there.y, 77, 0.001), "a point on the canvas does not map back to itself")

        // Tap to write.
        expect(model.formTapWrites, "a tap on the form does not write")
        let spot = PlotPoint(x: 60, y: 120)
        let tap = layout.paper(layout.point(form.paper(spot)))
        let before = model.page.elements.count
        model.formTap(at: tap)
        expect(model.page.elements.count == before && model.formNotice != nil, "a tap with no words wrote something")
        model.formWords = "Sasan"
        model.formTap(at: tap)
        expect(model.page.elements.count == before + 1 && model.formWords.isEmpty && model.formNotice == nil, "a tap did not place the words")
        if let written = model.page.elements.last {
            let corners = upright(written, form)
            expect(near(corners[0].x, spot.x, 0.05) && near((corners[0].y + corners[3].y) / 2, spot.y, 0.05), "the words start at \(corners[0])")
            expect(corners[1].x > corners[0].x && corners[3].y > corners[0].y, "the words do not read along the form")
            expect(model.selectedElementID == written.id, "the placed words are not selected")
        }
        model.formTool = .tick
        model.formTap(at: form.paper(PlotPoint(x: 100, y: 60)))
        if let tick = model.page.elements.last, case .paths = tick.kind {
            let corners = upright(tick, form)
            expect(near((corners[0].x + corners[2].x) / 2, 100, 0.05) && near((corners[0].y + corners[2].y) / 2, 60, 0.05), "the tick is not on the tap")
        } else {
            expect(false, "a tap with the tick tool made no tick")
        }
        model.formTool = .select
        expect(!model.formTapWrites, "the Move tool still writes on a tap")
        model.formTap(at: tap)
        expect(model.page.elements.count == before + 2, "a tap with the Move tool added something")
        model.formTool = .write

        // The form's own fields.
        let fields = form.fields
        if fields.count == 3 {
            model.formFill(fields[0], with: "Sasan M")
            expect(model.formText(in: fields[0]) == "Sasan M", "the Name field reads \(model.formText(in: fields[0]))")
            expect(inside(FormFill.element(for: fields[0], on: model.page), FormSample.nameBox, form), "the name is not inside its field")
            let count = model.page.elements.count
            model.formFill(fields[0], with: "Sasan Mostajeran")
            expect(model.page.elements.count == count, "filling a field again added a second answer")
            model.formFill(fields[1], with: "Mornings suit me best, and I can bring my own pens to the first meeting.")
            expect(inside(FormFill.element(for: fields[1], on: model.page), FormSample.notesBox, form), "the notes run outside their field")
            model.formMark(fields[2], true)
            expect(model.formIsMarked(fields[2]) && inside(FormFill.element(for: fields[2], on: model.page), FormSample.agreeBox, form), "the box was not ticked inside itself")
            model.formMark(fields[2], false)
            expect(!model.formIsMarked(fields[2]), "the box could not be cleared")
            model.formMark(fields[2], true)
            model.formFill(fields[0], with: "")
            expect(FormFill.element(for: fields[0], on: model.page) == nil, "an emptied field kept its words")
            model.undoDocument()
            expect(model.formText(in: fields[0]) == "Sasan Mostajeran", "Undo did not bring the name back")
        }
        expect(!model.page.hasTextOverflow(), "writing on the form overflows its boxes")
        expect(model.artworkFit == .fits, "writing inside the form does not fit the paper: \(model.artworkFit)")

        // What the pen cannot reach is said, and matches the plotter.
        let lost = form.beyond(model.page.format)
        expect((model.formReachNote == nil) == lost.isEmpty, "the note on reach does not match the plotter")
        expect(near(lost.rightMm, 210 - model.page.format.heightMm, 0.01), "the strip out of reach is \(lost.rightMm) mm")
        // Writing in that strip is off the paper, and the studio says so.
        model.formWords = "Too far"
        model.formTap(at: form.paper(PlotPoint(x: 204, y: 150)))
        if lost.rightMm > 6 {
            expect(model.artworkFit != .fits, "writing beyond the pen's reach was taken to fit")
        }
        model.undoDocument()
        expect(model.artworkFit == .fits, "Undo did not take the out-of-reach writing off")

        // A filled copy.
        let filled = model.formFilledPDF()
        let copy = filled.flatMap { PDFDocument(data: $0) }
        let size = copy?.page(at: 0)?.bounds(for: .mediaBox).size ?? .zero
        expect(copy?.pageCount == 1 && near(Double(size.width), 595.3, 1) && near(Double(size.height), 841.9, 1), "the filled PDF is \(copy?.pageCount ?? 0) pages of \(size)")
        var bare = model.page
        bare.elements = []
        let unfilled = FormExport.pdf(page: bare, source: source, profile: model.machine)
        expect((filled?.count ?? 0) > (unfilled?.count ?? .max) + 500, "the filled PDF holds no writing")
        expect(copy?.page(at: 0)?.string?.contains("Membership form") == true, "the filled PDF lost the form's own print")

        // Zoomed in to find a field: a pinch keeps what is under the fingers where it is.
        let fingers = StudioInteraction()
        let canvas = CGSize(width: 600, height: 800)
        func shown() -> StudioSheetLayout {
            StudioSheetLayout(size: canvas, format: model.page.format, inset: 20, form: form, zoom: fingers.zoom)
        }
        func press(_ point: CGPoint, to end: CGPoint? = nil) {
            fingers.changed(start: point, location: point, layout: shown(), model: model)
            if let end { fingers.changed(start: point, location: end, layout: shown(), model: model) }
        }
        func lift(_ point: CGPoint) { fingers.ended(start: point, layout: shown(), model: model) }
        let field = PlotPoint(x: 150, y: 220)
        let under = layout.point(form.paper(field))
        expect(shown().sheet == layout.sheet && fingers.zoom.isFit, "the canvas does not begin with the whole sheet")
        fingers.twoFingersBegan(model: model)
        fingers.zoom(by: 1.5, about: under, in: layout.frame)
        fingers.zoom(by: 2, about: under, in: layout.frame)
        fingers.twoFingersEnded()
        expect(near(Double(shown().scale / layout.scale), 3, 0.001), "a pinch of three times zoomed \(shown().scale / layout.scale) times")
        let still = shown().point(form.paper(field))
        expect(near(Double(still.x), Double(under.x), 0.01) && near(Double(still.y), Double(under.y), 0.01), "the field under the pinch moved to \(still)")
        let round = shown().paper(shown().point(PlotPoint(x: 41, y: 77)))
        expect(near(round.x, 41, 0.001) && near(round.y, 77, 0.001), "a point on the zoomed canvas does not map back to itself")
        fingers.twoFingersBegan(model: model)
        fingers.pan(by: CGSize(width: -40, height: -30), in: layout.frame)
        fingers.twoFingersEnded()
        let moved = shown().point(form.paper(field))
        expect(near(Double(moved.x), Double(under.x) - 40, 0.01) && near(Double(moved.y), Double(under.y) - 30, 0.01), "two fingers moved the sheet to \(moved)")
        fingers.pan(by: CGSize(width: 90_000, height: 90_000), in: layout.frame)
        expect(shown().sheet.minX <= StudioSheetLayout.zoomMargin + 0.01 && shown().sheet.minY <= StudioSheetLayout.zoomMargin + 0.01 && shown().sheet.maxX > canvas.width, "the sheet was dragged out of sight: \(shown().sheet)")

        // A tap on the zoomed form writes under the finger.
        let far = PlotPoint(x: 30, y: 250)
        let touch = shown().point(form.paper(far))
        var written = model.page.elements.count
        model.formTool = .write
        model.formWords = "Close"
        press(touch)
        lift(touch)
        expect(model.page.elements.count == written + 1, "a tap on the zoomed form did not write")
        if let close = model.page.elements.last, model.page.elements.count == written + 1 {
            let corners = upright(close, form)
            expect(near(corners[0].x, far.x, 0.05) && near((corners[0].y + corners[3].y) / 2, far.y, 0.05), "the words written while zoomed start at \(corners[0])")
        }

        // A finger that turns out to be half of a pinch writes nothing, in either order of lifting.
        written = model.page.elements.count
        model.formWords = "Never"
        let blank = shown().point(form.paper(PlotPoint(x: 60, y: 200)))
        press(blank)
        fingers.twoFingersBegan(model: model)
        fingers.zoom(by: 1.1, about: blank, in: layout.frame)
        fingers.twoFingersEnded()
        lift(blank)
        fingers.twoFingersBegan(model: model)
        press(blank)
        lift(blank)
        fingers.twoFingersEnded()
        expect(model.page.elements.count == written && model.formWords == "Never", "a pinch wrote on the form")
        // And what its first finger had picked up goes back where it was.
        if let held = model.page.elements.last {
            let corners = ElementGeometry.corners(
                of: held, box: PlotBounds(minX: 0, minY: 0, maxX: held.widthMm, maxY: held.heightMm)
            )
            let grip = shown().point(PlotPoint(x: (corners[0].x + corners[2].x) / 2, y: (corners[0].y + corners[2].y) / 2))
            press(grip, to: CGPoint(x: grip.x + 30, y: grip.y + 12))
            expect(model.page.elements.last.map { $0.xMm != held.xMm || $0.yMm != held.yMm } == true, "a drag on the zoomed form moved nothing")
            fingers.twoFingersBegan(model: model)
            expect(model.page.elements.last == held, "a pinch left what its first finger was dragging out of place")
            fingers.twoFingersEnded()
            lift(grip)
            expect(model.page.elements.last == held && model.page.elements.count == written, "lifting after a pinch changed the form")
        }
        // The next tap is a tap again.
        let next = shown().point(form.paper(PlotPoint(x: 60, y: 200)))
        press(next)
        lift(next)
        expect(model.page.elements.count == written + 1 && model.formWords.isEmpty, "after a pinch a tap no longer writes")

        // The zoom has its limits, and the whole sheet is one step away.
        fingers.zoom(by: 500, about: next, in: layout.frame)
        expect(near(Double(shown().scale / layout.scale), CanvasZoom.most, 0.001) && !fingers.zoom.canZoomIn, "the canvas zoomed past its limit")
        fingers.zoomStep(closer: false, in: layout.frame)
        expect(fingers.zoom.scale < CanvasZoom.most && !fingers.zoom.isFit, "a step back did not zoom out")
        fingers.showWholeSheet()
        expect(shown().sheet == layout.sheet, "the whole sheet does not come back")
        fingers.zoomStep(closer: true, in: layout.frame)
        fingers.zoom(by: 0.01, about: next, in: layout.frame)
        expect(fingers.zoom.isFit && shown().sheet == layout.sheet, "zooming all the way out did not fit the sheet")

        // Another page is another sheet.
        model.formShow(page: 2)
        expect(model.page.form?.pageNumber == 2 && model.page.elements.isEmpty, "page two kept page one's writing")
        expect(model.page.form?.fields.isEmpty == true, "page two has fields it should not")
        model.undoDocument()
        expect(model.page.form?.pageNumber == 1 && !model.page.elements.isEmpty, "Undo did not bring page one back")

        // A picture of a form.
        model.formOpen(picture: FormSample.picture(width: 500, height: 707), name: "Scan")
        expect(model.formSource == nil, "a picture kept the earlier PDF as its source")
        if let scan = model.page.form {
            expect(near(scan.widthMm, 210) && near(scan.heightMm, 297) && scan.turned && scan.fields.isEmpty, "an A4-shaped picture was read as \(scan.widthMm) × \(scan.heightMm) mm")
            expect(model.page.elements.isEmpty, "a different form kept the last one's writing")
            model.formSet(paper: .letter)
            expect(near(model.page.form?.widthMm ?? 0, 215.9) && near(model.page.form?.heightMm ?? 0, 279.4), "choosing US Letter did not change the sheet")
            expect(model.formFilledPDF().flatMap { PDFDocument(data: $0) }?.pageCount == 1, "a picture form saved no PDF")
        } else {
            expect(false, "a picture was not opened as a form")
        }
        model.formOpen(picture: FormSample.picture(width: 647, height: 500), name: "Wide scan")
        expect(model.page.form?.turned == false && near(model.page.form?.widthMm ?? 0, 279.4), "a wide Letter-shaped picture was read as \(String(describing: model.page.form?.widthMm))")
        model.formOpen(picture: Data("no picture".utf8), name: "Junk")
        expect(model.formNotice != nil && model.page.form?.name == "Wide scan", "a file that is no picture replaced the form")

        // Taking the form away leaves the writing.
        model.formWords = "Kept"
        model.formTap(at: PlotPoint(x: 50, y: 50))
        model.formRemove()
        expect(model.page.form == nil && model.page.elements.count == 1 && !model.formTapWrites, "removing the form did not leave just the writing")
        model.undoDocument()
        expect(model.page.form != nil, "Undo did not bring the form back")
        return failures
    }
}
