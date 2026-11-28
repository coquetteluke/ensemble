import SwiftUI
import AppKit
import EnsembleKit

/// The session's title in the window's title row. Click the title to rename it in place; the arrow beside it opens
/// the session's menu (`SessionMenu`): split, pin, marks, rename, fork, copy, reveal, archive, delete.
struct SessionTitleControl: View {
    let store: SessionStore
    let session: SessionModel
    @Bindable var window: WindowState
    /// Snapshots draw the rename field without a click.
    var snapshotRenaming = false

    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    /// Snapshots inject their own; the app uses `AttentionCenter.shared`.
    @Environment(AttentionCenter.self) private var injectedAttention: AttentionCenter?
    @State private var renaming = false
    @State private var draft = ""
    @State private var showMenu = false
    @State private var confirmDelete = false
    @State private var hoveringTitle = false
    @State private var hoveringMenu = false
    /// The menu's place in `OpenMenu`, so it closes when a row's menu opens and the other way round.
    @State private var menuID = UUID()
    @FocusState private var fieldFocused: Bool

    private var attention: AttentionCenter { injectedAttention ?? .shared }

    var body: some View {
        HStack(spacing: theme.z(2)) {
            if renaming || snapshotRenaming {
                field
            } else {
                titleButton
            }
            menuButton
        }
        .onChange(of: session.id) { oldID, _ in
            // Opening another session is a click elsewhere too: the rename is saved for the session it was typed for.
            if renaming, let old = store.session(oldID), let title = SessionMenu.cleanedTitle(draft, current: old.title) {
                Task { await store.rename(oldID, to: title) }
            }
            renaming = false
            showMenu = false
        }
        .onChange(of: showMenu) { _, open in
            if open { OpenMenu.shared.opened(menuID) { showMenu = false } } else { OpenMenu.shared.closed(menuID) }
        }
        .onDisappear { OpenMenu.shared.closed(menuID) }
        .onChange(of: window.renameRequestToken) { beginRename() }
        .onChange(of: fieldFocused) { _, focused in
            // Clicking anywhere else saves, like a Finder rename. The keyboard stays where the click put it.
            if !focused && renaming { commitRename(returnKeyboard: false) }
        }
        // Escape cancels the rename or closes the menu, and goes no further: the menu leaves the keyboard in the
        // message box, where Escape would stop a working agent. The menu's letter keys are read here too, so its list
        // never takes the keyboard away from the message box.
        .background(EscapeKeyMonitor(isActive: renaming || showMenu, onEscape: {
            if showMenu { showMenu = false } else { cancelRename() }
        }, onKey: { key in
            guard showMenu else { return false }
            if confirmDelete {
                // "Delete this session?" is showing: Return deletes, and no other key does anything.
                if SessionRowMenu.confirmsDelete(key) { deleteSession() }
                return true
            }
            guard let item = SessionMenu.item(forKey: key, in: menuState) else {
                // Return or Enter closes the menu: passed on, it would send the draft in the message box behind it.
                guard MenuNavigation.closesWithoutPick(key) else { return false }
                showMenu = false
                return true
            }
            pick(item)
            return true
        }))
    }

    // MARK: Title and rename

