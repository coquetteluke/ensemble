import SwiftUI
import AppKit
import EnsembleKit

// The app's own menus are popovers of rows (`AppMenuList`, `SessionMenuList`), never stock macOS menus. This file
// holds what every one of them shares: the popover, the theme, Escape, and where the keyboard goes afterwards.

/// Closes a menu popover from one of its rows.
struct MenuDismiss {
    fileprivate let close: (_ returningFocus: Bool) -> Void

    /// `returningFocus: false` is for a row whose action moves the keyboard itself (Rename, Fork, opening a session).
    func callAsFunction(returningFocus: Bool = true) { close(returningFocus) }

    /// For snapshots and previews, where there is nothing to close.
    static var none: MenuDismiss { MenuDismiss { _ in } }

    /// Calls `onClose` in place of closing a popover, for checks that count closes.
    static func counting(_ onClose: @escaping () -> Void) -> MenuDismiss { MenuDismiss { _ in onClose() } }
}

extension View {
    /// A popover menu in the app's own style. Escape closes it and goes no further (a bare Escape is also Session >
    /// Stop while an agent works, and menu shortcuts are tried before a popover sees the key), and the keyboard
    /// returns to whatever had it before the menu opened. `onKey` gets every other key pressed without a modifier
    /// and says whether it used it, so a menu can react to keys without taking the keyboard from the message box.
    func menuPopover<MenuContent: View>(isPresented: Binding<Bool>,
                                        attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
                                        arrowEdge: Edge = .bottom,
                                        onKey: ((Character, MenuDismiss) -> Bool)? = nil,
                                        @ViewBuilder content: @escaping (MenuDismiss) -> MenuContent) -> some View {
        modifier(MenuPopoverModifier(isPresented: isPresented, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge,
                                     onKey: onKey, menu: content))
    }
}

private struct MenuPopoverModifier<MenuContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let attachmentAnchor: PopoverAttachmentAnchor
    let arrowEdge: Edge
    let onKey: ((Character, MenuDismiss) -> Bool)?
    @ViewBuilder let menu: (MenuDismiss) -> MenuContent
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var focus = MenuFocusKeeper()
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .background(EscapeKeyMonitor(isActive: isPresented, onEscape: { dismiss() },
                                         onKey: onKey.map { handler in { key in handler(key, dismiss) } }))
            .popover(isPresented: shown, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge) {
                menu(dismiss)
                    .ensembleTheme()
            }
            .onChange(of: isPresented) { _, open in
                if open {
                    focus.remember()
                    OpenMenu.shared.opened(id) { isPresented = false }
                } else {
                    focus.closed()
                    OpenMenu.shared.closed(id)
                }
            }
            .onDisappear { OpenMenu.shared.closed(id) }
    }

    private var dismiss: MenuDismiss {
        MenuDismiss { returningFocus in
            focus.returnsOnClose = returningFocus
            isPresented = false
        }
    }

    /// Snapshots draw the menu's rows on a card instead; a popover cannot be drawn there.
    private var shown: Binding<Bool> {
        Binding(get: { isPresented && !isSnapshot }, set: { isPresented = $0 })
    }
}

/// One of the app's menus is open at a time: opening one closes the one before it. A secondary click that opens a
/// row's menu is kept from everything else, the popover already open included, so that one would not close by itself.
@MainActor
final class OpenMenu {
    static let shared = OpenMenu()

    private var owner: UUID?
    private var close: (() -> Void)?

    /// `id` opened (or opened again somewhere else on its row); `close` closes it later.
    func opened(_ id: UUID, close: @escaping () -> Void) {
        if owner != id { self.close?() }
        owner = id
        self.close = close
    }

    /// `id` closed. A menu that was closed to make room for another one reports late, and is ignored.
    func closed(_ id: UUID) {
        guard owner == id else { return }
        owner = nil
        close = nil
    }
}

