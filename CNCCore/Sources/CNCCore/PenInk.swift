import Foundation

/// What a pen leaves on paper: how wide its line is, and what colour to call it.
extension PenPreset {
    public static let defaultTipWidthMm = 0.5
    public static let tipWidthRange: ClosedRange<Double> = 0.05...5

    /// The tip sizes pens are commonly sold in, in millimetres.
    public static let tipSizes: [Double] = [0.1, 0.2, 0.3, 0.5, 0.7, 1.0]

    /// Common ink colours, each with the name used when asking for that pen.
    public static let inkPalette: [(name: String, hex: String)] = [
        ("black", "#111111"),
        ("grey", "#7F8C8D"),
        ("blue", "#1B3A6B"),
        ("light blue", "#2E86C1"),
        ("green", "#1E8449"),
        ("red", "#C0392B"),
        ("orange", "#E67E22"),
        ("purple", "#6C3483"),
        ("brown", "#6E4B2A"),
    ]

    static func clampedTip(_ width: Double) -> Double {
        guard width.isFinite else { return defaultTipWidthMm }
        return min(max(width, tipWidthRange.lowerBound), tipWidthRange.upperBound)
    }

    /// Red, green and blue (0–255) of a `#RRGGBB` or `#RGB` colour.
    public static func rgb(hex: String) -> (r: Int, g: Int, b: Int)? {
        var digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return (Int((value >> 16) & 0xFF), Int((value >> 8) & 0xFF), Int(value & 0xFF))
    }

    /// The everyday name of this pen's colour: the nearest ink in the palette.
    public var colorName: String? {
        guard let own = Self.rgb(hex: colorHex) else { return nil }
        func distance(_ hex: String) -> Int {
            guard let ink = Self.rgb(hex: hex) else { return .max }
            let dr = own.r - ink.r, dg = own.g - ink.g, db = own.b - ink.b
            return 2 * dr * dr + 4 * dg * dg + 3 * db * db
        }
        return Self.inkPalette.min { distance($0.hex) < distance($1.hex) }?.name
    }

    /// Tip width as a person would say it: "0.3 mm", "1 mm".
    public var tipLabel: String { Self.tipLabel(tipWidthMm) }

    public static func tipLabel(_ width: Double) -> String {
        var text = String(format: "%.2f", width)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return "\(text) mm"
    }

    /// Enough to pick the pen out of a pot: "Fineliner 0.3 mm, black".
    public var summary: String {
        let base = "\(name) \(tipLabel)"
        guard let colorName else { return base }
        return "\(base), \(colorName)"
    }
}
