import SwiftUI
import AppKit
import EnsembleKit

// A row's own menu on a secondary click (right button, or Control-click), in place of the stock context menu.

extension View {
    /// Opens the app's own menu at the pointer on a secondary click. `label` names the menu for VoiceOver, which
    /// opens it through the row's actions.
    func secondaryClickMenu<MenuContent: View>(_ label: String,
                                               onKey: ((Character, MenuDismiss) -> Bool)? = nil,
                                               @ViewBuilder content: @escaping (MenuDismiss) -> MenuContent) -> some View {
        modifier(SecondaryClickMenuModifier(label: label, onKey: onKey, menu: content))
    }
}

private struct SecondaryClickMenuModifier<MenuContent: View>: ViewModifier {
    let label: String
    let onKey: ((Character, MenuDismiss) -> Bool)?
    @ViewBuilder let menu: (MenuDismiss) -> MenuContent
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var open = false
    /// Where the click landed, in the row's own coordinates. Kept while the menu closes so it does not jump.
    @State private var point = CGPoint.zero
    @State private var size = CGSize.zero

    func body(content: Content) -> some View {
        content
            .overlay {
                if !isSnapshot {
                    SecondaryClickCatcher { location in
                        point = location
                        open = true
                    }
                    .accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { size = $0 })
            .menuPopover(isPresented: $open,
                         attachmentAnchor: .rect(.rect(CGRect(x: point.x, y: point.y, width: 1, height: 1))),
                         arrowEdge: .bottom, onKey: onKey, content: menu)
            .accessibilityAction(named: Text(label)) {
                point = CGPoint(x: size.width / 2, y: size.height / 2)
                open = true
            }
    }
}

/// Reports secondary clicks on the view it covers, in that view's top-left coordinates. It never takes a click
/// itself, so the row under it keeps its own clicks, hover and drags.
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
        /// True only while `isFrontmost` asks the window what is under the pointer.
        private var probing = false

        override var isFlipped: Bool { true }

        // Never takes clicks itself; it only answers when it asks the question (`isFrontmost`).
        override func hitTest(_ point: NSPoint) -> NSView? {
            probing ? super.hitTest(point) : nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { SecondaryClickCenter.shared.remove(self) } else { SecondaryClickCenter.shared.add(self) }
        }

        /// Whether this view is what the window shows at `windowPoint`: false under an overlay such as the command
        /// palette, or where another row's menu catcher lies on top.
        func isFrontmost(at windowPoint: NSPoint) -> Bool {
            guard let content = window?.contentView else { return false }
            probing = true
            defer { probing = false }
            let point = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
            return content.hitTest(point) === self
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

    /// True when a catcher took the click.
    func handle(_ event: NSEvent) -> Bool {
        guard Self.isSecondaryClick(type: event.type, modifiers: event.modifierFlags), let window = event.window else { return false }
        for view in views.allObjects where view.window === window && !view.isHiddenOrHasHiddenAncestor {
            let point = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(point), view.isFrontmost(at: event.locationInWindow) else { continue }
            view.onClick?(point)
            return true
        }
        return false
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
