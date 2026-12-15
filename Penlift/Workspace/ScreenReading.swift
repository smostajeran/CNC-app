#if os(macOS)
import AppKit

/// Reads a screen the way VoiceOver or any other assistive app does: switches
/// accessibility on before the screen is laid out, then asks every AppKit view in it
/// for its role, title, label, value and help.
///
/// It exists because one innocent-looking combination makes that fatal. On macOS 27.2
/// a `Text` that is selectable, carries its own `accessibilityLabel` and sits in a
/// `ScrollView` answers a request for its title by asking itself, without end, until
/// the main thread's stack is used up and the app dies. Nothing shows the fault until
/// an assistive app reads the screen, so the snapshot run reads every screen it draws.
///
/// Only public AppKit calls are used. A screen that sends AppKit round in a circle
/// ends the run with exit code 70 and a line naming the screen and the view at fault.
@MainActor
enum ScreenReading {
    /// How many answers were collected, for the summary line.
    private(set) static var answers = 0
    private(set) static var screens = 0

    /// What an assistive app does when it starts on an app. SwiftUI hands its labels
    /// to AppKit controls only once this is set, and only for views laid out after it.
    static func switchOn() {
        CrashNote.install()
        // The deprecated but public setter; AppKit has no modern one for this attribute.
        let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        if NSApp.responds(to: setter) {
            _ = NSApp.perform(setter, with: true as NSNumber, with: "AXEnhancedUserInterface")
        }
    }

    /// Call before the screen's first layout, so its controls are built for a reader.
    static func attach(_ host: NSView) {
        _ = host.accessibilityChildren()
        host.subviews.forEach(attach)
    }

    static func read(_ host: NSView, screen: String) {
        screens += 1
        visit(host, screen: screen)
        CrashNote.set("between screens")
    }

    /// Views only: the fault lives on the AppKit views SwiftUI hands its labels to, and
    /// elements that are not views may raise for a question that does not apply to them.
    private static func visit(_ view: NSView, screen: String) {
        CrashNote.set("\(screen): \(type(of: view)) \(Int(view.frame.width))×\(Int(view.frame.height))")
        let said = [view.accessibilityRole()?.rawValue, view.accessibilityTitle(), view.accessibilityLabel(),
                    view.accessibilityHelp()]
        answers += said.compactMap { $0 }.count + (view.accessibilityValue() == nil ? 0 : 1)
        for child in view.subviews { visit(child, screen: screen) }
    }
}

/// Says where the reading was when the app ran out of stack, and ends the run, so the
/// screen and view at fault are named instead of leaving a bare crash.
private enum CrashNote {
    static func set(_ text: String) {
        text.withCString { _ = strlcpy(crashNoteText, $0, crashNoteCapacity) }
    }

    static func install() {
        guard !crashNoteInstalled else { return }
        crashNoteInstalled = true
        // An endless loop overflows the stack, so the handler needs one of its own.
        let size = 64 * 1024
        var stack = stack_t(ss_sp: UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16), ss_size: size, ss_flags: 0)
        sigaltstack(&stack, nil)
        var action = sigaction()
        action.__sigaction_u.__sa_handler = { _ in
            let lead: StaticString = "Screen reader pass crashed at "
            let tail: StaticString = "\nA view that answers a request for its label by asking itself ends this way.\n"
            _ = write(2, lead.utf8Start, lead.utf8CodeUnitCount)
            _ = write(2, crashNoteText, strlen(crashNoteText))
            _ = write(2, tail.utf8Start, tail.utf8CodeUnitCount)
            _exit(70)
        }
        action.sa_flags = SA_ONSTACK
        sigaction(SIGSEGV, &action, nil)
        sigaction(SIGBUS, &action, nil)
    }
}

private let crashNoteCapacity = 512
private nonisolated(unsafe) let crashNoteText: UnsafeMutablePointer<CChar> = {
    let text = UnsafeMutablePointer<CChar>.allocate(capacity: crashNoteCapacity)
    text.initialize(repeating: 0, count: crashNoteCapacity)
    return text
}()
private nonisolated(unsafe) var crashNoteInstalled = false
#endif
