import Foundation

/// A ready-made design: a paper size and the text and graphics on it, all editable.
public struct DesignTemplate: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let format: PageFormat
    let build: @Sendable (inout TemplateSheet) -> Void

    /// The template's elements for a sheet of its own format, on `layerID`.
    public func elements(layerID: UUID) -> [PageElement] {
        var sheet = TemplateSheet(format: format, layerID: layerID)
        build(&sheet)
        return sheet.elements
    }

    /// `page` with this template's paper size and content in place of its own. Pen
    /// layers and editor settings are kept, and the paper origin is kept where the new
    /// sheet still fits the bed from it.
    public func applied(to page: PageDocument, profile: MachineProfile) -> PageDocument {
        var next = page
        next.format = format
        next.bedOriginX = min(max(0, page.bedOriginX), max(0, profile.travelX - format.widthMm))
        next.bedOriginY = min(max(0, page.bedOriginY), max(0, profile.travelY - format.heightMm))
        let layerID = page.layers.filter(\.visible).sorted { $0.order < $1.order }.first?.id
            ?? page.defaultLayerID
        next.elements = elements(layerID: layerID)
        next.name = name
        next.applyTextBoxSizing()
        return next
    }
}

/// Places text and graphics on a template's sheet. Positions are in paper millimetres,
/// Y up, measured from the sheet's lower-left corner.
struct TemplateSheet {
    let format: PageFormat
    let layerID: UUID
    private(set) var elements: [PageElement] = []

    var width: Double { format.widthMm }
    var height: Double { format.heightMm }
    var centerX: Double { format.widthMm / 2 }

    init(format: PageFormat, layerID: UUID) {
        self.format = format
        self.layerID = layerID
    }

    /// Text in a box `width` wide whose top edge is `top` from the bottom of the sheet.
    /// The box grows downward with the text. Unless `wraps` is set, the letters are made
    /// smaller than `size` when a line would otherwise not fit the box.
    mutating func text(
        _ text: String,
        font: StrokeFont,
        size requested: Double,
        centerX: Double? = nil,
        top: Double,
        width: Double,
        alignment: TextAlignment = .center,
        lineSpacing: Double? = nil,
        wraps: Bool = false
    ) {
        let padding = 1.0
        var size = requested
        if !wraps {
            let widest = text.components(separatedBy: "\n").map {
                SingleLineText.measureWidthMm(
                    $0, heightMm: requested, letterSpacing: font.naturalLetterSpacingEm, font: font
                )
            }.max() ?? 0
            let available = width - 2 * padding
            if widest > available, widest > 0 {
                // Tenths of a millimetre, rounded down so the line is sure to fit.
                size = max(2, (requested * available / widest * 10).rounded(.down) / 10)
            }
        }
        var style = TextBoxStyle(fontSizeMm: size, heightMode: .automatic)
        style.fontName = font.id
        style.letterSpacingEm = font.naturalLetterSpacingEm
        style.alignment = alignment
        style.lineSpacingMm = lineSpacing ?? size * 0.45
        style.paragraphSpacingMm = size * 0.5
        style.paddingMm = padding
        elements.append(PageElement(
            name: String(text.prefix(40).replacingOccurrences(of: "\n", with: " ")),
            kind: .textBox(text: text, style: style),
            xMm: centerX ?? self.centerX,
            yMm: top,
            widthMm: width,
            heightMm: size * 2,
            anchor: .topCenter,
            layerID: layerID,
            zOrder: elements.count + 1
        ))
    }

    /// A library graphic centred on `centerX`, `centerY`. A graphic that is not
    /// adaptive keeps its proportions and takes its height from `width`.
    mutating func graphic(
        _ id: String,
        centerX: Double? = nil,
        centerY: Double,
        width: Double,
        height: Double? = nil,
        rotation: Double = 0
    ) {
        guard let graphic = DesignGraphics.graphic(id: id) else { return }
        let resolvedHeight = height ?? width * graphic.defaultHeightMm / graphic.defaultWidthMm
        elements.append(PageElement(
            name: graphic.name,
            kind: .paths(graphic.artwork(widthMm: width, heightMm: resolvedHeight)),
            xMm: centerX ?? self.centerX,
            yMm: centerY,
            widthMm: width,
            heightMm: resolvedHeight,
            rotationDegrees: rotation,
            lockAspect: !graphic.adaptive,
            anchor: .center,
            layerID: layerID,
            zOrder: elements.count + 1
        ))
    }

    /// A border set in from every edge of the sheet by `inset`.
    mutating func border(_ id: String, inset: Double) {
        graphic(id, centerY: height / 2, width: width - 2 * inset, height: height - 2 * inset)
    }
}

