import SwiftUI
import AppKit

/// Takes a bare Escape for the message box while one of its menus (`/` commands, `@` files) is open and the message
/// field has the keyboard, so the menu closes before anything else sees the key. Escape in the field with no menu open
/// stops a working agent (`ComposerView.handleKey`); the menu comes first.
///
/// With the keyboard anywhere else (the terminal, a search field, a popover, another window) the key is left alone:
/// a `/` left in the message box must not swallow Escape for the rest of the app.
struct ComposerEscapeMonitor: View {
    /// A menu of the message box is open.
    let isActive: Bool
    /// The session the message box belongs to. The monitor is set up again when it changes, so it never acts for
    /// the session shown before.
    let sessionID: String
    /// Asked for each Escape press, with the window the key was pressed in: does the message field have the keyboard?
    let fieldHasKeyboard: (NSWindow?) -> Bool
    let onEscape: () -> Void
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var monitor: Any?

    var body: some View {
        Color.clear
            .onAppear(perform: sync)
            .onChange(of: isActive) { sync() }
            .onChange(of: sessionID) {
                remove()
                sync()
            }
            .onDisappear(perform: remove)
    }

    private func sync() {
        if isActive && !isSnapshot { install() } else { remove() }
    }

    private func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let taken = MainActor.assumeIsolated { take(event) }
            return taken ? nil : event
        }
    }

    private func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func take(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              !EscapeKeyMonitor.leavesKeysAlone(for: event),
              fieldHasKeyboard(event.window) else { return false }
        onEscape()
        return true
    }
}
