import Foundation

/// One field of a fillable form, as the form's file describes it.
public struct FormField: Equatable, Sendable, Codable, Identifiable {
    public enum Kind: String, Equatable, Sendable, Codable {
        case text
        case checkbox
    }

    /// Its place among the page's fields.
    public var id: Int
    public var name: String
    public var kind: Kind
    /// The field's box in the form's own millimetres as it is read: from its lower-left
    /// corner, Y up.
    public var xMm: Double
    public var yMm: Double
    public var widthMm: Double
    public var heightMm: Double
    /// A text field made for more than one line.
    public var multiline: Bool

    public init(
        id: Int, name: String, kind: Kind, xMm: Double, yMm: Double, widthMm: Double, heightMm: Double,
        multiline: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.xMm = xMm
        self.yMm = yMm
        self.widthMm = widthMm
        self.heightMm = heightMm
        self.multiline = multiline
    }
}

/// A printed form to write on: a picture of it behind the page, never plotted.
///
/// A plotter's bed is wider than it is deep, so a portrait form lies on it turned a
/// quarter turn anticlockwise, its top edge at the sheet's left. The form's own
/// coordinates ("upright": millimetres from its lower-left corner as it is read, Y up)
/// and the sheet's ("paper") are kept apart, and this type converts between them.
public struct PageForm: Equatable, Sendable, Codable {
    public var name: String
    /// A picture of the form as it is read, covering the whole sheet.
    public var image: Data
    /// The form's size as it is read.
    public var widthMm: Double
    public var heightMm: Double
    /// The form lies on the bed a quarter turn anticlockwise from how it is read.
    public var turned: Bool
    public var fields: [FormField]
    /// Which page of its file this is, from 1, and how many the file has.
    public var pageNumber: Int
    public var pageCount: Int

    public init(
        name: String, image: Data, widthMm: Double, heightMm: Double, fields: [FormField] = [],
        pageNumber: Int = 1, pageCount: Int = 1
    ) {
        self.name = name
        self.image = image
        self.widthMm = max(1, widthMm)
        self.heightMm = max(1, heightMm)
        turned = heightMm > widthMm
        self.fields = fields
        self.pageNumber = pageNumber
        self.pageCount = max(1, pageCount)
    }

    /// The form's size as it lies on the bed.
    public var lyingWidthMm: Double { turned ? heightMm : widthMm }
    public var lyingHeightMm: Double { turned ? widthMm : heightMm }

    /// The paper to plot on: the part of the lying form, from its lower-left corner,
    /// that a plotter with this travel reaches. A page has to fit the bed, so what lies
    /// beyond is off the page.
    public func sheet(travelXMm: Double, travelYMm: Double) -> PageFormat {
        func whole(_ value: Double) -> String {
            let tenth = (value * 10).rounded() / 10
            return tenth.rounded() == tenth ? String(Int(tenth)) : String(format: "%.1f", tenth)
        }
        return PageFormat(
            id: "form",
            name: "Form, \(whole(widthMm)) × \(whole(heightMm)) mm",
            widthMm: min(lyingWidthMm, max(1, travelXMm)),
            heightMm: min(lyingHeightMm, max(1, travelYMm))
        )
    }

    /// A point on the form as it is read, as a point on the sheet as it lies.
    public func paper(_ upright: PlotPoint) -> PlotPoint {
        turned ? PlotPoint(x: heightMm - upright.y, y: upright.x) : PlotPoint(x: upright.x, y: upright.y)
    }

    /// A point on the sheet as it lies, as a point on the form as it is read.
    public func upright(_ paper: PlotPoint) -> PlotPoint {
        turned ? PlotPoint(x: paper.y, y: heightMm - paper.x) : PlotPoint(x: paper.x, y: paper.y)
    }

    /// How far writing is turned on the sheet so that it reads along the form.
    public var writingDegrees: Double { turned ? 90 : 0 }

    /// Strips along the form's edges, as it is read, that the pen cannot reach.
    public struct Margins: Equatable, Sendable {
        public var leftMm = 0.0
        public var rightMm = 0.0
        public var topMm = 0.0
        public var bottomMm = 0.0

