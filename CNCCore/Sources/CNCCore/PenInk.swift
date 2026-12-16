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
        ("blue", "#1B3A6B"),
        ("red", "#C0392B"),
        ("green", "#1E8449"),
        ("light blue", "#2E86C1"),
        ("orange", "#E67E22"),
        ("purple", "#6C3483"),
        ("brown", "#6E4B2A"),
        ("grey", "#7F8C8D"),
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
        if tool == .knife {
            guard let material = knife.material else { return name }
            return "\(name) for \(material.label.lowercased())"
        }
        let base = "\(name) \(tipLabel)"
        guard let colorName else { return base }
        return "\(base), \(colorName)"
    }
}

extension PageDocument {
    /// Visible pen layers, in the order they plot.
    public var penLayers: [PageLayer] {
        layers.filter(\.visible).sorted { $0.order < $1.order }
    }

    /// A pen to add to the page: a fine tip in the first ink colour no pen here uses.
    public func nextPen() -> PenPreset {
        let used = Set(layers.compactMap(\.pen.colorName))
        let palette = PenPreset.inkPalette
        let ink = palette.first { !used.contains($0.name) } ?? palette[layers.count % palette.count]
        var pen = PenPreset.fineliner
        pen.id = UUID()
        pen.colorHex = ink.hex
        return pen
    }

    /// Puts an element on another pen. False when either does not exist.
    @discardableResult
    public mutating func moveElement(_ id: UUID, toLayer layerID: UUID) -> Bool {
        guard layers.contains(where: { $0.id == layerID }),
              let index = elements.firstIndex(where: { $0.id == id }) else { return false }
        elements[index].layerID = layerID
        return true
    }
}

extension PageDocument {
    /// A pen can go when nothing is drawn with it and another pen remains.
    public func canRemoveLayer(_ id: UUID) -> Bool {
        layers.count > 1
            && layers.contains { $0.id == id }
            && !elements.contains { $0.layerID == id }
    }

    @discardableResult
    public mutating func removeLayer(_ id: UUID) -> Bool {
        guard canRemoveLayer(id) else { return false }
        layers.removeAll { $0.id == id }
        return true
    }
}