/// The ready-made designs offered in the design studio.
public enum DesignTemplates {
    public static let all: [DesignTemplate] = [
        thankYou, birthday, invitation, saveTheDate, envelope, placeCard, giftTag,
        sign, note, certificate, menu,
    ]

    public static func template(id: String) -> DesignTemplate? {
        all.first { $0.id == id }
    }

    private static var sans: StrokeFont { StrokeFontLibrary.sans }
    private static var sansBold: StrokeFont { StrokeFontLibrary.sansBold }
    private static var serif: StrokeFont { StrokeFontLibrary.serif }
    private static var serifItalic: StrokeFont { StrokeFontLibrary.serifItalic }
    private static var script: StrokeFont { StrokeFontLibrary.script }
    private static var scriptBold: StrokeFont { StrokeFontLibrary.scriptBold }
    private static var gothic: StrokeFont { StrokeFontLibrary.gothic }

    static let thankYou = DesignTemplate(
        id: "thank-you",
        name: "Thank-you card",
        summary: "A5 card with a border, a heading and a short message.",
        format: .a5Landscape
    ) { sheet in
        sheet.border("frame.rounded", inset: 8)
        sheet.text("Thank you", font: scriptBold, size: 22, top: 114, width: 180)
        sheet.graphic("line.heart", centerY: 72, width: 90, height: 9)
        sheet.text("for the lovely gift\nand for thinking of us", font: sans, size: 6, top: 60, width: 170)
        sheet.text("Your name", font: script, size: 9, top: 32, width: 120)
    }

    static let birthday = DesignTemplate(
        id: "birthday",
        name: "Birthday card",
        summary: "A5 card with bunting, balloons and a greeting.",
        format: .a5Landscape
    ) { sheet in
        sheet.graphic("party.bunting", centerY: 128, width: 190, height: 20)
        sheet.graphic("party.balloons", centerX: 34, centerY: 60, width: 44)
        sheet.text("Happy Birthday", font: scriptBold, size: 16, centerX: 128, top: 102, width: 144)
        sheet.text("Dear Alex", font: sansBold, size: 9, centerX: 128, top: 68, width: 144)
        sheet.text("Wishing you a wonderful day", font: sans, size: 5.5, centerX: 128, top: 46, width: 144)
        sheet.graphic("party.cake", centerX: 128, centerY: 20, width: 22)
    }

    static let invitation = DesignTemplate(
        id: "invitation",
        name: "Invitation",
        summary: "Square card with a notched border and the details.",
        format: .invitation
    ) { sheet in
        sheet.border("frame.notched", inset: 8)
        sheet.text("You are invited", font: scriptBold, size: 12, top: 118, width: 104)
        sheet.graphic("line.diamond", centerY: 92, width: 70, height: 6)
        sheet.text("to celebrate with us", font: serifItalic, size: 6, top: 84, width: 104)
        sheet.text(
            "Saturday 14 June, 7 pm\n12 Garden Road\nRSVP 050 000 0000",
            font: serif, size: 5, top: 64, width: 104
        )
    }

    static let saveTheDate = DesignTemplate(
        id: "save-the-date",
        name: "Save the date",
        summary: "Square card with a wreath around the date.",
        format: .invitation
    ) { sheet in
        sheet.graphic("nature.wreath", centerY: 82, width: 124)
        sheet.text("Save the date", font: script, size: 7, top: 104, width: 62)
        sheet.text("14 . 06 . 2027", font: serif, size: 7, top: 88, width: 62)
        sheet.text("Maya & Omar", font: scriptBold, size: 7, top: 72, width: 62)
        sheet.text("Invitation to follow", font: sans, size: 4, top: 14, width: 120)
    }

    static let envelope = DesignTemplate(
        id: "envelope",
        name: "Envelope",
        summary: "DL envelope with the address and a return address.",
        format: .envelopeDL
    ) { sheet in
        sheet.text(
            "From: Your name\nYour street 1\nYour city",
            font: sans, size: 3.5, centerX: 44, top: 102, width: 72, alignment: .left
        )
        sheet.text(
            "Recipient Name\n12 Garden Road\nApartment 3\nDubai",
            font: script, size: 7, centerX: 142, top: 68, width: 120, alignment: .left
        )
    }

    static let placeCard = DesignTemplate(
        id: "place-card",
        name: "Place card",
        summary: "A name and a table number for a place setting.",
        format: .placeCard
    ) { sheet in
        sheet.text("Guest Name", font: scriptBold, size: 10, top: 40, width: 92)
        sheet.graphic("line.diamond", centerY: 18, width: 56, height: 5)
        sheet.text("Table 4", font: sans, size: 4, top: 13, width: 60)
    }

