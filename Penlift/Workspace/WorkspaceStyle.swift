import CNCCore
import SwiftUI

/// Colours, type and metrics of the plot workspace.
enum WS {
    static let ink = Color(hex: 0x242426)
    static let steel = Color(hex: 0x616369)
    static let mist = Color(hex: 0xE6E6E8)
    static let window = Color(hex: 0xF5F5F7)
    static let accent = Color(hex: 0x2946B5)
    static let danger = Color(hex: 0xB84D47)
    static let dangerText = Color(hex: 0x962F29)

    static let sidebar = Color(hex: 0x242426)
    static let sidebarMarker = Color(hex: 0x393940)
    static let sidebarSelected = Color(hex: 0x354B98)
    static let sidebarSelectedMarker = Color(hex: 0x5268B5)
    static let sidebarCaption = Color(hex: 0xAAADD0)
    static let sidebarSublabel = Color(hex: 0xBABBC8)
    static let sidebarSelectedSublabel = Color(hex: 0xE5EBFF)
    static let sidebarTool = Color(hex: 0xE5E5EC)
    static let sidebarDivider = Color(hex: 0x45454F)

    /// Touch targets and reading distance differ on iPhone and iPad: controls are at
    /// least 44 pt tall and small text is two points larger.
    static var touch: Bool {
        #if os(macOS)
        return false
        #else
        return true
        #endif
    }

    static let sidebarWidth: CGFloat = touch ? 236 : 204
    static let inspectorWidth: CGFloat = touch ? 318 : 278
    static let toolbarHeight: CGFloat = touch ? 56 : 52
    /// Below this content width the inspector moves under the preview.
    static let stackedBreakpoint: CGFloat = 640
    /// Below this width, or this height, the sidebar gives way to a stage strip
    /// and each stage becomes one scrolling column.
    static let compactWidth: CGFloat = 700
    static let compactHeight: CGFloat = 480

    static func isCompact(_ size: CGSize) -> Bool {
        size.width < compactWidth || size.height < compactHeight
    }

    /// A phone on its side: too little height to spend any on a heading's supporting lines.
    static func isShort(_ size: CGSize) -> Bool {
        size.height < compactHeight
    }

    static func textSize(_ size: CGFloat) -> CGFloat {
        touch && size < 16 ? size + 2 : size
    }

    /// Height of a control designed at `height` points for a pointer.
    static func controlHeight(_ height: CGFloat) -> CGFloat {
        touch ? max(height + 8, 44) : height
    }

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: textSize(size), weight: weight)
    }

    static func eyebrow(_ text: String, color: Color = WS.steel) -> some View {
        Text(text)
            .font(font(10, .bold))
            .tracking(1)
            .foregroundColor(color)
    }
}

private struct WorkspaceCompactKey: EnvironmentKey {
    static let defaultValue = false
}

private struct WorkspaceShortKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The workspace is laid out for a narrow or short screen: no sidebar, one column.
    var workspaceCompact: Bool {
        get { self[WorkspaceCompactKey.self] }
        set { self[WorkspaceCompactKey.self] = newValue }
    }

    /// The workspace has very little height: headings keep only their title.
    var workspaceShort: Bool {
        get { self[WorkspaceShortKey.self] }
        set { self[WorkspaceShortKey.self] = newValue }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

extension Tone {
    var background: Color {
        switch self {
        case .neutral: return WS.window
        case .info: return Color(hex: 0xEBEFFF)
        case .ok: return Color(hex: 0xE6F2EA)
        case .warning: return Color(hex: 0xFFF1DB)
        case .danger: return Color(hex: 0xFBEDEC)
        }
    }

    var foreground: Color {
        switch self {
        case .neutral: return WS.steel
        case .info: return WS.accent
        case .ok: return Color(hex: 0x28553C)
        case .warning: return Color(hex: 0x724B12)
        case .danger: return Color(hex: 0x922F2A)
        }
    }

    var calloutBackground: Color {
        switch self {
        case .info: return Color(hex: 0xEDF1FF)
        case .warning: return Color(hex: 0xFFF4DC)
        default: return background
        }
    }
}

struct BadgeView: View {
    let badge: Badge

    var body: some View {
        Text(badge.text)
            .font(WS.font(11, .semibold))
            .foregroundColor(badge.tone.foreground)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 5).fill(badge.tone.background))
    }
}

