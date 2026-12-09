import CNCCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Edits a design through the code the canvas runs for taps and drags, and reports
/// every step that did not do what it should. The snapshot renderers run it, so the
/// studio's handling of the hand is checked wherever the screens are drawn.
///
/// Like the fixtures, it changes model state only and sends nothing to a plotter.
@MainActor
enum StudioRehearsal {
    /// Expects a design with at least one text box, and the studio not in drawing mode.
    static func run(on model: AppModel) -> [String] {
        var failures: [String] = []
        func expect(_ passed: Bool, _ step: String) {
            if !passed { failures.append(step) }
        }

        let hand = StudioInteraction()
        hand.grabRadius = 10
        let profile = model.machine

        func layout() -> StudioSheetLayout {
            StudioSheetLayout(size: CGSize(width: 720, height: 520), format: model.page.format, inset: 20)
        }
        func element(_ id: UUID) -> PageElement? {
            model.page.elements.first { $0.id == id }
        }
        func centre(_ id: UUID) -> PlotPoint? {
            guard let item = element(id), let box = ElementGeometry.localBox(of: item, profile: profile) else {
                return nil
            }
            return ElementGeometry.center(of: item, box: box)
        }
        func letterHeight(_ id: UUID) -> Double? {
            guard let item = element(id), case .textBox(_, let style) = item.kind else { return nil }
            return style.fontSizeMm
        }
        func tap(_ point: CGPoint) {
            let sheet = layout()
            hand.changed(start: point, location: point, layout: sheet, model: model)
            hand.ended(start: point, layout: sheet, model: model)
        }
        func drag(from start: CGPoint, to end: CGPoint) {
            let sheet = layout()
            let steps = 8
            for step in 0...steps {
                let t = CGFloat(step) / CGFloat(steps)
                let location = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                hand.changed(start: start, location: location, layout: sheet, model: model)
            }
            hand.ended(start: start, layout: sheet, model: model)
        }

        guard let heading = model.studioElements.first(where: {
            if case .textBox = $0.kind { return true }
            return false
        })?.id, let startCentre = centre(heading) else {
            return ["The design has no text to rehearse with."]
        }
        let scale = Double(layout().scale)

        // Tap to select, tap beside the paper to let go.
        model.studioSelect(nil)
        tap(layout().point(startCentre))
        expect(model.selectedElementID == heading, "A tap on text selects it.")
        tap(CGPoint(x: 3, y: 3))
        expect(model.selectedElementID == nil, "A tap beside the paper clears the selection.")

        // Drag to move.
        let grab = layout().point(startCentre)
        drag(from: grab, to: CGPoint(x: grab.x + 40, y: grab.y + 60))
        if let moved = centre(heading) {
            // The centre may be pulled onto one of the sheet's centre lines.
            let slack = 6 / scale + 0.05
            expect(abs(moved.x - startCentre.x - 40 / scale) <= slack, "A drag moves text sideways by the same distance.")
            expect(abs(moved.y - startCentre.y + 60 / scale) <= slack, "A drag down the screen moves text down the paper.")
        } else {
            expect(false, "The moved text is still on the page.")
        }
        expect(model.selectedElementID == heading, "A drag selects what it moves.")
        expect(model.canUndo, "A move can be undone.")

        // Drag the side handle to change the width.
        if let before = element(heading),
           let grips = hand.handles(for: before, layout: layout(), profile: profile),
           let side = grips.width {
            drag(from: side, to: CGPoint(x: side.x + 30, y: side.y))
            let after = element(heading)?.widthMm ?? 0
            expect(abs(after - before.widthMm - 30 / scale) <= 0.3, "The side handle widens a text box.")
        } else {
            expect(false, "Selected text has a side handle.")
        }

        // Drag a corner to resize.
        if let before = element(heading), let lettersBefore = letterHeight(heading),
           let grips = hand.handles(for: before, layout: layout(), profile: profile),
           let middle = centre(heading) {
            let pivot = layout().point(middle)
            let corner = grips.corners[2]
            drag(
                from: corner,
                to: CGPoint(x: pivot.x + (corner.x - pivot.x) * 1.25, y: pivot.y + (corner.y - pivot.y) * 1.25)
            )
            let ratio = (letterHeight(heading) ?? 0) / lettersBefore
            expect(abs(ratio - 1.25) <= 0.04, "Dragging a corner outwards makes the letters larger.")
            if let after = centre(heading) {
                expect(
                    hypot(after.x - middle.x, after.y - middle.y) <= 1.5,
                    "Resizing keeps the middle of the text where it was."
                )
            }
        } else {
            expect(false, "Selected text has corner handles.")
        }

        // Drag the round handle to turn: 30° clockwise as seen on the screen.
        var turnedFrom: Double?
        if let before = element(heading),
           let grips = hand.handles(for: before, layout: layout(), profile: profile),
           let middle = centre(heading) {
            let pivot = layout().point(middle)
            let angle = CGFloat.pi / 6
            let dx = grips.rotate.x - pivot.x
            let dy = grips.rotate.y - pivot.y
            drag(
                from: grips.rotate,
                to: CGPoint(
                    x: pivot.x + dx * cos(angle) - dy * sin(angle),
                    y: pivot.y + dx * sin(angle) + dy * cos(angle)
                )
            )
            let change = ((element(heading)?.rotationDegrees ?? 0) - before.rotationDegrees) * Double.pi / 180
            expect(
                abs(sin(change) + 0.5) <= 0.03 && abs(cos(change) - cos(Double.pi / 6)) <= 0.03,
                "The round handle turns text with the pointer."
            )
            turnedFrom = before.rotationDegrees
        } else {
            expect(false, "Selected text has a round handle.")
        }

        // Undo and redo the turn.
        if let turnedFrom {
            let turned = element(heading)?.rotationDegrees ?? 0
            model.studioUndo()
            expect(abs((element(heading)?.rotationDegrees ?? .nan) - turnedFrom) <= 0.001, "Undo takes back the turn.")
            model.studioRedo()
            expect(abs((element(heading)?.rotationDegrees ?? .nan) - turned) <= 0.001, "Redo turns it again.")
        }

        // Draw two lines: they make one drawing, where they were drawn.
        let before = model.page.elements.count
        model.studioShow(.draw)
        expect(model.studioDrawingActive, "The Draw panel starts drawing.")
        let from = PlotPoint(x: model.page.format.widthMm * 0.15, y: model.page.format.heightMm * 0.12)
        let to = PlotPoint(x: model.page.format.widthMm * 0.45, y: model.page.format.heightMm * 0.22)
        drag(from: layout().point(from), to: layout().point(to))
        expect(model.page.elements.count == before + 1, "A drag while drawing adds a drawing.")
        drag(
            from: layout().point(PlotPoint(x: from.x, y: to.y)),
            to: layout().point(PlotPoint(x: to.x, y: from.y))
        )
        expect(model.page.elements.count == before + 1, "A second line joins the same drawing.")
        if let id = model.studioDrawingID, let item = element(id),
           let box = ElementGeometry.localBox(of: item, profile: profile) {
            let bounds = ElementGeometry.paperBounds(of: item, box: box)
            expect(
                abs(bounds.minX - from.x) <= 1.5 && abs(bounds.maxX - to.x) <= 1.5
                    && abs(bounds.minY - from.y) <= 1.5 && abs(bounds.maxY - to.y) <= 1.5,
                "The drawing sits where it was drawn."
            )
            model.studioFinishDrawing()
            expect(!model.studioDrawingActive, "Finish drawing stops drawing.")
            expect(model.selectedElementID == id, "Finish drawing selects the drawing.")
        } else {
            expect(false, "The drawing is on the page.")
        }

        expect(!model.hasBlockingTextOverflow, "The edited design has no text overflowing its box.")
        expect(model.pageHasVisiblePlotContent, "The edited design has something to plot.")
        return failures
    }

