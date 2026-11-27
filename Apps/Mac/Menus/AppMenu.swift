import SwiftUI
import EnsembleKit

// A menu described as data: groups of rows with a symbol, a title, an optional second line, and a check or a switch.
// `appMenu` shows it in a popover from a button; `secondaryClickAppMenu` shows it at the pointer on a secondary
// click. Up, Down and Return work while it is open, without taking the keyboard from the message box.

/// One row of an `AppMenuList`.
struct AppMenuItem: Identifiable {
    enum Mark: Equatable {
        case none
        /// The current choice of its group.
        case check
        /// A switch; the row flips it and the menu stays open.
        case toggle(Bool)
    }

    let id: String
    var title: String
    /// A second, smaller line under the title.
    var detail: String?
    /// SF Symbol name.
    var symbol: String?
    var mark = Mark.none
    var enabled = true
    /// Drawn in the danger colour.
    var destructive = false
    /// The action puts the keyboard somewhere itself, so the menu does not hand it back.
    var movesKeyboard = false
    /// Tooltip, for a greyed-out row's reason.
    var help: String?
    /// The title is a path: when it does not fit, the middle is cut so the folder's own name stays.
    var isPath = false
    let action: () -> Void
}

/// A group of rows, with a line above it and an optional small title.
struct AppMenuSection: Identifiable {
    let id: String
    var title: String?
    var items: [AppMenuItem]
}

/// The rows of an app menu, as popover content.
struct AppMenuList: View {
    let sections: [AppMenuSection]
    var width: CGFloat = 240
    /// The row the arrow keys are on.
    var highlighted: String?
    let onPick: (AppMenuItem) -> Void
    @Environment(\.theme) private var theme