    private var titleButton: some View {
        Button(action: beginRename) {
            Text(session.title)
                .font(theme.font(size: 13, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, theme.z(6))
                .frame(height: theme.z(24))
                .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).fill(hoveringTitle ? theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveringTitle = $0 }
        .help(RoutedJobTrace.renameHelp(store.titleTrace(for: session.id)))
        .accessibilityLabel("\(session.title), rename session")
        // The hover fill's padding should not push the title right of where plain text sat.
        .padding(.leading, -theme.z(6))
    }

    private var field: some View {
        Group {
            if isSnapshot {
                Text(session.title)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("", text: $draft, prompt: Text("Title").foregroundStyle(theme.textTertiary))
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .onSubmit { commitRename(returnKeyboard: true) }
            }
        }
        .font(theme.font(size: 13, weight: .semibold))
        .foregroundStyle(theme.textPrimary)
        .padding(.horizontal, theme.z(6))
        .frame(width: fieldWidth, height: theme.z(24))
        .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).strokeBorder(theme.accent.opacity(0.7), lineWidth: 1))
        .padding(.leading, -theme.z(6))
    }

    /// Wide enough for the text being typed, between a short and a long limit.
    private var fieldWidth: CGFloat {
        let text = (isSnapshot ? session.title : draft)
        return theme.z(min(max(160, CGFloat(text.count) * 7.8 + 28), 440))
    }

    private func beginRename() {
        guard !isSnapshot else { return }
        showMenu = false
        draft = session.title
        renaming = true
        fieldFocused = true
    }

    /// `returnKeyboard`: Return ends the rename, so typing goes on in the message box. Without it the keyboard
    /// would fall to the window's first field, the sidebar search.
    private func commitRename(returnKeyboard: Bool) {
        guard renaming else { return }
        renaming = false
        if let title = SessionMenu.cleanedTitle(draft, current: session.title) {
            let id = session.id
            Task { await store.rename(id, to: title) }
        }
        if returnKeyboard { window.composerFocusToken &+= 1 }
    }

    private func cancelRename() {
        renaming = false
        fieldFocused = false
        window.composerFocusToken &+= 1
    }

    // MARK: Menu

    private var menuButton: some View {
        Button {
            // The menu always opens on its rows, never on a question left from last time.
            if !showMenu { confirmDelete = false }
            showMenu.toggle()
        } label: {
            Image(systemName: "chevron.down")
                .font(theme.font(size: 9.5, weight: .semibold))
                .foregroundStyle(showMenu || hoveringMenu ? theme.textPrimary : theme.textTertiary)
                .frame(width: theme.z(20), height: theme.z(24))
                .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                    .fill(showMenu || hoveringMenu ? theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveringMenu = $0 }
        .help("Session menu")
        .accessibilityLabel("Session menu")
        .popover(isPresented: $showMenu, arrowEdge: .bottom) {
            // One container around both, so it disappears only when the popover closes, not when the rows give way
            // to the question.
            VStack(spacing: 0) {
                if confirmDelete {
                    SessionDeleteConfirmation(title: session.title, onCancel: { showMenu = false }, onDelete: deleteSession)
                } else {
                    SessionMenuList(sections: SessionMenu.sections(menuState)) { pick($0) }
                }
            }
            // The next time the menu opens it starts with its rows again.
            .onDisappear { confirmDelete = false }
            .ensembleTheme()
        }
    }

    /// Delete asks first, in the same popover; every other row closes the menu and acts.
    private func pick(_ item: SessionMenuItem) {
        if item.action == .delete {
            confirmDelete = true
            return
        }
        showMenu = false
        run(item.action)
    }

    private func deleteSession() {
        showMenu = false
        let id = session.id
        Task {
            await store.delete(id)
            if store.session(id) == nil {
                attention.forget(id)
                TerminalCenter.shared.discard(key: id)
            }
        }
    }

    /// The menu's state for the session on screen. From the title row "Open in Split" brings the next session in
    /// beside this one, so it is enabled only when `openNextBeside` has a session to bring: one no pane shows yet.
    var menuState: SessionMenuState {
        let id = session.id
        let shown = Set(window.split.panes.map(\.sessionID) + [store.selectedSessionID].compactMap { $0 })
        let canSplit = !(window.split.isActive && window.split.isFull)
            && attention.sessionOrder(store: store).contains { !shown.contains($0.id) }
        // Fork asks the session's own engine (Gemini through agy cannot fork) and is refused in a thread that
        // switched engines, as `SessionStore.fork` does.
        let primaryID = store.primarySessionID(for: id)
        let canFork = store.supportsHistory
            && ((store.engine as? any EngineForkAvailability)?.canFork(primaryID) ?? true)
            && !store.threadLinks.hasLinks(for: primaryID)
        return SessionMenuState(
            pinned: attention.marks.isPinned(id),
            unread: attention.marks.isUnread(id),
            completed: attention.marks.isCompleted(id),
            archived: session.info.archived,
            canFork: canFork,
            canOpenBeside: canSplit,
            shownInSplit: false,
            isSubagent: session.isSubagent
        )
    }

    private func run(_ action: SessionMenuAction) {
        let id = session.id
        let state = menuState
        switch action {
        case .openInSplit:
            window.openNextBeside(store: store)
        case .pin:
            attention.setPinned(id, !state.pinned)
        case .markUnread:
            attention.setUnread(id, !state.unread)
        case .markCompleted:
            attention.setCompleted(id, !state.completed)
        case .rename:
            // After the popover has closed, or its closing takes the keyboard back from the field.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { beginRename() }
        case .fork:
            Task { if await store.fork(id, atMessageID: nil) != nil { window.composerFocusToken &+= 1 } }
        case .copyMarkdown:
            SessionTitleControl.copyMarkdown(of: id, store: store)
        case .revealFolder:
            if !FileManager.default.fileExists(atPath: session.directory) {
                store.lastError = "The folder \(Format.abbreviatedPath(session.directory)) no longer exists."
            } else if !NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.directory) {
                store.lastError = "Could not show \(Format.abbreviatedPath(session.directory)) in Finder."
            }
        case .archive:
            Task { await store.archive(id, archived: !state.archived) }
        case .delete:
            confirmDelete = true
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

/// The session menu's rows, as the popover shows them: a symbol, the title and the key that picks the row while the
/// menu is open (`SessionTitleControl` reads those keys). Lines separate the groups.
struct SessionMenuList: View {
    let sections: [[SessionMenuItem]]
    let onPick: (SessionMenuItem) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(2)) {
            ForEach(Array(sections.enumerated()), id: \.offset) { index, rows in
                if index > 0 {
                    HLine(color: theme.border)
                        .padding(.vertical, theme.z(4))
                        .padding(.horizontal, theme.z(6))
                }
                ForEach(rows) { item in
                    row(item)
                }
            }
        }
        .padding(theme.z(6))
        .frame(width: theme.z(236))
        .background(theme.popover)
    }

    private func row(_ item: SessionMenuItem) -> some View {
        Button {
            onPick(item)
        } label: {
            HStack(spacing: theme.z(10)) {
                Image(systemName: item.symbol)
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(item.destructive ? theme.danger : theme.textSecondary)
                    .frame(width: theme.z(18))
                Text(item.title)
                    .font(theme.font(size: 13))
                    .foregroundStyle(item.destructive ? theme.danger : theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: theme.z(8))
                if let key = item.key {
                    Text(String(key).uppercased())
                        .font(theme.font(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: theme.z(14))
                }
            }
            .padding(.horizontal, theme.z(10))
            .frame(height: theme.z(30))
        }
        .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7), raised: true))
        .disabled(!item.enabled)
        .opacity(item.enabled ? 1 : 0.45)
    }
}

