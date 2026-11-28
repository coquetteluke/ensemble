import SwiftUI
import AppKit

/// The keys that stop a working agent. Session > Stop's own shortcut is Command-period, the macOS cancel shortcut, and
/// works wherever the keyboard is. A bare Escape stops the agent only from the message box (`ComposerView`), or when
/// nothing in the window has the keyboard (after a click on the transcript). Everywhere else Escape goes where macOS
/// sends it: it closes a popover, cancels a rename, leaves a field or goes back from a page.
///
/// Escape used to be the menu item's shortcut, and the menu bar sees a key before a popover or a field does, so every
/// popover and field without its own key monitor lost Escape to Stop.
@MainActor
enum StopKeys {
    /// Session > Stop's key equivalent: Command-period.
    nonisolated static let menuKey: KeyEquivalent = "."
    nonisolated static let menuModifiers: EventModifiers = .command

    /// A bare Escape: no Command, Option, Control or Shift.
    static func isBareEscape(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.keyCode == 53
            && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    /// Escape pressed in `window` may stop the agent: the window is the one the keyboard is in, not a popover or a
    /// panel, no open or save panel runs, and no popover is open over it (a popover's Escape is the popover's).
    static func escapeMayStop(in window: NSWindow?) -> Bool {
        guard let window, NSApp.modalWindow == nil, !(window is NSPanel), !PopoverWindows.isPopover(window) else { return false }
        if let key = NSApp.keyWindow, key !== window { return false }
        return !PopoverWindows.anyOpen
    }

    /// Nothing in `window` has the keyboard: no field, text view, terminal or web page. A transcript's selectable text
    /// does not count, and neither does SwiftUI's own view, which takes the keyboard on a click that lands on nothing
    /// that types.
    static func nothingHasKeyboard(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder, responder !== window else { return true }
        if let text = responder as? NSTextView { return !text.isEditable && !text.isFieldEditor }
        guard let view = responder as? NSView else { return false }
        return view === window.contentView || NSStringFromClass(type(of: view)).contains("Hosting")
    }
}

/// Offers a bare Escape to `onEscape` while nothing in the window has the keyboard; `onEscape` says whether it used it.
/// It is asked as a key equivalent, so every key monitor (an open popover, a rename, a page, a question, Find) has had
/// the key first, and only for a key pressed in its own window.
struct StopEscapeKey: NSViewRepresentable {
    let onEscape: () -> Bool

    func makeNSView(context: Context) -> StopEscapeKeyView {
        let view = StopEscapeKeyView()
        view.onEscape = onEscape
        return view
    }

    func updateNSView(_ view: StopEscapeKeyView, context: Context) {
        view.onEscape = onEscape
    }
}

final class StopEscapeKeyView: NSView {
    var onEscape: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard StopKeys.isBareEscape(event), let window, event.window === window, StopKeys.nothingHasKeyboard(in: window),
              let onEscape, onEscape() else { return super.performKeyEquivalent(with: event) }
        return true
    }

    /// Clicks go through to what is under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