        public var isEmpty: Bool { leftMm + rightMm + topMm + bottomMm < 0.05 }
    }

    /// What of the form, as it is read, lies beyond the paper and so beyond the pen.
    public func beyond(_ paper: PageFormat) -> Margins {
        let overWidth = max(0, lyingWidthMm - paper.widthMm)
        let overHeight = max(0, lyingHeightMm - paper.heightMm)
        var lost = Margins()
        if turned {
            // The sheet's far end is the form's bottom, and its far side the form's right.
            lost.bottomMm = overWidth
            lost.rightMm = overHeight
        } else {
            lost.rightMm = overWidth
            lost.topMm = overHeight
        }
        return lost
    }
}

extension PageDocument {
    /// Puts a form behind the page and makes the paper the part of it the plotter
    /// reaches, or takes the form away and leaves the paper as it is. Pens and what is written stay.
    public mutating func use(form: PageForm?, travelXMm: Double, travelYMm: Double) {
        self.form = form
        if let form { format = form.sheet(travelXMm: travelXMm, travelYMm: travelYMm) }
    }
}

/// Builds what is written on a form.
public enum FormFill {
    /// The height of a capital letter for writing placed by hand.
    public static let letterMm = 3.5
    /// The size of a tick or a cross placed by hand.
    public static let markMm = 4.0
    public static let fontName = WriteStyle.defaultFontName

    public enum Mark: String, CaseIterable, Sendable, Identifiable {
        case tick, cross

        public var id: String { rawValue }
    }

    /// The name an element made for a field carries, so the field finds it again.
    public static func name(of field: FormField) -> String {
        "Form field \(field.id + 1)"
    }

    public static func element(for field: FormField, on page: PageDocument) -> PageElement? {
        let name = name(of: field)
        return page.elements.first { $0.name == name }
    }

    /// Writing that starts at a point on the form as it is read, centred on it in height.
    public static func text(
        _ words: String, at upright: PlotPoint, on page: PageDocument, layerID: UUID,
        fontName: String = FormFill.fontName, letterMm: Double = FormFill.letterMm
    ) -> PageElement? {
        guard let form = page.form else { return nil }
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        let style = boxStyle(fontName: fontName, letterMm: letterMm)
        // Room to type a little more before the line has to wrap.
        let width = lineWidth(words, style: style) + letterMm * 4
        var element = textBox(words, name: words, style: style, widthMm: width, on: page, layerID: layerID)
        place(&element, localX: 0, localY: element.heightMm / 2, at: upright, on: form)
        return element
    }

    /// Writing inside a field: as large as the field allows, smaller if the words need it.
    public static func text(
        _ words: String, in field: FormField, on page: PageDocument, layerID: UUID,
        fontName: String = FormFill.fontName
    ) -> PageElement? {
        guard let form = page.form else { return nil }
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        let inset = min(1, field.widthMm * 0.05)
        let width = max(1, field.widthMm - 2 * inset)
        var letter = field.multiline ? min(letterMm, field.heightMm * 0.5) : min(max(field.heightMm * 0.5, 2), 5)
        var style = boxStyle(fontName: fontName, letterMm: letter)
        func fits() -> Bool {
            if field.multiline {
                return TextLayoutEngine.layout(text: words, boxWidthMm: width, boxHeightMm: 100_000, style: style)
                    .contentHeightMm <= field.heightMm
            }
            return lineWidth(words, style: style) <= width
        }
        while !fits(), letter > 1.5 {
            letter = max(1.5, letter * 0.92)
            style = boxStyle(fontName: fontName, letterMm: letter)
        }
        var element = textBox(words, name: name(of: field), style: style, widthMm: width, on: page, layerID: layerID)
        if field.multiline {
            // From the field's top-left corner, down.
            place(
                &element, localX: 0, localY: element.heightMm,
                at: PlotPoint(x: field.xMm + inset, y: field.yMm + field.heightMm), on: form
            )
        } else {
            place(
                &element, localX: 0, localY: element.heightMm / 2,
                at: PlotPoint(x: field.xMm + inset, y: field.yMm + field.heightMm / 2), on: form
            )
        }
        return element
    }