    /// Reads a small PNG the way the Picture panel does and traces it. The picture is
    /// white with one dark block in its top-left corner, so a bitmap read upside down
    /// or mirrored shows.
    /// Checks that every lettering was built into this app and writes with the pen:
    /// the handwriting fonts are files in the app, not code, so they can go missing.
    static func letterings() -> [String] {
        var failures: [String] = []
        for font in StrokeFontLibrary.all {
            let job = SingleLineText.plotJob(
                text: "Quick é", heightMm: 10, origin: PlotPoint(x: 0, y: 0),
                letterSpacing: font.naturalLetterSpacingEm, font: font
            )
            if job.polylines.count < 5 { failures.append("The \(font.displayName) lettering draws nothing.") }
            if font.category != .classic, font.glyph(for: "é") == nil {
                failures.append("The \(font.displayName) lettering has no accented letters.")
            }
        }
        if HandFonts.licenceText == nil { failures.append("The handwriting fonts' licence is not in the app.") }
        return failures
    }

    static func picture() -> [String] {
        let width = 64
        let height = 48
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return ["A test picture can be drawn."] }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        // CoreGraphics counts Y upwards: this is 4 px from the left and 4 px from the top.
        context.fill(CGRect(x: 4, y: height - 20, width: 24, height: 16))

        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(
                  data as CFMutableData, UTType.png.identifier as CFString, 1, nil
              )
        else { return ["A test picture can be written as a PNG."] }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return ["A test picture can be written as a PNG."] }

        guard let gray = StudioImage.gray(from: data as Data) else {
            return ["A PNG file is read as a picture."]
        }
        var failures: [String] = []
        func brightness(_ acrossFraction: Double, _ downFraction: Double) -> UInt8 {
            let column = min(Int(acrossFraction * Double(gray.width)), gray.width - 1)
            let row = min(Int(downFraction * Double(gray.height)), gray.height - 1)
            return gray.pixels[row * gray.width + column]
        }
        if brightness(0.25, 0.25) > 64 { failures.append("The dark block is at the top-left of the picture as read.") }
        if brightness(0.25, 0.8) < 192 { failures.append("The paper under the dark block is read as light.") }
        if brightness(0.8, 0.25) < 192 { failures.append("The paper beside the dark block is read as light.") }

        // Traced at 1 mm per pixel, the block's outline is 24 × 16 mm.
        if let traced = ImageTracer.trace(gray, options: ImageTraceOptions(), widthMm: Double(width)) {
            if abs(traced.widthMm - 24) > 2 || abs(traced.heightMm - 16) > 2 {
                failures.append("Tracing finds the dark block at its size.")
            }
        } else {
            failures.append("Tracing finds the dark block.")
        }
        return failures
    }
}
