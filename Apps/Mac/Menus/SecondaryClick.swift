import SwiftUI
import AppKit
import EnsembleKit

// A row's own menu on a secondary click (right button, or Control-click), in place of the stock context menu.

extension EnvironmentValues {
    /// True while something drawn over the window covers its rows (the search overlay and the command palette), so a
    /// secondary click on the dimmed window does not open the menu of a row underneath.
    @Entry var rowMenusSuspended = false
}

extension View {
    /// Opens the app's own menu at the pointer on a secondary click. `label` names the menu for VoiceOver, which
    /// opens it through the row's actions. `onOpen` runs each time the menu is about to open.
    func secondaryClickMenu<MenuContent: View>(_ label: String,
                                               onKey: ((Character, MenuDismiss) -> Bool)? = nil,
                                               onOpen: (() -> Void)? = nil,
                                               @ViewBuilder content: @escaping (MenuDismiss) -> MenuContent) -> some View {
        modifier(SecondaryClickMenuModifier(label: label, onKey: onKey, onOpen: onOpen, menu: content))
    }

    /// Calls `action` with the pointer's place in this view (top-left coordinates) on a secondary click.
    func onSecondaryClick(_ action: @escaping (CGPoint) -> Void) -> some View {
        modifier(SecondaryClickModifier(action: action))
    }
}

private struct SecondaryClickMenuModifier<MenuContent: View>: ViewModifier {
    let label: String
    let onKey: ((Character, MenuDismiss) -> Bool)?
    let onOpen: (() -> Void)?
    @ViewBuilder let menu: (MenuDismiss) -> MenuContent
    @State private var open = false
    /// Where the click landed, in the row's own coordinates. Kept while the menu closes so it does not jump.
    @State private var point = CGPoint.zero
    @State private var size = CGSize.zero

    func body(content: Content) -> some View {
        content
            .onSecondaryClick { location in
                point = location
                onOpen?()
                open = true
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { size = $0 })
            .menuPopover(isPresented: $open,
                         attachmentAnchor: .rect(.rect(CGRect(x: point.x, y: point.y, width: 1, height: 1))),
                         arrowEdge: .bottom, onKey: onKey, content: menu)
            .accessibilityAction(named: Text(label)) {
                point = CGPoint(x: size.width / 2, y: size.height / 2)
                onOpen?()
                open = true
            }
    }
}

private struct SecondaryClickModifier: ViewModifier {
    let action: (CGPoint) -> Void
    @Environment(\.isSnapshot) private var isSnapshot
    @Environment(\.rowMenusSuspended) private var suspended

    func body(content: Content) -> some View {
        // Behind the row, never over it: the row keeps every click, hover and drag of its own.
        content.background {
            if !isSnapshot && !suspended {
                SecondaryClickCatcher(onClick: action)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Reports secondary clicks inside the frame it fills, in top-left coordinates. It sits behind the row and never
/// takes a click itself; `SecondaryClickCenter` watches the clicks and tells it.
struct SecondaryClickCatcher: NSViewRepresentable {
    let onClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onClick = onClick
    }

    static func dismantleNSView(_ view: CatcherView, coordinator: ()) {
        SecondaryClickCenter.shared.remove(view)
    }

    final class CatcherView: NSView {
        var onClick: ((CGPoint) -> Void)?

        override var isFlipped: Bool { true }

        // Never takes clicks itself.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { SecondaryClickCenter.shared.remove(self) } else { SecondaryClickCenter.shared.add(self) }
        }

        /// The click's place in this view when the click is on the part of the row that shows (a row scrolled out of
        /// sight keeps its frame), and no AppKit view of another part of the window lies there (a text field being
        /// edited inside the row keeps its own text menu).
        func visiblePoint(for event: NSEvent) -> CGPoint? {
            guard let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return nil }
            let point = convert(event.locationInWindow, from: nil)
            // Inside the row, and on the part of it a scroll view has not cut off (views no longer clip to their
            // bounds, so the visible rectangle alone can be larger than the row).
            guard bounds.contains(point), visibleRect.contains(point) else { return nil }
            if let content = window.contentView {
                let inSuperview = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
                if let hit = content.hitTest(inSuperview), !isDescendant(of: hit) { return nil }
            }
            return point
        }
    }
}

/// One event monitor for every `SecondaryClickCatcher` on screen: finds the catcher under a secondary click, tells
/// it, and keeps the click from reaching anything else (no stock menu, no change of selection).
@MainActor
final class SecondaryClickCenter {
    static let shared = SecondaryClickCenter()

    private let views = NSHashTable<SecondaryClickCatcher.CatcherView>.weakObjects()
    private var monitor: Any?

    func add(_ view: SecondaryClickCatcher.CatcherView) {
        views.add(view)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            MainActor.assumeIsolated { SecondaryClickCenter.shared.handle(event) } ? nil : event
        }
    }

    func remove(_ view: SecondaryClickCatcher.CatcherView) {
        views.remove(view)
        guard views.count == 0, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    /// True when a catcher took the click. Of several catchers under the pointer the smallest wins: a row inside a
    /// section that has a menu of its own.
    func handle(_ event: NSEvent) -> Bool {
        guard Self.isSecondaryClick(type: event.type, modifiers: event.modifierFlags) else { return false }
        var best: (view: SecondaryClickCatcher.CatcherView, point: CGPoint)?
        for view in views.allObjects {
            guard let point = view.visiblePoint(for: event) else { continue }
            if let current = best, current.view.bounds.width * current.view.bounds.height <= view.bounds.width * view.bounds.height {
                continue
            }
            best = (view, point)
        }
        guard let best else { return false }
        best.view.onClick?(best.point)
        return true
    }

    /// The right button, or the left button with Control held.
    static func isSecondaryClick(type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags) -> Bool {
        switch type {
        case .rightMouseDown: true
        case .leftMouseDown: modifiers.contains(.control)
        default: false
        }
    }
}
