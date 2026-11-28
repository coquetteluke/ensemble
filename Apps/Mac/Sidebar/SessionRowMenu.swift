import SwiftUI
import AppKit
import EnsembleKit

/// A sidebar session row's menu, on a secondary click: the same rows as the title bar's session menu (`SessionMenu`:
/// split, pin, marks, rename, fork, copy, reveal, archive, delete), then the two Keep awake switches. Each row shows
/// the key that picks it while the menu is open. Delete asks first, in the same popover.
struct SessionRowMenu: ViewModifier {
    let store: SessionStore
    let window: WindowState
    let session: SessionModel
    let pinned: Bool
    let attention: AttentionCenter
    let onRename: () -> Void
    @Environment(PowerController.self) private var power: PowerController?
    /// The search overlay or the command palette is open over the window.
    @Environment(\.rowMenusSuspended) private var coveredByOverlay
    /// The menu has been swapped for "Delete this session?".
    @State private var confirmingDelete = false

    func body(content: Content) -> some View {
        content.secondaryClickMenu("Session menu", onKey: { key, dismiss in
            if confirmingDelete {
                // Return deletes and Escape (taken by the popover) backs out. No other key does anything here, and
                // none is typed into the message box behind the question.
                if Self.confirmsDelete(key) { delete(dismiss) }
                return true
            }
            guard let item = SessionMenu.item(forKey: key, in: state) else {
                // Return or Enter closes the menu: passed on, it would send the draft in the message box behind it.
                guard MenuNavigation.closesWithoutPick(key) else { return false }
                dismiss()
                return true
            }
            pick(item, dismiss)
            return true
        }, onOpen: {
            // The menu always opens on its rows, never on a question left from last time.
            confirmingDelete = false
        }) { dismiss in
            // One container around both, so it disappears only when the popover closes, not when the rows give way
            // to the question.
            VStack(spacing: 0) {
                if confirmingDelete {
                    SessionDeleteConfirmation(title: session.title, onCancel: { dismiss() }, onDelete: { delete(dismiss) })
                } else {
                    SessionRowMenuContent(state: state, holder: .session(session.id), power: power) { pick($0, dismiss) }
                }
            }
            // The next time the menu opens it starts with its rows again.
            .onDisappear { confirmingDelete = false }
            // Command-N, the command palette or the search overlay takes the keyboard while the menu is open: the menu
            // closes, or letters typed there would pick its rows (archive, fork, delete). The keyboard stays there.
            .onChange(of: window.route) { dismiss(returningFocus: false) }
            .onChange(of: window.newSessionToken) { dismiss(returningFocus: false) }
            .onChange(of: coveredByOverlay) { _, covered in
                if covered { dismiss(returningFocus: false) }
            }
        }
    }

    private func pick(_ item: SessionMenuItem, _ dismiss: MenuDismiss) {
        if item.action == .delete {
            confirmingDelete = true
            return
        }
        dismiss(returningFocus: !Self.movesKeyboard(item.action))
        run(item.action)
    }

    private func delete(_ dismiss: MenuDismiss) {
        dismiss()
        let id = session.id
        Task {
            await store.delete(id)
            guard store.session(id) == nil else { return }
            attention.forget(id)
            // Its terminal tabs can never be shown again: end their shells, and whatever runs in them.
            if let terminals = TerminalCenter.shared.lists[id] {
                for tab in terminals.tabs { terminals.close(tab) }
            }
        }
    }

    /// The menu's state for this row. Open in Split puts this session beside the one on screen.
    var state: SessionMenuState {
        let id = session.id
        let primaryID = store.primarySessionID(for: id)
        // The same rule `store.fork` uses: an engine that cannot fork this session, or a thread across engines, has no Fork.
        let canFork = store.supportsHistory
            && ((store.engine as? any EngineForkAvailability)?.canFork(primaryID) ?? true)
            && !store.threadLinks.hasLinks(for: primaryID)
        return SessionMenuState(
            pinned: pinned,
            unread: attention.marks.isUnread(id),
            completed: attention.marks.isCompleted(id),
            archived: session.info.archived,
            canFork: canFork,
            canOpenBeside: window.canOpenBeside(id, store: store),
            shownInSplit: window.split.contains(sessionID: id),
            isSubagent: session.isSubagent
        )
    }

    /// Return or Enter answers "Delete this session?" with Delete. Space does not: it is too easy to hit.
    static func confirmsDelete(_ key: Character) -> Bool {
        key != " " && MenuNavigation.move(for: key) == .activate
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
            // A folder moved or deleted since (a worktree copy Remove unused took away) opens no Finder window.
            if !FileManager.default.fileExists(atPath: session.directory) {
                store.lastError = "The folder \(Format.abbreviatedPath(session.directory)) no longer exists."
            } else if !NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.directory) {
                store.lastError = "Could not show \(Format.abbreviatedPath(session.directory)) in Finder."
            }
        case .archive:
            Task { await store.archive(id, archived: !state.archived) }
        case .delete:
            confirmingDelete = true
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

/// "Delete this session?" in the row menu's popover: what goes, that it cannot be undone, Cancel and Delete.
struct SessionDeleteConfirmation: View {
    let title: String
    let onCancel: () -> Void
    let onDelete: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            Text("Delete this session?")
                .font(theme.font(size: 13, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
            Text("\u{201C}\(title)\u{201D} and its transcript are removed from the engine. This cannot be undone.")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: theme.z(8)) {
                Spacer(minLength: 0)
                Button("Cancel", action: onCancel)
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Keep the session (Escape)")
                Button("Delete", action: onDelete)
                    .buttonStyle(PrimaryButtonStyle(tint: theme.danger))
                    .help("Delete the session (Return)")
            }
            .padding(.top, theme.z(6))
        }
        .padding(theme.z(14))
        .frame(width: theme.z(236), alignment: .leading)
        .background(theme.popover)
    }
}
