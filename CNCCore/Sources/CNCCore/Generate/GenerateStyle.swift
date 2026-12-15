import Foundation

/// The kinds of drawing the Generate panel offers.
public enum GenerateStyle: String, CaseIterable, Sendable, Identifiable {
    case blueprint
    case patent
    case floorPlan
    case lineArt

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .blueprint: return "Blueprint"
        case .patent: return "Patent drawing"
        case .floorPlan: return "Floor plan"
        case .lineArt: return "Line art"
        }
    }

    /// One line for the style picker.
    public var summary: String {
        switch self {
        case .blueprint: return "Views, dimensions and a title block"
        case .patent: return "Numbered parts and FIG. captions"
        case .floorPlan: return "Walls, doors, rooms and a scale bar"
        case .lineArt: return "A single-line illustration"
        }
    }

    /// An idea to show in the empty prompt box.
    public var exampleIdea: String {
        switch self {
        case .blueprint: return "A vintage 35 mm film camera, front and side views"
        case .patent: return "A mechanical pencil sharpener with a hand crank"
        case .floorPlan: return "A small cabin with one bedroom and a wood stove"
        case .lineArt: return "A sailing boat on a calm sea, mountains behind"
        }
    }

    /// What the style asks of the drawing. Sent to the model as written.
    public var guidance: String {
        switch self {
        case .blueprint:
            return """
            A technical blueprint sheet of the subject. Show it in orthographic views (front, side and top, \
            as many as fit well) or as a cutaway, lined up with each other the way a draughtsman would. Add \
            dashed centre lines, dimension lines with extension lines and small open arrowheads, leader lines \
            to labelled parts, and 45 degree section hatching where a part is cut. Frame the sheet with a \
            border and put a title block in the lower right corner with the title, scale, sheet number and \
            drawn-by fields. Dimensions should be plausible for the subject but are decorative.
            """
        case .patent:
            return """
            A patent-style figure of the subject. One or two views in clean outline, with reference numerals \
            (10, 12, 14 and so on) set clear of the subject and joined to their parts by thin lead lines. \
            Shade with sparse parallel hatch lines on the sides away from the light, never with dense \
            cross-hatching. Put a caption such as FIG. 1 beneath each view. No border, no title block and no \
            dimensions.
            """
        case .floorPlan:
            return """
            An architectural floor plan. Draw walls as double lines, doors as a leaf with its quarter-circle \
            swing, and windows as three thin lines within the wall. Label each room in capitals, with its \
            size beneath in smaller letters. Run a few overall dimension strings outside the walls. Add \
            furniture and fixtures in light outline, a north arrow and a scale bar. No border.
            """
        case .lineArt:
            return """
            A single-line illustration of the subject. Use confident contour lines, and suggest depth and \
            shadow with line density and hatching instead of outlining everything. No lettering unless the \
            idea asks for words, no border and no title block.
            """
        }
    }
}
