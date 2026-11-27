import SwiftUI
import AppKit
import EnsembleKit

/// A sidebar session row's menu, on a secondary click: the same rows as the title bar's session menu (`SessionMenu`:
/// split, pin, marks, rename, fork, copy, reveal, archive, delete), then the two Keep awake switches. Each row shows
/// the key that picks it while the menu is open.
struct SessionRowMenu: ViewModifier {
    let store: SessionStore
    let window: WindowState
    let session: SessionModel
    let pinned: Bool
    let attention: AttentionCenter
    let onRename: () -> Void
    let onDelete: () -> Void
    @Environment(PowerController.self) private var power: PowerController?

    func body(content: Content) -> some View {
        content.secondaryClickMenu("Session menu", onKey: { key, dismiss in
            guard let item = SessionMenu.item(forKey: key, in: state) else { return false }
            pick(item, dismiss)
            return true
        }) { dismiss in
            SessionRowMenuContent(state: state, holder: .session(session.id), power: power) { pick($0, dismiss) }
        }
    }

    private func pick(_ item: SessionMenuItem, _ dismiss: MenuDismiss) {
        dismiss(returningFocus: !Self.movesKeyboard(item.action))
        run(item.action)
    }

    /// The menu's state for this row. Open in Split puts this session beside the one on screen.
    var state: SessionMenuState {
        let id = session.id
        return SessionMenuState(
            pinned: pinned,
            unread: attention.marks.isUnread(id),
            completed: attention.marks.isCompleted(id),
            archived: session.info.archived,
            canFork: store.supportsHistory,
            canOpenBeside: window.canOpenBeside(id, store: store),
            shownInSplit: window.split.contains(sessionID: id),
            isSubagent: session.isSubagent
        )
    }

    /// Rows that put the keyboard somewhere themselves: the rename field, or the message box of the session they open.
    static func movesKeyboard(_ action: SessionMenuAction) -> Bool {
        switch action {
        case .rename, .fork, .openInSplit: true
        case .pin, .markUnread, .markCompleted, .copyMarkdown, .revealFolder, .archive, .delete: false
        }
    }

    private func run(_ action: SessionMenuAction) {
        let id = session.id
        let state = state
        switch action {
        case .openInSplit:
            window.openBeside(id, store: store)
        case .pin:
            attention.setPinned(id, !state.pinned)
        case .markUnread:
            attention.setUnread(id, !state.unread)
        case .markCompleted:
            attention.setCompleted(id, !state.completed)
        case .rename:
            onRename()
        case .fork:
            // The copy opens in the window, like a session clicked in the list.
            Task { if let copy = await store.fork(id, atMessageID: nil) { window.open(copy.id, store: store) } }
        case .copyMarkdown:
            Self.copyMarkdown(of: id, store: store)
        case .revealFolder:
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.directory)
        case .archive:
            Task { await store.archive(id, archived: !state.archived) }
        case .delete:
            onDelete()
        }
    }

    /// Puts the whole transcript on the clipboard as Markdown, loading it first when it has not been opened yet.
    static func copyMarkdown(of sessionID: String, store: SessionStore) {
        Task {
            if let session = store.session(sessionID), !session.transcriptLoaded { await store.loadSession(sessionID) }
            guard let current = store.session(sessionID) else { return }
            let markdown = TranscriptExport.markdown(
                title: current.title,
                directory: current.directory,
                modelName: store.modelName(current.info.model),
                items: current.items,
                agents: store.agents,
                attachments: current.attachments
            )
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(markdown, forType: .string)
        }
    }
}

/// What the sidebar row's menu shows: the session rows, then "Keep Mac awake" and "Run with lid closed" as switches
/// (the second only on a Mac with a lid). The switches stay in the menu when flipped.
struct SessionRowMenuContent: View {
    let state: SessionMenuState
    let holder: PowerHolderID
    let power: PowerController?
    let onPick: (SessionMenuItem) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SessionMenuList(sections: SessionMenu.sections(state), onPick: onPick)
            if let power {
                VStack(alignment: .leading, spacing: theme.z(2)) {
                    HLine(color: theme.border)
                        .padding(.horizontal, theme.z(6))
                        .padding(.bottom, theme.z(4))
                    MenuSwitchRow(symbol: "cup.and.saucer", title: "Keep Mac awake",
                                  isOn: power.level(for: holder).keepAwake) {
                        power.setKeepAwake(!power.level(for: holder).keepAwake, for: holder)
                    }
                    if power.hasLid {
                        MenuSwitchRow(symbol: "laptopcomputer", title: "Run with lid closed",
                                      fullTitle: "Keep running with the lid closed",
                                      isOn: power.level(for: holder).lidLock) {
                            power.setLidLock(!power.level(for: holder).lidLock, for: holder)
                        }
                    }
                }
                .padding(.horizontal, theme.z(6))
                .padding(.bottom, theme.z(6))
                // The list above paints its own background; this part paints the same one once.
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.popover)
            }
        }
        .frame(width: theme.z(236))
    }
}