    static let giftTag = DesignTemplate(
        id: "gift-tag",
        name: "Gift tag",
        summary: "To and From lines beside a heart.",
        format: .placeCard
    ) { sheet in
        sheet.border("frame.rounded", inset: 3)
        sheet.graphic("shape.heart", centerX: 20, centerY: 25, width: 20)
        sheet.text("To", font: script, size: 6, centerX: 46, top: 39, width: 24, alignment: .left)
        sheet.graphic("line.straight", centerX: 70, centerY: 30, width: 44, height: 2)
        sheet.text("From", font: script, size: 6, centerX: 46, top: 23, width: 24, alignment: .left)
        sheet.graphic("line.straight", centerX: 75, centerY: 14, width: 34, height: 2)
    }

    static let sign = DesignTemplate(
        id: "sign",
        name: "Sign",
        summary: "A4 sign with a large heading and a line below it.",
        format: .a4OnTA4Bed
    ) { sheet in
        sheet.border("frame.double", inset: 10)
        sheet.graphic("shape.star", centerX: 34, centerY: 168, width: 16)
        sheet.graphic("shape.star", centerX: 263, centerY: 168, width: 16)
        sheet.text("WELCOME", font: sansBold, size: 34, top: 148, width: 230)
        sheet.graphic("line.wavy", centerY: 92, width: 180, height: 6)
        sheet.text("Please come in", font: serifItalic, size: 13, top: 78, width: 250)
        sheet.text("Open daily 9 am to 6 pm", font: sans, size: 7, top: 44, width: 250)
    }

    static let note = DesignTemplate(
        id: "note",
        name: "Handwritten note",
        summary: "A5 letter in joined handwriting.",
        format: .a5Landscape
    ) { sheet in
        sheet.text("Dear friend,", font: script, size: 8, top: 132, width: 174, alignment: .left)
        sheet.text(
            "Just a short note to say how much I enjoyed seeing you last week. "
                + "Let us not leave it so long next time.",
            font: script, size: 6, top: 110, width: 174, alignment: .left, lineSpacing: 5, wraps: true
        )
        sheet.text("With love,\nYour name", font: script, size: 7, centerX: 152, top: 56, width: 80, alignment: .left)
        sheet.graphic("nature.branch", centerX: 52, centerY: 30, width: 60)
    }

    static let certificate = DesignTemplate(
        id: "certificate",
        name: "Certificate",
        summary: "A4 certificate with a scalloped border and signature lines.",
        format: .a4OnTA4Bed
    ) { sheet in
        sheet.border("frame.scalloped", inset: 8)
        sheet.text("Certificate", font: gothic, size: 22, top: 172, width: 250)
        sheet.text("of achievement", font: serifItalic, size: 9, top: 138, width: 200)
        sheet.text("awarded to", font: sans, size: 5, top: 116, width: 200)
        sheet.text("Recipient Name", font: scriptBold, size: 15, top: 102, width: 240)
        sheet.graphic("line.straight", centerY: 70, width: 150, height: 2)
        sheet.text("for outstanding work", font: serif, size: 6, top: 62, width: 220)
        sheet.graphic("line.straight", centerX: 82, centerY: 30, width: 70, height: 2)
        sheet.text("Date", font: sans, size: 4, centerX: 82, top: 27, width: 70)
        sheet.graphic("line.straight", centerX: 215, centerY: 30, width: 70, height: 2)
        sheet.text("Signature", font: sans, size: 4, centerX: 215, top: 27, width: 70)
    }

    static let menu = DesignTemplate(
        id: "menu",
        name: "Menu",
        summary: "A5 menu with a title beside three courses.",
        format: .a5Landscape
    ) { sheet in
        sheet.text("Menu", font: scriptBold, size: 20, centerX: 54, top: 104, width: 84)
        sheet.graphic("line.loop", centerX: 54, centerY: 66, width: 64, height: 8)
        sheet.graphic("nature.branch", centerX: 54, centerY: 42, width: 50)
        sheet.graphic("line.straight", centerX: 104, centerY: 74, width: 112, height: 2, rotation: 90)
        sheet.text("STARTER", font: sansBold, size: 4.5, centerX: 156, top: 126, width: 92)
        sheet.text("Roasted tomato soup", font: serifItalic, size: 5.5, centerX: 156, top: 116, width: 92)
        sheet.text("MAIN", font: sansBold, size: 4.5, centerX: 156, top: 92, width: 92)
        sheet.text("Grilled sea bass with lemon", font: serifItalic, size: 5.5, centerX: 156, top: 82, width: 92)
        sheet.text("DESSERT", font: sansBold, size: 4.5, centerX: 156, top: 58, width: 92)
        sheet.text("Date and orange cake", font: serifItalic, size: 5.5, centerX: 156, top: 48, width: 92)
    }
}
