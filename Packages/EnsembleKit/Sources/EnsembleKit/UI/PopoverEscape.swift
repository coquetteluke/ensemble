import SwiftUI
#if os(macOS)
import AppKit
#endif

extension View {
    /// While `isPresented` is true, a bare Escape closes the popover and goes no further. Session > Stop is a bare
    /// Escape too, and the menu bar sees a key before a popover does, so without this, closing a popover in a
    /// conversation with Escape would also stop the agent working there (found live on the title bar's popovers,
    /// `docs/PROGRESS.md`; the app's own fix is `EscapeKeyMonitor`). Nothing changes on iOS.
    public func escapeClosesPopover(_ isPresented: Binding<Bool>) -> some View {
        #if os(macOS)
        background(PopoverEscapeMonitor(isPresented: isPresented))
        #else
        self
        #endif
    }
}

#if os(macOS)
/// The key monitor behind `escapeClosesPopover`: installed only while the popover is open.
struct PopoverEscapeMonitor: View {
    @Binding var isPresented: Bool
    @State private var monitor: Any?

    var body: some View {
        Color.clear
            .onAppear(perform: sync)
            .onChange(of: isPresented) { sync() }
            .onDisappear(perform: remove)
    }

    /// A bare Escape: no Command, Option, Control or Shift.
    static func closes(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        keyCode == 53 && modifiers.intersection([.command, .option, .control, .shift]).isEmpty
    }

    private func sync() {
        if isPresented { install() } else { remove() }
    }

    private func install() {
        guard monitor == nil else { return }
        let binding = $isPresented
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard Self.closes(keyCode: event.keyCode, modifiers: event.modifierFlags) else { return event }
            MainActor.assumeIsolated { binding.wrappedValue = false }
            return nil
        }
    }

    private func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
#endif
