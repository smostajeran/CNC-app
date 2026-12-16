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

    /// How a tool's lines are stroked: a pen's at its tip width, a knife's as a thin
    /// dashed cut line, since a cut has no width to show.
    static func style(for pen: PenPreset?, scale: CGFloat, hairline: CGFloat = 0.75) -> StrokeStyle {
        if pen?.tool == .knife {
            return StrokeStyle(lineWidth: max(hairline, 1), lineCap: .butt, lineJoin: .round, dash: [5, 3])
        }
        return StrokeStyle(
            lineWidth: lineWidth(tipMm: pen?.tipWidthMm ?? PenPreset.defaultTipWidthMm, scale: scale, hairline: hairline),
            lineCap: .round, lineJoin: .round
        )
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
    /// What the colour is of: a pen's ink, or the colour a knife's cuts are shown in.
    var title = "Ink colour"
    let pick: (String) -> Void

    private var current: String { hex.uppercased() }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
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

/// How this pen's strokes are directed, and which way the pen is pulled across the bed.
struct PenDirectionPicker: View {
    let mode: StrokeDirectionMode
    let pull: PullDirection
    let pickMode: (StrokeDirectionMode) -> Void
    let pickPull: (PullDirection) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Stroke direction")
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            HStack(spacing: 5) {
                ForEach(StrokeDirectionMode.allCases) { choice in
                    chip(
                        choice.label, selected: choice == mode, size: 11,
                        help: choice.detail, spoken: "\(choice.label) stroke direction"
                    ) { pickMode(choice) }
                }
            }
            if mode != .any {
                HStack(spacing: 5) {
                    ForEach(PullDirection.allCases) { direction in
                        chip(
                            direction.arrow, selected: direction == pull, size: 14,
                            help: "The pen is pulled toward the \(Self.side(direction)) of the bed preview",
                            spoken: "Pull \(direction.label.lowercased())"
                        ) { pickPull(direction) }
                    }
                }
            }
            Text(caption)
                .font(WS.font(10, .regular))
                .foregroundColor(WS.steel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var caption: String {
        guard mode != .any else { return mode.detail }
        return mode.detail + " Pulled toward the \(Self.side(pull)) of the bed preview."
    }

    private static func side(_ direction: PullDirection) -> String {
        switch direction {
        case .right: return "right"
        case .left: return "left"
        case .up: return "top"
        case .down: return "bottom"
        }
    }

    private func chip(
        _ title: String, selected: Bool, size: CGFloat, help: String, spoken: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(WS.font(size, .medium))
                .foregroundColor(selected ? WS.accent : WS.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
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
        .help(help)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A short line drawn the way the tool leaves it: a pen's in its colour at its tip width,
/// a knife's as a dashed cut line.
struct PenSample: View {
    let pen: PenPreset
    var scale: CGFloat = 4

    var body: some View {
        Group {
            if pen.tool == .knife {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 7))
                    path.addLine(to: CGPoint(x: 26, y: 7))
                }
                .stroke(Color(penHex: pen.colorHex), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            } else {
                Capsule()
                    .fill(Color(penHex: pen.colorHex))
                    .frame(width: 26, height: max(1, CGFloat(pen.tipWidthMm) * scale))
            }
        }
        .frame(width: 26, height: 14)
        .accessibilityHidden(true)
    }
}

/// One choice in a row of choices.
private struct PenChoiceChip: View {
    let title: String
    let selected: Bool
    let help: String
    let spoken: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(WS.font(11, .medium))
                .foregroundColor(selected ? WS.accent : WS.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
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
        .help(help)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// What is in the holder: a pen that draws, or a drag knife that cuts.
struct PenToolPicker: View {
    let tool: PenTool
    let pick: (PenTool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Tool")
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            HStack(spacing: 5) {
                PenChoiceChip(
                    title: PenTool.pen.label, selected: tool == .pen,
                    help: "Draws these lines with a pen", spoken: "Pen tool"
                ) { pick(.pen) }
                PenChoiceChip(
                    title: PenTool.knife.label, selected: tool == .knife,
                    help: "Cuts these lines with a swivel drag knife in the pen holder", spoken: "Knife tool"
                ) { pick(.knife) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The material a knife is set up for. Picking one sets speed, passes, pressure and overcut.
struct KnifeMaterialPicker: View {
    let material: KnifeMaterial?
    let pick: (KnifeMaterial) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Material")
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
            HStack(spacing: 5) {
                ForEach(KnifeMaterial.allCases) { choice in
                    PenChoiceChip(
                        title: choice.label, selected: choice == material,
                        help: "Sets cut speed, passes, pressure and overcut to a starting point for \(choice.label.lowercased())",
                        spoken: "\(choice.label) material"
                    ) { pick(choice) }
                }
            }
            Text(caption)
                .font(WS.font(10, .regular))
                .foregroundColor(WS.steel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var caption: String {
        let start = "A starting point: tune it with a test cut. Put a cutting mat under the material."
        guard let advice = material?.advice else { return start }
        return advice + " " + start
    }
}