    /// When any row has a symbol, rows without one leave its place empty, so every title starts on one line.
    private var keepsSymbolPlace: Bool { sections.contains { $0.items.contains { $0.symbol != nil } } }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(2)) {
            ForEach(Array(sections.filter { !$0.items.isEmpty }.enumerated()), id: \.element.id) { index, section in
                if index > 0 { MenuDivider() }
                if let title = section.title { MenuSectionTitle(title) }
                ForEach(section.items) { item in
                    row(item)
                }
            }
        }
        .padding(theme.z(6))
        .frame(width: theme.z(width), alignment: .leading)
        .background(theme.popover)
    }

    @ViewBuilder private func row(_ item: AppMenuItem) -> some View {
        if case .toggle(let isOn) = item.mark {
            MenuSwitchRow(symbol: item.symbol, keepsSymbolPlace: keepsSymbolPlace, title: item.title, help: item.help,
                          isOn: isOn, highlighted: item.id == highlighted) { onPick(item) }
                .disabled(!item.enabled)
        } else {
            Button { onPick(item) } label: {
                HStack(alignment: item.detail == nil ? .center : .top, spacing: theme.z(10)) {
                    if let symbol = item.symbol {
                        Image(systemName: symbol)
                            .font(theme.font(size: 12.5))
                            .foregroundStyle(item.destructive ? theme.danger : theme.textSecondary)
                            .frame(width: theme.z(18), height: theme.z(18))
                    } else if keepsSymbolPlace {
                        Color.clear.frame(width: theme.z(18), height: theme.z(18))
                    }
                    VStack(alignment: .leading, spacing: theme.z(2)) {
                        Text(item.title)
                            .font(theme.font(size: 13, weight: item.detail == nil ? .regular : .medium))
                            .foregroundStyle(item.destructive ? theme.danger : theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(item.isPath ? .middle : .tail)
                        if let detail = item.detail {
                            Text(detail)
                                .font(theme.font(size: 11.5))
                                .foregroundStyle(theme.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: theme.z(8))
                    if item.mark == .check {
                        Image(systemName: "checkmark")
                            .font(theme.font(size: 11, weight: .semibold))
                            .foregroundStyle(theme.accent)
                            .frame(height: theme.z(18))
                    }
                }
                .padding(.horizontal, theme.z(10))
                .padding(.vertical, theme.z(6))
                .frame(minHeight: theme.z(30))
            }
            .buttonStyle(RowButtonStyle(selected: item.id == highlighted, cornerRadius: theme.z(7), raised: true))
            .disabled(!item.enabled)
            .opacity(item.enabled ? 1 : 0.45)
            .help(item.help ?? "")
            .accessibilityAddTraits(item.mark == .check ? .isSelected : [])
        }
    }
}

extension View {
    /// Shows an app menu in a popover under (or over) this view while `isPresented` is true.
    func appMenu(isPresented: Binding<Bool>, arrowEdge: Edge = .bottom, width: CGFloat = 240,
                 sections: @escaping () -> [AppMenuSection]) -> some View {
        modifier(AppMenuModifier(isPresented: isPresented, arrowEdge: arrowEdge, width: width, sections: sections))
    }

    /// Shows an app menu at the pointer on a secondary click (right button, or Control-click).
    func secondaryClickAppMenu(_ label: String, width: CGFloat = 240, sections: @escaping () -> [AppMenuSection]) -> some View {
        modifier(SecondaryClickAppMenuModifier(label: label, width: width, sections: sections))
    }
}

/// The arrow keys' place in an open app menu, and what a pick does.
@MainActor
@Observable
final class AppMenuKeys {
    var highlighted: String?

    /// Up and Down move over the rows that can be picked; Return or Space picks the row they are on. Return or Enter
    /// with no row highlighted closes the menu, so it never reaches the message box behind it and sends the draft.
    func handle(_ key: Character, sections: [AppMenuSection], dismiss: MenuDismiss) -> Bool {
        let rows = sections.flatMap(\.items).filter(\.enabled)
        switch MenuNavigation.result(for: key, highlighted: highlighted, in: rows.map(\.id)) {
        case .pass:
            return false
        case .highlight(let id):
            highlighted = id
        case .pick(let id):
            guard let item = rows.first(where: { $0.id == id }) else { return false }
            Self.pick(item, dismiss: dismiss)
        case .close:
            dismiss()
        }
        return true
    }

    /// A switch flips and the menu stays; any other row closes the menu, then acts.
    static func pick(_ item: AppMenuItem, dismiss: MenuDismiss) {
        if case .toggle = item.mark {
            item.action()
        } else {
            dismiss(returningFocus: !item.movesKeyboard)
            item.action()
        }
    }
}

private struct AppMenuModifier: ViewModifier {
    @Binding var isPresented: Bool
    let arrowEdge: Edge
    let width: CGFloat
    let sections: () -> [AppMenuSection]
    @State private var keys = AppMenuKeys()

    func body(content: Content) -> some View {
        content
            .menuPopover(isPresented: $isPresented, arrowEdge: arrowEdge,
                         onKey: { key, dismiss in keys.handle(key, sections: sections(), dismiss: dismiss) }) { dismiss in
                AppMenuPopoverContent(sections: sections, width: width, keys: keys, dismiss: dismiss)
            }
            .onChange(of: isPresented) { keys.highlighted = nil }
    }
}

private struct SecondaryClickAppMenuModifier: ViewModifier {
    let label: String
    let width: CGFloat
    let sections: () -> [AppMenuSection]
    @State private var keys = AppMenuKeys()

    func body(content: Content) -> some View {
        content.secondaryClickMenu(label, onKey: { key, dismiss in
            keys.handle(key, sections: sections(), dismiss: dismiss)
        }) { dismiss in
            AppMenuPopoverContent(sections: sections, width: width, keys: keys, dismiss: dismiss)
                .onAppear { keys.highlighted = nil }
        }
    }
}

/// Reads the rows inside the popover, so a switch flipped in the open menu redraws there.
private struct AppMenuPopoverContent: View {
    let sections: () -> [AppMenuSection]
    let width: CGFloat
    let keys: AppMenuKeys
    let dismiss: MenuDismiss

    var body: some View {
        AppMenuList(sections: sections(), width: width, highlighted: keys.highlighted) { item in
            AppMenuKeys.pick(item, dismiss: dismiss)
        }
    }
}
