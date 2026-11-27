import SwiftUI

// The menu a view shared by the Mac and iPhone apps opens on a secondary click (a file link in an agent's text, a
// drawn picture). The Mac app shows its own popover menu (`\.rowMenuPresenter`); the iPhone keeps the stock context
// menu of a long press.

/// One entry of a shared view's secondary-click menu. An entry with children is a group ("Open in"): the Mac app's
/// own menu lists the children under the group's title, the stock menu shows them as a submenu.
public struct RowMenuEntry: Identifiable {
    public var id: String
    public var title: String
    /// SF Symbol name.
    public var symbol: String?
    public var children: [RowMenuEntry]
    /// Nil greys the entry out.
    public var action: (@MainActor () -> Void)?

    public init(id: String, title: String, symbol: String? = nil, children: [RowMenuEntry] = [],
                action: (@MainActor () -> Void)? = nil) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.children = children
        self.action = action
    }

    /// The entries as a menu without submenus draws them: each run of plain entries is one group, and an entry with
    /// children is a group of its own under its title (children of children join it). Empty groups are left out.
    public static func groups(_ entries: [RowMenuEntry]) -> [RowMenuGroup] {
        var groups: [RowMenuGroup] = []
        var run: [RowMenuEntry] = []
        func endRun() {
            guard let first = run.first else { return }
            groups.append(RowMenuGroup(id: "run-" + first.id, title: nil, entries: run))
            run = []
        }
        func leaves(_ entries: [RowMenuEntry]) -> [RowMenuEntry] {
            entries.flatMap { $0.children.isEmpty ? [$0] : leaves($0.children) }
        }
        for entry in entries {
            if entry.children.isEmpty {
                run.append(entry)
            } else {
                endRun()
                let rows = leaves(entry.children)
                if !rows.isEmpty { groups.append(RowMenuGroup(id: entry.id, title: entry.title, entries: rows)) }
            }
        }
        endRun()
        return groups
    }
}

/// A group of a menu drawn without submenus: an optional small title over plain entries.
public struct RowMenuGroup: Identifiable {
    public var id: String
    public var title: String?
    public var entries: [RowMenuEntry]
}

/// Puts a shared view's secondary-click menu on screen. Given the view, a name for the menu (VoiceOver offers it as
/// one of the view's actions) and the entries, read as the menu opens, it returns the view with its menu.
public struct RowMenuPresenter: Sendable {
    public typealias Present = @MainActor @Sendable (_ content: AnyView, _ label: String,
                                                     _ entries: @escaping @MainActor () -> [RowMenuEntry]) -> AnyView
    let present: Present

    public init(_ present: @escaping Present) {
        self.present = present
    }
}

public extension EnvironmentValues {
    /// The app's own menus for the shared views. Nil (the iPhone app) keeps the stock context menu.
    @Entry var rowMenuPresenter: RowMenuPresenter? = nil
}

public extension View {
    /// The menu a secondary click (a long press on the iPhone) opens on this view: the app's own when
    /// `\.rowMenuPresenter` is set, the stock context menu otherwise. `entries` is read as the menu opens, and with
    /// none nothing opens. `label` names the menu for VoiceOver.
    func rowMenu(_ label: String, entries: @escaping @MainActor () -> [RowMenuEntry]) -> some View {
        modifier(RowMenuModifier(label: label, entries: entries))
    }
}

private struct RowMenuModifier: ViewModifier {
    let label: String
    let entries: @MainActor () -> [RowMenuEntry]
    @Environment(\.rowMenuPresenter) private var presenter

    func body(content: Content) -> some View {
        if let presenter {
            presenter.present(AnyView(content), label, entries)
        } else {
            content.contextMenu { StockRowMenu(entries: entries()) }
        }
    }
}

/// The entries as stock menu items, a submenu for each group.
private struct StockRowMenu: View {
    let entries: [RowMenuEntry]

    var body: some View {
        ForEach(entries) { entry in
            if entry.children.isEmpty {
                Button { entry.action?() } label: { label(entry) }
                    .disabled(entry.action == nil)
            } else {
                Menu { StockRowMenu(entries: entry.children) } label: { label(entry) }
            }
        }
    }

    @ViewBuilder private func label(_ entry: RowMenuEntry) -> some View {
        if let symbol = entry.symbol { Label(entry.title, systemImage: symbol) } else { Text(entry.title) }
    }
}