/// Takes a bare Escape while `isActive`, so cancelling a rename or closing a popover goes no further (a popover that
/// leaves the keyboard in the message box would otherwise hand it Escape, which stops a working agent). `onKey` gets
/// any other key pressed without a modifier and says whether it used it; a popover that reads its keys this way does
/// not have to take the keyboard from the field that had it. While an open or save panel runs, or the text view with
/// the keyboard holds input-method text, keys are left alone: they are the panel's or the input method's.
struct EscapeKeyMonitor: View {
    let isActive: Bool
    let onEscape: () -> Void
    var onKey: ((Character) -> Bool)? = nil
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var monitor: Any?
    @State private var handlers = Handlers()

    /// The handlers of the latest draw. The monitor is set up once and reads them here, so a key pressed after the
    /// view changed (another session on screen, a row replaced) acts on what is shown, not on what was there when it
    /// opened.
    @MainActor
    private final class Handlers {
        var onEscape: () -> Void = {}
        var onKey: ((Character) -> Bool)?

        func update(onEscape: @escaping () -> Void, onKey: ((Character) -> Bool)?) {
            self.onEscape = onEscape
            self.onKey = onKey
        }
    }

    var body: some View {
        let _ = handlers.update(onEscape: onEscape, onKey: onKey)
        Color.clear
            .onAppear(perform: sync)
            .onChange(of: isActive) { sync() }
            .onDisappear(perform: remove)
    }

    private func sync() {
        if isActive && !isSnapshot { install() } else { remove() }
    }

    private func install() {
        guard monitor == nil else { return }
        let handlers = handlers
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers.isEmpty, !MainActor.assumeIsolated({ Self.leavesKeysAlone(for: event) }) else { return event }
            if event.keyCode == 53 {
                MainActor.assumeIsolated { handlers.onEscape() }
                return nil
            }
            guard let key = event.charactersIgnoringModifiers?.lowercased().first else { return event }
            return MainActor.assumeIsolated { handlers.onKey?(key) ?? false } ? nil : event
        }
    }

    private func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// An open or save panel runs or has the keyboard (its keys are its own, even with a question on screen behind it),
    /// or the text view with the keyboard is in the middle of input-method text (Escape cancels that, Return confirms it).
    static func leavesKeysAlone(for event: NSEvent) -> Bool {
        if NSApp.modalWindow != nil || event.window is NSSavePanel { return true }
        let responder = (event.window ?? NSApp.keyWindow)?.firstResponder
        return (responder as? any NSTextInputClient)?.hasMarkedText() ?? false
    }
}
