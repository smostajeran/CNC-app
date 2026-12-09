import CNCCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What differs between the Mac and the iPhone/iPad builds, in one place.
@MainActor
enum Platform {
    /// A Mac has serial ports. An iPhone or iPad does not, so it reaches the plotter
    /// through a serial bridge on the network.
    static var linkMedium: LinkMedium {
        #if os(macOS)
        return .usb
        #else
        return .network
        #endif
    }

    static var host: HostDevice {
        #if os(macOS)
        return .mac
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        #endif
    }

    static var clipboardText: String? {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        return pasteboard.string(forType: .string) ?? pasteboard.string(forType: .html)
        #else
        return UIPasteboard.general.string
        #endif
    }

    /// Shift is held: add to the selection instead of replacing it.
    nonisolated static var extendsSelection: Bool {
        #if os(macOS)
        return NSEvent.modifierFlags.contains(.shift)
        #else
        return false
        #endif
    }

    /// Option is held: move without snapping.
    nonisolated static var suppressesSnapping: Bool {
        #if os(macOS)
        return NSEvent.modifierFlags.contains(.option)
        #else
        return false
        #endif
    }
}

extension Color {
    static var platformWindowBackground: Color {
        #if os(macOS)
        return Color(nsColor: .windowBackgroundColor)
        #else
        return Color(uiColor: .systemGroupedBackground)
        #endif
    }

    static var platformControlBackground: Color {
        #if os(macOS)
        return Color(nsColor: .controlBackgroundColor)
        #else
        return Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    static var platformTextBackground: Color {
        #if os(macOS)
        return Color(nsColor: .textBackgroundColor)
        #else
        return Color(uiColor: .systemBackground)
        #endif
    }
}

extension View {
    /// A fixed size on the Mac, where sheets size themselves to their content.
    /// On iPhone and iPad the system sizes the sheet and the content fills it.
    @ViewBuilder
    func macMinimumSize(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: width, minHeight: height)
        #else
        self
        #endif
    }

    /// Keyboard suited to typing a number, including a minus sign and a decimal point.
    @ViewBuilder
    func numberEntry() -> some View {
        #if os(macOS)
        self
        #else
        keyboardType(.numbersAndPunctuation)
            .autocorrectionDisabled()
        #endif
    }

    /// Keyboard suited to typing a host name or IP address.
    @ViewBuilder
    func addressEntry() -> some View {
        #if os(macOS)
        self
        #else
        keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
        #endif
    }
}

extension View {
    /// Controls written for the Mac lean on its default look: bordered buttons and
    /// boxed text fields. iPhone and iPad draw both bare unless told otherwise.
    @ViewBuilder
    func touchControlDefaults() -> some View {
        #if os(macOS)
        self
        #else
        buttonStyle(.bordered)
            .textFieldStyle(.roundedBorder)
            .keyboardType(.numbersAndPunctuation)
            .autocorrectionDisabled()
        #endif
    }

    /// Keyboard for typing G-code and controller commands.
    @ViewBuilder
    func commandEntry() -> some View {
        #if os(macOS)
        self
        #else
        keyboardType(.asciiCapable)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .submitLabel(.send)
        #endif
    }
}

/// A row of controls. On the Mac it is a plain row; on iPhone and iPad, where the same
/// controls are wider and the screen narrower, it wraps onto further lines.
struct WrappingRow<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if os(macOS)
        HStack(spacing: spacing, content: content)
        #else
        FlowLayout(spacing: spacing, lineSpacing: 8) { content() }
        #endif
    }
}

/// Lays views out left to right and starts a new line when the next one does not fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(subviews, width: bounds.width).frames
        for (index, frame) in frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var lineStart = 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0

        // Centre each view on its line once the line's height is known.
        func closeLine() {
            for index in lineStart..<frames.count {
                frames[index].origin.y = y + (lineHeight - frames[index].height) / 2
            }
            lineStart = frames.count
        }

        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width {
                size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            if x > 0, x + size.width > width {
                closeLine()
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x + size.width)
            x += size.width + spacing
        }
        closeLine()
        return (frames, CGSize(width: widest, height: y + lineHeight))
    }
}
