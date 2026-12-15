import Foundation

/// A pen the generated drawing may use. `number` is its place in the job, counted from 1.
public struct GeneratePen: Equatable, Sendable {
    public var number: Int
    public var name: String
    public var tipWidthMm: Double
    public var colorName: String

    public init(number: Int, name: String, tipWidthMm: Double, colorName: String) {
        self.number = number
        self.name = name
        self.tipWidthMm = tipWidthMm
        self.colorName = colorName
    }
}

/// What the user asked the Generate panel for, with the sheet and pens it is drawn for.
public struct GenerateRequest: Equatable, Sendable {
    public var idea: String
    public var style: GenerateStyle
    /// The area the drawing may use, in millimetres.
    public var widthMm: Double
    public var heightMm: Double
    public var pens: [GeneratePen]

    public init(idea: String, style: GenerateStyle, widthMm: Double, heightMm: Double, pens: [GeneratePen]) {
        self.idea = idea
        self.style = style
        self.widthMm = widthMm
        self.heightMm = heightMm
        self.pens = pens
    }
}

/// The words sent to the model. `GeneratedDesign.parse` reads the reply these ask for.
public enum GeneratePrompt {
    public static let system = """
    You draw for a pen plotter. Your reply goes straight into a program that turns SVG into pen strokes, \
    so reply with one complete SVG document and nothing else: no words before or after it and no code fence.

    What the plotter can and cannot do
    - It draws lines with a real pen on paper. There is no fill, no grey, no gradient and no opacity. \
    Anything that should read as tone has to be drawn as lines: hatching, cross-hatching or contour lines.
    - Each pen draws one fixed line width, given in the request. A stroke-width you write is ignored; \
    choose the pen instead.
    - Lines closer together than the pen is wide run into a blot, so keep hatch lines at least two pen \
    widths apart.
    - Every change of pen is a pause while a person swaps the pen by hand, so each pen's lines all go \
    in that pen's one group.

    The SVG to write
    - Root: <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 W H">, with W and H the drawing area \
    from the request. One unit is one millimetre. Keep every line inside the viewBox.
    - One group for each pen you use, directly inside the root: <g id="pen-1"> ... </g>, then \
    <g id="pen-2"> ... </g>. Use only pens the request lists.
    - Inside them use path, line, polyline, polygon, rect, circle, ellipse and text, and g with a \
    transform of translate, rotate or scale to place repeated or turned parts.
    - These are ignored, so do not rely on them: style elements and CSS classes, defs, use, symbol, \
    marker, clipPath, mask, pattern, image and filters. Write a repeated part out each time.
    - Dashed lines: put stroke-dasharray="4 2" (millimetres) on the element or its group. Use them for \
    hidden edges and centre lines.
    - Arrowheads are small open V shapes drawn with two short lines.
    - Lettering: <text x="" y="" font-size="" text-anchor="">. It is drawn in a single-stroke drafting \
    letter about 0.7 of the font-size tall. font-size is in millimetres; use 2.5 or more so it stays \
    readable. Use plain ASCII letters, digits and punctuation: write "dia 40", "45 deg" and "x" for by.

    Draw it well
    Someone will plot this and pin it up, so compose it for the sheet: fill the area, balance the parts, \
    and line up what should line up. Work out the real proportions and construction of the subject before \
    drawing, and give it the detail a careful draughtsman would, with enough lines that it rewards a close \
    look. Check that parts meet where they should and that lettering does not run over the drawing.

    Leave room to finish
    Your thinking and the SVG share one fixed allowance, and a drawing that is cut off is lost. Settle the \
    layout and the main proportions briefly, then start the SVG and work out each coordinate as you write \
    it; do not draft the drawing in your head first. A finished drawing with less detail is worth far more \
    than a richer one that runs out.
    """

    public static func user(_ request: GenerateRequest) -> String {
        let width = number(request.widthMm)
        let height = number(request.heightMm)
        let pens = request.pens.map { pen in
            "- pen-\(pen.number): \(pen.name), \(PenPreset.tipLabel(pen.tipWidthMm)), \(pen.colorName): "
                + role(of: pen, among: request.pens)
        }
        return """
        Drawing area: \(width) × \(height) mm, so viewBox="0 0 \(width) \(height)". The paper's margin is \
        already taken off, so use the whole area.

        Pens:
        \(pens.joined(separator: "\n"))

        Style: \(request.style.title). \(request.style.guidance)

        Draw: \(request.idea.trimmingCharacters(in: .whitespacesAndNewlines))
        """
    }

    /// A follow-up asking for a change to the drawing already made.
    public static func refine(_ note: String) -> String {
        """
        Change the drawing: \(note.trimmingCharacters(in: .whitespacesAndNewlines))

        Reply with the complete revised SVG for the same drawing area and pens, and nothing else.
        """
    }

    /// What a pen is for in the drawing: the broadest draws the outlines, the finest the detail.
    public static func role(of pen: GeneratePen, among pens: [GeneratePen]) -> String {
        guard pens.count > 1 else { return "everything" }
        let widths = pens.map(\.tipWidthMm)
        let broadest = widths.max() ?? pen.tipWidthMm
        let finest = widths.min() ?? pen.tipWidthMm
        if broadest - finest < 0.05 {
            return pen.number == pens.map(\.number).min()
                ? "the main drawing"
                : "accent colour for a few parts that should stand out"
        }
        if pen.tipWidthMm >= broadest - 0.001 {
            return "main outlines, the border and the title"
        }
        if pen.tipWidthMm <= finest + 0.001 {
            return "dimension lines, hatching, lettering and fine detail"
        }
        return "secondary lines and inner edges"
    }

    /// Millimetres to a tenth, without a trailing ".0".
    static func number(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}