    /// A tick or a cross centred on a point on the form as it is read.
    public static func mark(
        _ mark: Mark, at upright: PlotPoint, sizeMm: Double = FormFill.markMm, on page: PageDocument, layerID: UUID
    ) -> PageElement? {
        guard let form = page.form else { return nil }
        let size = max(1, sizeMm)
        var element = PageElement(
            name: mark == .tick ? "Tick" : "Cross",
            kind: .paths(art(mark, sizeMm: size)),
            xMm: 0, yMm: 0, widthMm: size, heightMm: size,
            lockAspect: true, anchor: .bottomLeft, layerID: layerID,
            zOrder: DesignStudio.nextZOrder(in: page)
        )
        place(&element, localX: size / 2, localY: size / 2, at: upright, on: form)
        return element
    }

    /// A tick or a cross filling most of a checkbox.
    public static func mark(_ mark: Mark, in field: FormField, on page: PageDocument, layerID: UUID) -> PageElement? {
        let size = max(1, min(field.widthMm, field.heightMm) * 0.8)
        guard var element = FormFill.mark(
            mark, at: PlotPoint(x: field.xMm + field.widthMm / 2, y: field.yMm + field.heightMm / 2),
            sizeMm: size, on: page, layerID: layerID
        ) else { return nil }
        element.name = name(of: field)
        return element
    }

    // MARK: Pieces

    private static func art(_ mark: Mark, sizeMm size: Double) -> PathArtwork {
        switch mark {
        case .tick:
            return PathArtwork(
                widthMm: size, heightMm: size,
                strokes: [[size * 0.08, size * 0.5, size * 0.38, size * 0.12, size * 0.94, size * 0.9]]
            )
        case .cross:
            return PathArtwork(
                widthMm: size, heightMm: size,
                strokes: [
                    [size * 0.1, size * 0.1, size * 0.9, size * 0.9],
                    [size * 0.1, size * 0.9, size * 0.9, size * 0.1],
                ]
            )
        }
    }

    private static func boxStyle(fontName: String, letterMm: Double) -> TextBoxStyle {
        var style = TextBoxStyle(fontSizeMm: letterMm, heightMode: .automatic)
        style.fontName = fontName
        style.letterSpacingEm = StrokeFontLibrary.resolve(fontName).naturalLetterSpacingEm
        style.alignment = .left
        style.lineSpacingMm = letterMm * 0.5
        style.paragraphSpacingMm = letterMm * 0.5
        style.paddingMm = 0
        return style
    }

    private static func lineWidth(_ words: String, style: TextBoxStyle) -> Double {
        let font = StrokeFontLibrary.resolve(style.fontName)
        return words.components(separatedBy: "\n").map {
            SingleLineText.measureWidthMm($0, heightMm: style.fontSizeMm, letterSpacing: style.letterSpacingEm, font: font)
        }.max() ?? 0
    }

    /// A text box at the sheet's corner, unturned, with the height its words need.
    private static func textBox(
        _ words: String, name: String, style: TextBoxStyle, widthMm: Double, on page: PageDocument, layerID: UUID
    ) -> PageElement {
        let element = PageElement(
            name: name, kind: .textBox(text: words, style: style),
            xMm: 0, yMm: 0, widthMm: max(1, widthMm), heightMm: style.fontSizeMm * 2,
            anchor: .bottomLeft, layerID: layerID, zOrder: DesignStudio.nextZOrder(in: page)
        )
        var scratch = page
        scratch.elements = [element]
        _ = scratch.applyTextBoxSizing()
        return scratch.elements[0]
    }

    /// Turns the element to read along the form and moves it so that a point of its
    /// own box lands on a point of the form as it is read.
    private static func place(
        _ element: inout PageElement, localX: Double, localY: Double, at upright: PlotPoint, on form: PageForm
    ) {
        element.rotationDegrees = form.writingDegrees
        let now = ElementGeometry.paperPoint(element, localX: localX, localY: localY)
        let wanted = form.paper(upright)
        element.xMm += wanted.x - now.x
        element.yMm += wanted.y - now.y
    }
}
