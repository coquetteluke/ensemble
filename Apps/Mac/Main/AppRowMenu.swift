import SwiftUI
import EnsembleKit

// The app's own popover menus for views the Mac shares with the iPhone (file links in an agent's text, drawn
// pictures): those views describe their menu (`rowMenu`), and the window hands them this presenter, so the Mac never
// shows a stock context menu while the iPhone keeps its long-press menu.

extension RowMenuPresenter {
    /// The app's own menu at the pointer on a secondary click.
    static let appMenu = RowMenuPresenter { content, label, entries in
        AnyView(content.secondaryClickAppMenuWhenAny(label) { AppRowMenu.sections(entries()) })
    }
}

/// A shared view's menu entries as the rows of an app menu.
@MainActor
enum AppRowMenu {
    /// One section per group (`RowMenuEntry.groups`): a submenu's entries sit under its title. An entry without an
    /// action is greyed out.
    static func sections(_ entries: [RowMenuEntry]) -> [AppMenuSection] {
        RowMenuEntry.groups(entries).map { group in
            AppMenuSection(id: group.id, title: group.title, items: group.entries.map { entry in
                AppMenuItem(id: entry.id, title: entry.title, symbol: entry.symbol, enabled: entry.action != nil) {
                    entry.action?()
                }
            })
        }
    }
}

extension View {
    /// The app's menu at the pointer on a secondary click, like `secondaryClickAppMenu`, for a menu that only
    /// sometimes has rows: they are read as the click lands, and with none the click opens nothing.
    func secondaryClickAppMenuWhenAny(_ label: String, width: CGFloat = 240,
                                      sections: @escaping () -> [AppMenuSection]) -> some View {
        modifier(OptionalSecondaryClickMenu(label: label, width: width, sections: sections))
    }
}

private struct OptionalSecondaryClickMenu: ViewModifier {
    let label: String
    let width: CGFloat
    let sections: () -> [AppMenuSection]
    @State private var open = false
    /// The rows as they were when the menu opened.
    @State private var shown: [AppMenuSection] = []
    /// Where the click landed, in the view's own coordinates.
    @State private var point = CGPoint.zero
    @State private var size = CGSize.zero
    @State private var keys = AppMenuKeys()

    func body(content: Content) -> some View {
        content
            .onSecondaryClick { location in show(at: location) }
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { size = $0 })
            .menuPopover(isPresented: $open,
                         attachmentAnchor: .rect(.rect(CGRect(x: point.x, y: point.y, width: 1, height: 1))),
                         arrowEdge: .bottom,
                         onKey: { key, dismiss in keys.handle(key, sections: shown, dismiss: dismiss) }) { dismiss in
                AppMenuList(sections: shown, width: width, highlighted: keys.highlighted) { item in
                    AppMenuKeys.pick(item, dismiss: dismiss)
                }
            }
            .accessibilityAction(named: Text(label)) {
                show(at: CGPoint(x: size.width / 2, y: size.height / 2))
            }
    }

    private func show(at location: CGPoint) {
        let rows = sections().filter { !$0.items.isEmpty }
        guard !rows.isEmpty else { return }
        shown = rows
        point = location
        keys.highlighted = nil
        open = true
    }
}
