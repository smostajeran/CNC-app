import CNCCore
import SwiftUI

/// The canvas's zoom buttons. A pinch does the same; these are for a mouse, a keyboard
/// and anyone who cannot pinch. Fitted, it is one button, to leave the sheet clear.
struct StudioZoomControl: View {
    let zoom: CanvasZoom
    let closer: () -> Void
    let further: () -> Void
    let fit: () -> Void

    private var side: CGFloat { WS.touch ? 40 : 26 }

    var body: some View {
        HStack(spacing: 0) {
            if !zoom.isFit {
                button("minus", "Zoom out", action: further)
                    .keyboardShortcut("-", modifiers: .command)
                Button(action: fit) {
                    Text("\(zoom.percent)%")
                        .font(WS.font(11, .semibold))
                        .monospacedDigit()
                        .foregroundColor(WS.ink)
                        .frame(minWidth: 44, minHeight: side)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("0", modifiers: .command)
                .accessibilityLabel("Show the whole sheet")
                .accessibilityValue("Zoomed to \(zoom.percent) percent")
                .help("Show the whole sheet")
            }
            button("plus", "Zoom in", action: closer)
                .disabled(!zoom.canZoomIn)
                .keyboardShortcut("=", modifiers: .command)
        }
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(0.94))
                .shadow(color: Color.black.opacity(0.14), radius: 3, y: 1)
        )
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(hex: 0xC9CEDB), lineWidth: 1))
        .padding(8)
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: WS.touch ? 15 : 12, weight: .semibold))
                .foregroundColor(WS.ink)
                .frame(width: side, height: side)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

#if os(macOS)
import AppKit

/// Listens for a trackpad pinch, and for scrolling while the sheet is zoomed, over the canvas.
struct CanvasZoomGestures: NSViewRepresentable {
    var isZoomed: Bool
    var began: () -> Void = {}
    var zoomed: (CGFloat, CGPoint) -> Void
    var panned: (CGSize) -> Void
    var ended: () -> Void = {}

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.handlers = self
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        host.handlers = self
    }

    static func dismantleNSView(_ host: Host, coordinator: ()) {
        host.stopListening()
    }

    final class Host: NSView {
        var handlers: CanvasZoomGestures?
        private var monitor: Any?

        /// Points are measured from the top-left corner, as the canvas measures them.
        override var isFlipped: Bool { true }

        /// Clicks go to the canvas itself.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopListening()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func stopListening() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let handlers, let window, event.window === window, window.attachedSheet == nil,
                  !isHiddenOrHasHiddenAncestor else { return event }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point) else { return event }
            switch event.type {
            case .magnify:
                handlers.zoomed(1 + event.magnification, point)
                return nil
            case .scrollWheel:
                // Unzoomed, scrolling is left to whatever is under the pointer.
                guard handlers.isZoomed else { return event }
                let reach: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 8
                handlers.panned(CGSize(width: event.scrollingDeltaX * reach, height: event.scrollingDeltaY * reach))
                return nil
            default:
                return event
            }
        }
    }
}
#else
import UIKit

/// Listens for a pinch and a two-finger drag over the canvas. One finger is left to the
/// canvas itself, which selects, moves, draws and writes with it.
struct CanvasZoomGestures: UIViewRepresentable {
    var isZoomed: Bool
    var began: () -> Void
    var zoomed: (CGFloat, CGPoint) -> Void
    var panned: (CGSize) -> Void
    var ended: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Host {
        let host = Host()
        host.isUserInteractionEnabled = false
        host.backgroundColor = .clear
        host.coordinator = context.coordinator
        context.coordinator.host = host
        context.coordinator.handlers = self
        return host
    }

    func updateUIView(_ host: Host, context: Context) {
        context.coordinator.handlers = self
    }

    static func dismantleUIView(_ host: Host, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Host: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attach(to: window)
        }
    }

    /// The recognizers sit on the window, because the canvas is drawn by SwiftUI and has
    /// no view of its own to carry them. They act only on touches that are on the canvas.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var handlers: CanvasZoomGestures?
        weak var host: UIView?
        private let pinch = UIPinchGestureRecognizer()
        private let pan = UIPanGestureRecognizer()
        private var lastScale: CGFloat = 1

        override init() {
            super.init()
            pinch.addTarget(self, action: #selector(pinched(_:)))
            pan.addTarget(self, action: #selector(dragged(_:)))
            pan.minimumNumberOfTouches = 2
            pan.maximumNumberOfTouches = 2
            // A trackpad or mouse wheel on iPad moves a zoomed sheet too.
            pan.allowedScrollTypesMask = .all
            for recognizer in [pinch, pan] as [UIGestureRecognizer] {
                recognizer.delegate = self
                recognizer.cancelsTouchesInView = false
                recognizer.delaysTouchesBegan = false
                recognizer.delaysTouchesEnded = false
            }
        }

        func attach(to window: UIWindow?) {
            detach()
            guard let window else { return }
            window.addGestureRecognizer(pinch)
            window.addGestureRecognizer(pan)
        }

        func detach() {
            for recognizer in [pinch, pan] as [UIGestureRecognizer] {
                recognizer.view?.removeGestureRecognizer(recognizer)
            }
        }

        /// The view of the screen the canvas is on. A sheet shown over it is not inside it.
        private var screen: UIView? {
            var responder: UIResponder? = host
            while let current = responder {
                if let controller = current as? UIViewController { return controller.view }
                responder = current.next
            }
            return nil
        }

        private func onCanvas(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let host, host.window != nil else { return false }
            return host.bounds.contains(recognizer.location(in: host))
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let host, host.window != nil, let screen, let touched = touch.view else { return false }
            return touched.isDescendant(of: screen) && host.bounds.contains(touch.location(in: host))
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard onCanvas(recognizer) else { return false }
            // Scrolling with a trackpad moves the sheet only once it is zoomed.
            if recognizer === pan, pan.numberOfTouches == 0 { return handlers?.isZoomed == true }
            return true
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
            guard let host else { return }
            switch recognizer.state {
            case .began:
                lastScale = 1
                handlers?.began()
            case .changed:
                let scale = recognizer.scale
                guard scale.isFinite, scale > 0, lastScale > 0 else { return }
                handlers?.zoomed(scale / lastScale, recognizer.location(in: host))
                lastScale = scale
            case .ended, .cancelled, .failed:
                handlers?.ended()
            default:
                break
            }
        }

        @objc private func dragged(_ recognizer: UIPanGestureRecognizer) {
            guard let host else { return }
            switch recognizer.state {
            case .began:
                recognizer.setTranslation(.zero, in: host)
                handlers?.began()
            case .changed:
                let moved = recognizer.translation(in: host)
                recognizer.setTranslation(.zero, in: host)
                handlers?.panned(CGSize(width: moved.x, height: moved.y))
            case .ended, .cancelled, .failed:
                handlers?.ended()
            default:
                break
            }
        }
    }
}
#endif