struct CalloutView: View {
    let callout: Callout

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(callout.title)
                .font(WS.font(12, .semibold))
                .foregroundColor(callout.tone.foreground)
            Text(callout.body)
                .font(WS.font(12))
                .foregroundColor(WS.steel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(callout.tone.calloutBackground))
        .accessibilityElement(children: .combine)
    }
}

/// White card with a hairline border, used for the preview and the inspector.
struct WorkspaceCard<Content: View>: View {
    var horizontalPadding: CGFloat = 17
    var verticalPadding: CGFloat = 17
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(WS.mist, lineWidth: 1))
    }
}

struct WorkspaceButtonStyle: ButtonStyle {
    enum Kind {
        case primary, secondary, destructive, danger
    }

    var kind: Kind = .secondary
    var height: CGFloat = 36
    var horizontalPadding: CGFloat = 16
    var cornerRadius: CGFloat = 7
    var fontSize: CGFloat = 13
    var minWidth: CGFloat?
    var expands = false

    func makeBody(configuration: Configuration) -> some View {
        Face(style: self, configuration: configuration)
    }

    private struct Face: View {
        let style: WorkspaceButtonStyle
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(WS.font(style.fontSize, .medium))
                .lineLimit(1)
                .foregroundColor(foreground)
                .padding(.horizontal, style.horizontalPadding)
                .minimumScaleFactor(0.8)
                .frame(minWidth: style.minWidth, maxWidth: style.expands ? .infinity : nil)
                .frame(height: WS.controlHeight(style.height))
                .background(RoundedRectangle(cornerRadius: style.cornerRadius).fill(fill))
                .overlay(
                    RoundedRectangle(cornerRadius: style.cornerRadius)
                        .strokeBorder(border, lineWidth: 1)
                )
                .opacity(configuration.isPressed ? 0.82 : 1)
                .contentShape(RoundedRectangle(cornerRadius: style.cornerRadius))
        }

        private var foreground: Color {
            guard isEnabled else { return WS.steel }
            switch style.kind {
            case .primary, .danger: return .white
            case .secondary: return WS.ink
            case .destructive: return WS.dangerText
            }
        }

        private var fill: Color {
            guard isEnabled else { return WS.mist }
            switch style.kind {
            case .primary: return WS.accent
            case .danger: return WS.danger
            case .secondary, .destructive: return .white
            }
        }

        private var border: Color {
            guard isEnabled else { return WS.mist }
            switch style.kind {
            case .primary: return WS.accent
            case .danger: return WS.danger
            case .secondary, .destructive: return WS.mist
            }
        }
    }
}

extension BarButton.Role {
    var buttonKind: WorkspaceButtonStyle.Kind {
        switch self {
        case .primary: return .primary
        case .secondary: return .secondary
        case .destructive: return .destructive
        }
    }
}

/// Label on the left, value on the right.
struct InfoRowView: View {
    let label: String
    let value: String
    var size: CGFloat = 12

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(WS.font(size))
                .foregroundColor(WS.steel)
            Spacer(minLength: 8)
            Text(value)
                .font(WS.font(size, .medium))
                .foregroundColor(WS.ink)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A labelled number field that commits on Return or when it loses focus.
struct NumberField: View {
    let label: String
    let value: Double?
    var decimals = 1
    var enabled = true
    let commit: (Double) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(WS.font(11, .medium))
                .foregroundColor(WS.steel)
                .lineLimit(1)
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(WS.font(12))
                .numberEntry()
                .focused($focused)
                .disabled(!enabled || value == nil)
                .onSubmit(apply)
                .onChange(of: focused) { isFocused in
                    if !isFocused { apply() }
                }
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: sync)
        .onChange(of: value) { _ in
            if !focused { sync() }
        }
    }

    private func sync() {
        text = value.map { Self.format($0, decimals: decimals) } ?? ""
    }

    private func apply() {
        let cleaned = text
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        if let parsed = Double(cleaned), let value, abs(parsed - value) > 0.0005 {
            commit(parsed)
        }
        sync()
    }

    static func format(_ value: Double, decimals: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = decimals
        formatter.maximumFractionDigits = decimals
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = abs(value) >= 1000
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}