/// Remembers what had the keyboard when a menu opened and gives it back when the menu closes by Escape or by a row.
/// A click outside the menu closes it too, and then the click decides where the keyboard goes, so nothing is restored.
@MainActor
final class MenuFocusKeeper {
    private weak var window: NSWindow?
    private weak var responder: NSResponder?
    /// Set by the close that should hand the keyboard back; cleared after every close.
    var returnsOnClose = false

    func remember() {
        remember(in: NSApp.keyWindow ?? NSApp.mainWindow)
    }

    func remember(in window: NSWindow?) {
        returnsOnClose = false
        self.window = window
        responder = Self.owner(of: window?.firstResponder)
    }

    func closed() {
        defer {
            returnsOnClose = false
            window = nil
            responder = nil
        }
        guard returnsOnClose, let window, let responder else { return }
        // After the popover has gone: its closing is what can move the keyboard.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak window, weak responder] in
            guard let window, let responder else { return }
            Self.giveBack(responder, in: window)
        }
    }

    /// Makes `responder` the window's first responder again when something else took its place.
    static func giveBack(_ responder: NSResponder, in window: NSWindow) {
        guard owner(of: window.firstResponder) !== responder else { return }
        if let view = responder as? NSView, view.window !== window { return }
        window.makeFirstResponder(responder)
    }

    /// A text field types through the window's shared field editor; the field is what takes the keyboard back.
    static func owner(of responder: NSResponder?) -> NSResponder? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView { return field }
        return responder
    }
}

// MARK: Rows that other menus share

/// A line between two groups of rows.
struct MenuDivider: View {
    @Environment(\.theme) private var theme

    var body: some View {
        HLine(color: theme.border)
            .padding(.vertical, theme.z(4))
            .padding(.horizontal, theme.z(6))
    }
}

/// A small grey title above a group of rows ("Group by", "Effort").
struct MenuSectionTitle: View {
    let title: String
    @Environment(\.theme) private var theme

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(theme.font(size: 11, weight: .semibold))
            .foregroundStyle(theme.textTertiary)
            .padding(.horizontal, theme.z(10))
            .padding(.top, theme.z(6))
            .padding(.bottom, theme.z(2))
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row with a switch: a click anywhere on the row flips it, and the menu stays open.
struct MenuSwitchRow: View {
    let symbol: String?
    /// Leaves the symbol's place empty when there is none, in a menu where other rows have one.
    var keepsSymbolPlace = false
    let title: String
    /// What VoiceOver and the tooltip say when the title is shortened to fit.
    var fullTitle: String?
    /// Tooltip in place of the full title: why a greyed-out switch cannot be used now.
    var help: String?
    let isOn: Bool
    var highlighted = false
    let toggle: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: theme.z(10)) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(theme.font(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: theme.z(18))
                } else if keepsSymbolPlace {
                    Color.clear.frame(width: theme.z(18), height: theme.z(18))
                }
                Text(title)
                    .font(theme.font(size: 13))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: theme.z(8))
                MenuSwitchMark(isOn: isOn)
            }
            .padding(.horizontal, theme.z(10))
            .frame(height: theme.z(30))
        }
        .buttonStyle(RowButtonStyle(selected: highlighted, cornerRadius: theme.z(7), raised: true))
        .opacity(isEnabled ? 1 : 0.45)
        .help(help ?? fullTitle ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fullTitle ?? title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction(.default, toggle)
    }
}

/// The small switch as a drawing: the row around it is the control.
struct MenuSwitchMark: View {
    let isOn: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? theme.accent : theme.switchOffTrack)
            Circle()
                // On the grey accent a white knob would vanish, so it takes the accent's text colour.
                .fill(isOn ? theme.onAccent : Color.white)
                .shadow(color: .black.opacity(0.25), radius: theme.z(0.5), y: theme.z(0.5))
                .padding(theme.z(2))
        }
        .frame(width: theme.z(28), height: theme.z(16))
        .animation(.easeOut(duration: 0.15), value: isOn)
    }
}
