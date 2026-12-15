import CNCCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// How wide a pen's line is drawn on screen.
enum PenStroke {
    /// True tip width at the view's scale (points per millimetre), never thinner than a hairline.
    static func lineWidth(tipMm: Double, scale: CGFloat, hairline: CGFloat = 0.75) -> CGFloat {
        max(hairline, CGFloat(tipMm) * scale)
    }
}

extension Color {
    /// `#RRGGBB` for this colour, for storing on a pen.
    var penHex: String? {
        #if os(macOS)
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let (r, g, b) = (rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        #endif
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}

/// A row of ink colours to pick from, with a well for any other colour.
struct PenSwatchPicker: View {
    let hex: String
    let pick: (String) -> Void

    private var current: String { hex.uppercased() }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Ink colour")
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 24, maximum: 28), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(PenPreset.inkPalette, id: \.hex) { ink in
                    Button {
                        pick(ink.hex)
                    } label: {
                        Circle()
                            .fill(Color(penHex: ink.hex))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
                            .padding(3)
                            .overlay(
                                Circle().strokeBorder(
                                    current == ink.hex.uppercased() ? WS.accent : Color.clear, lineWidth: 2
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(ink.name.capitalized)
                    .accessibilityLabel("\(ink.name.capitalized) ink")
                    .accessibilityAddTraits(current == ink.hex.uppercased() ? .isSelected : [])
                }
                ColorPicker(
                    "Other colour",
                    selection: Binding(
                        get: { Color(penHex: hex) },
                        set: { colour in
                            if let picked = colour.penHex, picked != current { pick(picked) }
                        }
                    ),
                    supportsOpacity: false
                )
                .labelsHidden()
                .help("Any other colour")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The common tip sizes as one-tap choices.
struct PenTipPicker: View {
    let width: Double
    let pick: (Double) -> Void

    var body: some View {
        HStack(spacing: 5) {
            ForEach(PenPreset.tipSizes, id: \.self) { size in
                let selected = abs(size - width) < 0.005
                Button {
                    pick(size)
                } label: {
                    VStack(spacing: 4) {
                        Capsule()
                            .fill(WS.ink)
                            .frame(width: 20, height: max(1, CGFloat(size) * 4))
                            .frame(height: 5)
                        Text(String(format: size < 1 ? "%.1f" : "%.0f", size))
                            .font(WS.font(10, .medium))
                            .foregroundColor(selected ? WS.accent : WS.steel)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(selected ? Color(hex: 0xEBEFFF) : Color(hex: 0xF4F5F8))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(selected ? WS.accent : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("\(PenPreset.tipLabel(size)) tip")
                .accessibilityLabel("\(PenPreset.tipLabel(size)) tip")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// A short line drawn the way the pen draws it: its colour, at its tip width.
struct PenSample: View {
    let pen: PenPreset
    var scale: CGFloat = 4

    var body: some View {
        Capsule()
            .fill(Color(penHex: pen.colorHex))
            .frame(width: 26, height: max(1, CGFloat(pen.tipWidthMm) * scale))
            .frame(width: 26, height: 14)
            .accessibilityHidden(true)
    }
}
