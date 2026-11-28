import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EnsembleKit

/// Message box: text, attachments, attach button, permission-mode menu, model chip, dictation, send or stop.
/// Above it: the agent's open question (`QuestionCardView`), messages queued while the agent works, and the side
/// question panel (`/btw`, Command-semicolon). Typing `/` lists commands and typing `@` lists the folder's files;
/// Command-Up in an empty box brings back the messages already sent.
struct ComposerView: View {
    let store: SessionStore
    let session: SessionModel
    @Bindable var window: WindowState
    /// Snapshots set the text directly.
    var snapshotDraft: String?
    /// Snapshots draw the side question panel with this question and answer.
    var snapshotSideQuestion: (question: SideQuestion, answer: String)?
    /// Snapshots draw the microphone in this state.
    var snapshotDictation: DictationController?
    /// The status line has no room for its "Work in a copy" switch, so the More menu offers it (`StatusLine`).
    var worktreeSwitchInMore = false
    /// Snapshots draw the "start a new session with this model" bar.
    var snapshotModelOffer: ModelChangeOffer?
    /// Snapshots draw the `@` menu with these files (they never read the disk).
    var snapshotMentionFiles: [FileTreeEntry]?

    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @Environment(PowerController.self) private var power: PowerController?
    /// The page's drop overlay, when the page takes files anywhere on it.
    @Environment(\.fileDragHighlight) private var dragHighlight
    @State private var textHeight: CGFloat = 22
    @State private var showModeMenu = false
    @State private var showModelMenu = false
    @State private var showEffortMenu = false
    @State private var showPromptLibrary = false
    @State private var dropTargeted = false
    @State private var textDropTargeted = false
    @State private var slashSelection = 0
    /// The draft the slash menu was closed for with Esc (it stays closed until the text changes).
    @State private var slashDismissedFor: String?
    @State private var liveDictation = DictationController()
    /// Who pays for each model (from the engine), for the model menu's groups.
    @State private var modelBilling: [String: ModelBilling]?
    /// Command-Up and Command-Down through the messages already sent.
    @State private var recall = MessageRecall()
    /// The `@word` the file menu is open for.
    @State private var mention = FileMentionState()
    /// The newest answer of the file search, and the typed text it answers (nil before the first answer).
    @State private var mentionFound: [FileTreeEntry] = []
    @State private var mentionFoundFor: String?
    @State private var mentionSelection = 0
    /// The file picked with the arrow keys since the text after the `@` last changed: a search answer that lands
    /// after the key press keeps it highlighted.
    @State private var mentionChoice: String?
    /// The pointer is over the `@` menu.
    @State private var mentionHovered = false
    /// Changes the text through the message field, so Undo and the cursor follow.
    @State private var textEditor = ComposerTextEditor()

    private var dictation: DictationController { snapshotDictation ?? liveDictation }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            if let question = store.openQuestion(in: session.id) {
                QuestionCardView(
                    request: question,
                    onAnswer: { answers in Task { await store.answerQuestion(question, answers: answers) } },
                    onDecline: { Task { await store.declineQuestion(question) } })
                    .id(question.id)
                    .padding(.bottom, theme.z(4))
            }
            if !queue.isEmpty {
                ComposerQueueStrip(
                    messages: queue, held: store.isQueueHeld(session.id), delivery: store.queuedDelivery(for: session.id),
                    sendNow: store.sendNowBehavior(for: session.id),
                    onSendNow: { message in Task { await store.sendNow(message.id, in: session.id) } },
                    onEdit: edit, onCancel: { store.cancelQueued($0.id, in: session.id) })
            }
            if let offer = snapshotModelOffer ?? ModelChangeOffers.shared.bySession[session.id] {
                ModelChangeOfferBar(
                    offer: offer,
                    onStart: { Task { await ModelSwitcher.accept(offer, store: store, window: window) } },
                    onCancel: { ModelSwitcher.decline(offer) })
            } else if let staged = store.stagedModel(for: session.id) {
                StagedModelBanner(
                    stagedName: store.modelName(staged),
                    currentName: store.modelName(session.info.model)
                ) {
                    store.clearStagedModel(for: session.id)
                }
            }
            composerBox
        }
        .overlay(alignment: .top) {
            // A zero-height anchor on the top edge; the menu or the side question panel grows upwards from it.
            Color.clear
                .frame(height: 0)
                .overlay(alignment: .bottom) {
                    if !slashMatches.isEmpty {
                        SlashCommandMenu(commands: slashMatches, selection: min(slashSelection, slashMatches.count - 1),
                                         onHover: { slashSelection = $0 }, onPick: pick)
                            .padding(.bottom, theme.z(8))
                    } else if mentionMenuOpen {
                        FileMentionMenu(files: mentionFiles, root: session.directory,
                                        selection: min(mentionSelection, max(mentionFiles.count - 1, 0)),
                                        searching: mentionSearching, onHover: { mentionSelection = $0 },
                                        onPick: { file in
                                            pickMention(file)
                                            window.composerFocusToken &+= 1
                                        })
                            .onHover { mentionHovered = $0 }
                            .onDisappear { mentionHovered = false }
                            .padding(.bottom, theme.z(8))
                    } else if let panel = sideQuestionPanel {
                        panel.padding(.bottom, theme.z(8))
                    }
                }
        }
        .background {
            if ownsShortcuts { sideQuestionShortcut }
        }
        // With a menu open here and the keyboard in the message field, Escape closes the menu and the agent keeps
        // working; with no menu open, Escape in the field stops a working agent (`handleKey`).
        .background(ComposerEscapeMonitor(isActive: !slashMatches.isEmpty || mentionMenuOpen, sessionID: session.id,
                                          fieldHasKeyboard: { textEditor.hasKeyboard(in: $0) },
                                          onEscape: { _ = handleKey(.escape) }))
        // A menu of the row open over the box closes on Escape wherever the keyboard is, and the key goes no further.
        .background(EscapeKeyMonitor(isActive: rowMenuOpen, onEscape: { _ = closeRowMenus() }))
        // Escape with nothing in the window holding the keyboard (after a click on the transcript) is the box's.
        .background {
            if !isSnapshot { StopEscapeKey(onEscape: escapeWithNothingFocused) }
        }
        .task(id: MentionSearch(typed: mention.query?.text, folder: session.directory)) { await searchMentionFiles() }
        .task(id: session.info.model?.description) { await store.loadModelOptions(for: session.info.model) }
        .task(id: session.directory) { await store.loadCommands(directory: session.directory) }
        .task(id: session.id) { await store.loadPlanModeSupport(for: session.id) }
        .task(id: store.models.count) {
            guard !isSnapshot, let billing = store.engine as? any EngineModelBilling else { return }
            modelBilling = try? await billing.modelBilling()
        }
        .onChange(of: window.requestedMenu) {
            guard let menu = window.requestedMenu else { return }
            window.requestedMenu = nil
            switch menu {
            case .model: showModelMenu = true
            case .mode: showModeMenu = true
            case .effort: showEffortMenu = true
            }
        }
        .onChange(of: window.showPromptLibrary) {
            if window.showPromptLibrary {
                window.showPromptLibrary = false
                showPromptLibrary = true
            }
        }
        // The rewind sheet for this session (opened from a message's Rewind or `/rewind`).
        .modifier(RewindSheetPresenter(store: store, sessionID: session.id))
        .onChange(of: draft.wrappedValue) {
            slashSelection = firstSlashSelection
            // A draft changed from outside the field (sent, a queued message taken back) has no `@word` to follow.
            let typed = mention.query?.text
            mention.reconcile(with: draft.wrappedValue)
            if mention.query?.text != typed {
                mentionSelection = 0
                mentionChoice = nil
            }
        }
        .onChange(of: session.id) {
            liveDictation.cancel()
            recall.reset()
            mention.close()
            dropTargeted = false
            textDropTargeted = false
            // The field stays on screen for the next session; what Undo holds was typed in the last one.
            textEditor.clearUndo()
        }
        .onDisappear {
            liveDictation.cancel()
            textDropTargeted = false
        }
        .onChange(of: dropTargeted || textDropTargeted) { _, on in dragHighlight?.report("composer", on) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            textDropTargeted = false
        }
    }

    private var composerBox: some View {
        let targeted = dropTargeted || textDropTargeted
        return VStack(alignment: .leading, spacing: theme.z(10)) {
            if let problem = dictation.problem {
                DictationProblemRow(problem: problem) { dictation.dismissProblem() }
            }
            if !attachments.isEmpty {
                attachmentChips
            }
            textArea
            controls
        }
        .modifier(AdaptiveInsetModifier(wide: 14, narrow: 10, threshold: 440))
        .padding(.top, theme.z(12))
        .padding(.bottom, theme.z(10))
        .background(
            RoundedRectangle(cornerRadius: theme.z(16), style: .continuous)
                .fill(theme.elevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.z(16), style: .continuous)
                .strokeBorder(targeted ? theme.accent : theme.border, lineWidth: targeted ? 1.5 : 1)
        )
        .shadow(color: .black.opacity(theme.isDark ? 0.25 : 0.06), radius: theme.z(10), y: theme.z(3))
        .modifier(FileDrop(enabled: !isSnapshot, targeted: $dropTargeted) { urls in attach(urls) })
    }

    /// Adds files to the message box. A file that is already there is not added twice.
    private func attach(_ urls: [URL]) {
        window.attachments[session.id] = ComposerAttachments.adding(urls, to: attachments)
    }

    // MARK: Queue

    private var queue: [QueuedMessage] { store.queue(for: session.id) }

    /// Takes a queued message out of the queue and back into the box (after anything already typed).
    private func edit(_ message: QueuedMessage) {
        guard let message = store.takeQueued(message.id, in: session.id) else { return }
        let current = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.wrappedValue = current.isEmpty ? message.text : current + "\n\n" + message.text
        attach(message.files)
        window.composerFocusToken &+= 1
    }

    // MARK: Side questions

    private var sideQuestionPanel: SideQuestionPanel? {
        if let snapshot = snapshotSideQuestion {
            return SideQuestionPanel(question: snapshot.question, answer: snapshot.answer, streaming: false,
                                     onAsk: { _ in }, onContinue: {}, onClose: {})
        }
        guard let question = store.sideQuestions[session.id] else { return nil }
        let answer = store.sideQuestionAnswer(question)
        return SideQuestionPanel(
                question: question, answer: answer.text, streaming: answer.streaming,
                onAsk: { text in Task { await store.askSideQuestion(text, about: session.id) } },
                onContinue: {
                    Task {
                        if let kept = await store.continueSideQuestion(for: session.id) { window.open(kept.id, store: store) }
                    }
                },
                onClose: {
                    Task { await store.closeSideQuestion(for: session.id) }
                    window.composerFocusToken &+= 1
                })
    }

    /// In split view every pane has a composer, and a shortcut goes to the first control that has it, not the focused
    /// one: only the focused pane's composer carries its shortcut.
    private var ownsShortcuts: Bool {
        guard let host = window.host, let paneID = window.paneID else { return true }
        return host.split.focusedID == paneID
    }

    /// Command-semicolon opens the side question panel, or closes the open one.
    private var sideQuestionShortcut: some View {
        Button("Side question") { toggleSideQuestion() }
            .keyboardShortcut(";", modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private func toggleSideQuestion() {
        if store.sideQuestions[session.id] != nil {
            Task { await store.closeSideQuestion(for: session.id) }
            window.composerFocusToken &+= 1
        } else {
            askSideQuestion("")
        }
    }

    /// `/btw <question>`: asks at once; without a question, opens the panel to type one.
    private func askSideQuestion(_ question: String) {
        if let reason = store.sideQuestionUnavailableReason(session.id) {
            store.addNotice(reason, to: session.id)
            return
        }
        if question.isEmpty {
            store.openSideQuestion(for: session.id)
        } else {
            Task { await store.askSideQuestion(question, about: session.id) }
        }
    }

    /// Return or the send button: `/btw` is handled here, everything else by the window (commands, queue, send).
    private func submit() {
        // Dictating: the message goes once the last words are in the box.
        if liveDictation.isBusy {
            liveDictation.finish(then: submit)
            return
        }
        liveDictation.cancel()
        recall.reset()
        mention.close()
        let text = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if attachments.isEmpty, let command = SlashCommands.parse(text), command.name.lowercased() == "btw" {
            // A side question that cannot be asked here leaves the typed question in the box; the notice says why.
            if let reason = store.sideQuestionUnavailableReason(session.id) {
                store.addNotice(reason, to: session.id)
                return
            }
            draft.wrappedValue = ""
            askSideQuestion(command.arguments)
            return
        }
        window.sendDraft(store: store)
    }

    // MARK: Slash menu

    private var currentText: String { snapshotDraft ?? draft.wrappedValue }

    private var slashMatches: [SlashCommand] {
        let text = currentText
        guard text != slashDismissedFor, let query = SlashCommands.query(in: text) else { return [] }
        let reason = store.sideQuestionUnavailableReason(session.id)
        return SlashCommands.matches(query, in: store.slashCommands(directory: session.directory)).map { command in
            guard command.source == .ensemble, command.name == "btw" else { return command }
            var copy = command
            copy.disabledReason = reason
            return copy
        }
    }

    /// The row the `/` menu starts on: the command whose whole name was typed, so Return on "/mode" runs mode and not
    /// model, which is listed before it; else the first row.
    private var firstSlashSelection: Int {
        guard let typed = SlashCommands.query(in: currentText)?.lowercased(), !typed.isEmpty else { return 0 }
        return slashMatches.firstIndex { $0.name.lowercased() == typed } ?? 0
    }

    private func handleKey(_ key: ComposerKey) -> Bool {
        let matches = slashMatches
        if key == .recallOlder || key == .recallNewer {
            // A recalled message that is a bare command ("/compact") opens the command menu, and the keys still walk
            // on from it. With a menu open for text you typed, they move the cursor as usual.
            let recalling = recall.isRecalling(draft: draft.wrappedValue, attached: attachments)
            guard recalling || (matches.isEmpty && !mentionMenuOpen) else { return false }
            return recallMessage(older: key == .recallOlder)
        }
        if matches.isEmpty, mentionMenuOpen { return handleMentionKey(key) }
        // A menu of the row is open over the box: Return or Enter closes it, and the draft is not sent behind it.
        if key == .submit, closeRowMenus() { return true }
        if matches.isEmpty, key == .escape { return escapeWithNoMenu() }
        guard !matches.isEmpty else { return false }
        switch key {
        case .up: slashSelection = max(0, min(slashSelection, matches.count - 1) - 1)
        case .down: slashSelection = min(matches.count - 1, slashSelection + 1)
        case .tab: draft.wrappedValue = "/\(matches[min(slashSelection, matches.count - 1)].name) "
        case .submit: pick(matches[min(slashSelection, matches.count - 1)])
        case .escape: slashDismissedFor = draft.wrappedValue
        case .recallOlder, .recallNewer: return false
        }
        return true
    }

    // MARK: Escape and the row's menus

    /// A menu of the row is open: permission mode, model, effort or the prompt library.
    private var rowMenuOpen: Bool { showModeMenu || showModelMenu || showEffortMenu || showPromptLibrary }

    /// Closes the row's open menu; false when none was open.
    private func closeRowMenus() -> Bool {
        guard rowMenuOpen else { return false }
        showModeMenu = false
        showModelMenu = false
        showEffortMenu = false
        showPromptLibrary = false
        return true
    }

    /// Escape for the message box with neither the `/` nor the `@` menu open: dictation stops first, then the side
    /// question panel closes, then a working agent stops (Session > Stop). Not while a popover, an open or save panel
    /// or another window has the key: that Escape is theirs.
    private func escapeWithNoMenu() -> Bool {
        if liveDictation.isRecording {
            liveDictation.stop()
            return true
        }
        if store.sideQuestions[session.id] != nil {
            Task { await store.closeSideQuestion(for: session.id) }
            return true
        }
        guard session.isWorking, StopKeys.escapeMayStop(in: textEditor.window) else { return false }
        Task { await store.stop(session.id) }
        return true
    }

    /// Escape with nothing in the window holding the keyboard: the selected session's message box takes it.
    private func escapeWithNothingFocused() -> Bool {
        guard store.selectedSessionID == session.id, !rowMenuOpen, slashMatches.isEmpty, !mentionMenuOpen else { return false }
        return escapeWithNoMenu()
    }

    // MARK: Message recall

    /// Command-Up and Command-Down: swaps the box for an older or newer sent message, with the files that went
    /// with it. False when the key is not recall's here, so it moves the cursor as usual.
    private func recallMessage(older: Bool) -> Bool {
        let history = MessageRecall.history(items: session.items, attachments: session.attachments, queued: queue)
        let text = draft.wrappedValue
        let step = older ? recall.older(draft: text, attached: attachments, history: history)
                         : recall.newer(draft: text, attached: attachments, history: history)
        switch step {
        case .notHandled:
            return false
        case .unchanged:
            return true
        case .show(let change):
            liveDictation.cancel()
            let before = attachments
            let after = ComposerAttachments.adding(change.addFiles, to: ComposerAttachments.removing(change.removeFiles, from: before))
            // Through the field, so Undo takes the files back with the text.
            if !textEditor.setText(change.text, files: after, previousFiles: before, currentFiles: currentFiles, setFiles: setFiles) {
                window.attachments[session.id] = after
                draft.wrappedValue = change.text
            }
            mention.close()
            return true
        }
    }

    /// The attached files, read when the message field's Undo or Redo runs (it may be long after the change).
    private var currentFiles: @MainActor () -> [URL] {
        let sessionID = session.id
        return { [window] in window.attachments[sessionID] ?? [] }
    }

    /// Sets the attached files, for the message field's Undo and Redo.
    private var setFiles: @MainActor ([URL]) -> Void {
        let sessionID = session.id
        return { [window] files in window.attachments[sessionID] = files }
    }

    // MARK: File mentions

    /// What the file search is asked: the text typed after the `@`, in which folder.
    private struct MentionSearch: Equatable {
        var typed: String?
        var folder: String
    }

    /// The rows of the `@` menu: the answer for what is typed now, or, until it arrives, what the last answer
    /// still has for it.
    private var mentionFiles: [FileTreeEntry] {
        if let snapshotMentionFiles { return snapshotMentionFiles }
        guard let typed = mention.query?.text else { return [] }
        if mentionFoundFor == typed { return mentionFound }
        return FileMentions.narrow(mentionFound, to: typed, root: session.directory)
    }

    /// The search for what is typed now has not answered yet.
    private var mentionSearching: Bool {
        // A snapshot with no files draws the menu as it looks while the first search runs.
        if let snapshotMentionFiles { return snapshotMentionFiles.isEmpty }
        guard let typed = mention.query?.text else { return false }
        return mentionFoundFor != typed
    }

    /// The menu is on screen while it has files to offer, or is still looking for some. While it is, the arrow
    /// keys, Return, Tab and Esc are its own.
    private var mentionMenuOpen: Bool {
        if snapshotMentionFiles != nil { return true }
        return mention.query != nil && (!mentionFiles.isEmpty || mentionSearching)
    }

    private func searchMentionFiles() async {
        guard !isSnapshot, let typed = mention.query?.text else {
            mentionFound = []
            mentionFoundFor = nil
            return
        }
        // A short pause, so fast typing starts one search and not one per letter. The first list comes at once.
        if !typed.isEmpty {
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
        }
        let folder = session.directory
        let search = Task.detached(priority: .userInitiated) {
            FileMentions.candidates(root: folder, query: typed, isCancelled: { Task.isCancelled })
        }
        let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard !Task.isCancelled else { return }
        mentionFound = found
        mentionFoundFor = typed
        mentionSelection = FileMentions.selection(keeping: mentionChoice, in: found)
    }

    private func handleMentionKey(_ key: ComposerKey) -> Bool {
        let files = mentionFiles
        switch key {
        case .up, .down:
            mentionSelection = key == .up ? max(0, min(mentionSelection, files.count - 1) - 1)
                                          : max(0, min(files.count - 1, mentionSelection + 1))
            mentionChoice = files.indices.contains(mentionSelection) ? files[mentionSelection].path : nil
        case .tab, .submit:
            // Still searching with nothing to offer: the key waits for the answer instead of sending the message.
            if !files.isEmpty { pickMention(files[min(mentionSelection, files.count - 1)]) }
        case .escape: mention.dismiss()
        case .recallOlder, .recallNewer: return false
        }
        return true
    }

    /// Writes the file where its `@word` was typed and attaches it, which is how each engine is handed a file.
    private func pickMention(_ file: FileTreeEntry) {
        guard let query = mention.query else { return }
        let reference = FileMentions.reference(to: file.path, root: session.directory)
        guard let insertion = FileMentions.insert(reference, for: query, in: draft.wrappedValue) else {
            mention.close()
            return
        }
        let before = attachments
        let after = ComposerAttachments.adding([URL(fileURLWithPath: file.path)], to: before)
        // Through the field, so Undo takes the file back with its `@word`.
        if !textEditor.replace(query.range, with: insertion.replacement, cursor: insertion.cursor, files: after,
                               previousFiles: before, currentFiles: currentFiles, setFiles: setFiles) {
            draft.wrappedValue = insertion.text
            window.attachments[session.id] = after
        }
        mention.close()
    }

    /// The message field reports an edit or a cursor move: the `@` menu opens, follows or closes.
    private func noteCursor(_ event: ComposerCursorEvent) {
        // The keyboard went elsewhere: the menu closes, unless the pointer is on it (a click on a row picks it).
        guard event.focused || !mentionHovered else { return }
        var next = mention
        if event.edited {
            next.textChanged(event.text, cursor: event.cursor)
        } else {
            next.cursorMoved(event.text, cursor: event.cursor)
        }
        // New text after the `@`: the menu starts again from its first row, before any later key press is handled.
        if next.query?.text != mention.query?.text {
            mentionSelection = 0
            mentionChoice = nil
        }
        if next != mention { mention = next }
    }

    /// Return on a command: run it now, or complete it when it takes arguments.
    private func pick(_ command: SlashCommand) {
        if command.source == .ensemble, command.name == "btw" {
            if let reason = command.disabledReason {
                draft.wrappedValue = ""
                store.addNotice(reason, to: session.id)
            } else {
                draft.wrappedValue = "/btw "
            }
            return
        }
        if command.source != .ensemble, command.argumentHint != nil {
            draft.wrappedValue = "/\(command.name) "
            return
        }
        draft.wrappedValue = ""
        window.runSlashCommand(command.name, arguments: "", store: store, session: session)
    }

    // MARK: Text

    private var draft: Binding<String> {
        Binding(get: { window.drafts[session.id] ?? "" }, set: { window.drafts[session.id] = $0 })
    }

    private var attachments: [URL] { window.attachments[session.id] ?? [] }

    private var placeholder: String { session.isWorking ? "Queue a message for when the agent finishes" : "Send a message" }

    @ViewBuilder private var textArea: some View {
        let text = snapshotDraft ?? draft.wrappedValue
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(theme.font(size: 14))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.top, theme.z(2))
                    .allowsHitTesting(false)
            }
            if isSnapshot {
                Text(text)
                    .font(theme.font(size: 14))
                    .foregroundStyle(theme.textPrimary)
                    .padding(.top, theme.z(2))
                    .frame(maxWidth: .infinity, minHeight: theme.z(22), alignment: .topLeading)
            } else {
                ComposerTextView(
                    text: draft,
                    height: $textHeight,
                    focusToken: window.composerFocusToken,
                    fontSize: theme.z(14),
                    textColor: NSColor(theme.textPrimary),
                    accentColor: NSColor(theme.accent),
                    onSubmit: submit,
                    onSteer: {
                        if liveDictation.isBusy {
                            liveDictation.finish(then: { window.steerDraft(store: store) })
                            return
                        }
                        liveDictation.cancel()
                        recall.reset()
                        mention.close()
                        window.steerDraft(store: store)
                    },
                    onCycleMode: { Task { await store.setPermissionMode(store.nextPermissionMode(for: session.id), for: session.id) } },
                    onKey: handleKey,
                    onCursor: noteCursor,
                    editor: textEditor,
                    dictation: liveDictation,
                    onAttach: attach,
                    onDropTargeted: { textDropTargeted = $0 }
                )
                .frame(height: min(max(textHeight, theme.z(22)), theme.z(220)))
            }
        }
    }

    private var attachmentChips: some View {
        ComposerAttachmentChips(urls: attachments) { url in
            window.attachments[session.id]?.removeAll { $0 == url }
        }
    }

    // MARK: Controls

    /// The bottom row at the widest level that fits (`ComposerRowLevel`). Only the level shown is in the window, so
    /// each menu's popover opens from the one control that is on screen.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            // While the More menu holds the "Work in a copy" switch, the row keeps the menu on screen.
            if !switchInMore {
                row(.full)
                row(.iconChips)
            }
            row(.more)
            row(.compact)
            row(.truncated)
            row(.twoLines)
        }
    }

    @ViewBuilder private func row(_ level: ComposerRowLevel) -> some View {
        if level == .twoLines {
            VStack(alignment: .leading, spacing: theme.z(4)) {
                HStack(spacing: theme.z(4)) {
                    modeChip(iconOnly: true)
                    modelChip(maxTitleWidth: nil)
                    Spacer(minLength: 0)
                    moreMenu(level)
                }
                HStack(spacing: theme.z(4)) {
                    attachButton
                    PowerMenuButton(holder: .session(session.id))
                    Spacer(minLength: theme.z(8))
                    DictationButton(dictation: dictation)
                    sendButton
                        .padding(.leading, theme.z(4))
                }
            }
        } else {
            HStack(spacing: theme.z(4)) {
                if !level.attachInMore {
                    attachButton
                    promptLibraryButton
                }
                modeChip(iconOnly: level != .full)
                if !level.attachInMore { PowerMenuButton(holder: .session(session.id)) }
                Spacer(minLength: theme.z(8))
                modelChip(maxTitleWidth: level == .truncated ? theme.z(ComposerRowLevel.truncatedModelWidth) : nil)
                if !level.effortInMore {
                    effortChip(iconOnly: level != .full)
                    fastToggle
                }
                moreMenu(level)
                DictationButton(dictation: dictation)
                sendButton
                    .padding(.leading, theme.z(4))
            }
        }
    }

    private var effortOptions: ModelOptions? {
        guard let options = store.options(for: session.info.model), !options.effortLevels.isEmpty else { return nil }
        return options
    }

    private var hasFastMode: Bool { store.options(for: session.info.model)?.supportsFastMode == true }

    /// The status line hid its "Work in a copy" switch and the switch applies to this session.
    private var switchInMore: Bool {
        worktreeSwitchInMore && WorktreeStatusControls.showsSwitch(store: store, session: session)
    }

    private func moreItems(_ level: ComposerRowLevel) -> ComposerMoreItems {
        ComposerMoreItems(effort: level.effortInMore && effortOptions != nil,
                          fast: level.effortInMore && hasFastMode,
                          workInCopy: switchInMore,
                          attach: level.attachInMore,
                          keepAwake: level.attachInMore && power != nil,
                          promptLibrary: !level.showsPromptLibraryButton)
    }

    /// The More menu with what this level moved out of the row; nothing when it moved nothing. Effort's own menu
    /// (`/effort`, the command palette) and the Prompt library (Shift-Command-L, `/prompts`) open from here while they
    /// are inside.
    @ViewBuilder private func moreMenu(_ level: ComposerRowLevel) -> some View {
        let items = moreItems(level)
        if !items.isEmpty {
            ComposerMoreMenu(store: store, session: session, window: window, items: items, options: effortOptions,
                             onAttach: attachFiles,
                             onPromptLibrary: {
                                 // After the menu has closed: its popover and the library's open from the same button.
                                 DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { showPromptLibrary = true }
                             })
                .popover(isPresented: items.effort ? $showEffortMenu : .constant(false), arrowEdge: .bottom) {
                    effortMenu
                }
                // Its own anchor of the same size, so the button does not carry two popovers.
                .background {
                    Color.clear
                        .popover(isPresented: items.promptLibrary ? $showPromptLibrary : .constant(false), arrowEdge: .bottom) {
                            promptLibraryPopover
                        }
                }
        }
    }

    private var attachButton: some View {
        ComposerIconButton(symbol: "paperclip", help: "Attach files", action: attachFiles)
    }

    private var promptLibraryButton: some View {
        ComposerIconButton(symbol: "text.book.closed", help: "Prompt library (Shift-Command-L)") {
            showPromptLibrary.toggle()
        }
        .popover(isPresented: $showPromptLibrary, arrowEdge: .bottom) {
            promptLibraryPopover
        }
    }

    private var promptLibraryPopover: some View {
        PromptLibraryPopover(currentDraft: draft.wrappedValue, onInsert: { snippet in
            let existing = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.wrappedValue = existing.isEmpty ? snippet : existing + "\n\n" + snippet
            window.composerFocusToken &+= 1
        }, onClose: {
            showPromptLibrary = false
        })
        .ensembleTheme()
    }

    private func attachFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: session.directory)
        panel.prompt = "Attach"
        if panel.runModal() == .OK {
            attach(panel.urls)
        }
    }

    private func modeChip(iconOnly: Bool) -> some View {
        let mode = session.permissionMode
        return ComposerChip(symbol: mode.symbolName, title: mode.label,
                            tint: modeTint(mode), iconOnly: iconOnly) {
            showModeMenu.toggle()
        }
        .fixedSize()
        .help(iconOnly ? "Permission mode: \(mode.label) (Shift-Tab to switch)" : "Permission mode (Shift-Tab to switch)")
        .accessibilityLabel("Permission mode")
        .accessibilityValue(mode.label)
        .popover(isPresented: $showModeMenu, arrowEdge: .bottom) {
            ModeMenuContent(current: mode, planSupport: store.planModeSupport(for: session.id)) { newMode in
                showModeMenu = false
                Task { await store.setPermissionMode(newMode, for: session.id) }
            }
            .ensembleTheme()
        }
    }

    /// Colour signal per safety level so the active permission posture reads at a glance.
    private func modeTint(_ mode: PermissionMode) -> Color? {
        switch mode {
        case .bypass: theme.danger
        case .plan: theme.accentSecondary
        case .auto: theme.accent
        case .ask: theme.warning
        case .acceptEdits: theme.contextBlue
        }
    }

    /// The model's name (staged next-message model when present, otherwise active); the row counts it as at most
    /// `maxTitleWidth` wide when given, and cuts it to the room left.
    private func modelChip(maxTitleWidth: CGFloat?) -> some View {
        let effective = store.effectiveModel(for: session)
        let staged = store.stagedModel(for: session.id)
        let name = store.modelName(effective)
        // How the model is paid for, when it can run more than one way ("API key", "Subscription").
        let way = ModelAccess.way(for: effective, providers: store.providers, access: ModelPickerAccess.shared.providers)
        let paid = way.map { ", paid with \($0.title)" } ?? ""
        let helpText = staged != nil
            ? "Next message: \(name)\(paid) (current: \(store.modelName(session.info.model)))"
            : "Model: \(name)\(paid)"
        // Why this model: a folder's default, the app default, or staged for another engine (`ModelPickReason`).
        let why = store.modelPickReason(for: session).map { ". " + $0.line } ?? ""
        return ComposerChip(symbol: nil, title: name, tint: staged != nil ? theme.accent : nil,
                            badge: staged != nil ? "Next" : nil, detail: way?.shortTitle, maxTitleWidth: maxTitleWidth) {
            showModelMenu.toggle()
        }
        .help(helpText + why)
        .accessibilityLabel("Model")
        .accessibilityValue((staged != nil ? "\(name), next message" : name) + paid)
        // With a model staged for the next message, a secondary click offers to keep the current one.
        .secondaryClickAppMenuWhenAny("Model actions", width: 260) { modelChipMenu }
        .popover(isPresented: $showModelMenu, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                ModelPickerView(models: store.models, billing: modelBilling, current: effective,
                                context: .init(store: store, session: session)) { ref in
                    showModelMenu = false
                    Task { await ModelSwitcher.pick(ref, session: session, store: store, window: window) }
                }
                if staged != nil {
                    HLine(color: theme.border)
                    Button {
                        store.clearStagedModel(for: session.id)
                        showModelMenu = false
                    } label: {
                        HStack(spacing: theme.z(6)) {
                            Image(systemName: "xmark")
                                .font(theme.font(size: 10.5, weight: .semibold))
                            Text("Keep \(store.modelName(session.info.model))")
                                .font(theme.font(size: 12.5))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, theme.z(14))
                        .frame(height: theme.z(32))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle(raised: true))
                    .padding(theme.z(4))
                    .background(theme.popover)
                }
            }
            .ensembleTheme()
        }
        // Offered the row's room before the spacer, so the name is only cut when the row is short of room. Last, so
        // the row sees it.
        .layoutPriority(1)
    }

    /// The model chip's secondary-click menu: "Keep" the current model while another one is staged, else nothing.
    private var modelChipMenu: [AppMenuSection] {
        guard store.stagedModel(for: session.id) != nil else { return [] }
        let sessionID = session.id
        return [AppMenuSection(id: "staged", items: [
            AppMenuItem(id: "keep", title: "Keep \(store.modelName(session.info.model))", symbol: "xmark") { [store] in
                store.clearStagedModel(for: sessionID)
            },
        ])]
    }

    /// Effort for this model, when the engine offers it.
    @ViewBuilder private func effortChip(iconOnly: Bool) -> some View {
        if let options = effortOptions {
            let current = session.effort ?? options.defaultEffort
            ComposerChip(symbol: "gauge.with.dots.needle.50percent", title: current?.label ?? "Effort", tint: nil, iconOnly: iconOnly) {
                showEffortMenu.toggle()
            }
            .fixedSize()
            .help(iconOnly ? "Effort: \(current?.label ?? "default"). How hard the model thinks" : "How hard the model thinks")
            .accessibilityLabel("Effort")
            .accessibilityValue(current?.label ?? "Default")
            .popover(isPresented: $showEffortMenu, arrowEdge: .bottom) {
                effortMenu
            }
        }
    }

    @ViewBuilder private var effortMenu: some View {
        if let options = effortOptions {
            EffortMenuContent(levels: options.effortLevels, current: session.effort ?? options.defaultEffort) { level in
                showEffortMenu = false
                Task { await store.setEffort(level, for: session.id) }
            }
            .ensembleTheme()
        }
    }

    /// Fast mode, when the model has one.
    @ViewBuilder private var fastToggle: some View {
        if hasFastMode {
            let on = session.fastMode
            FastModeToggle(isOn: on) {
                Task { await store.setFastMode(!on, for: session.id) }
            }
        }
    }

    @ViewBuilder private var sendButton: some View {
        // While dictating, Send waits for the last words, so it is ready even before any text has come.
        let hasText = !(snapshotDraft ?? draft.wrappedValue).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !attachments.isEmpty || dictation.isBusy
        if session.isWorking && !hasText {
            Button {
                Task { await store.stop(session.id) }
            } label: {
                RoundedRectangle(cornerRadius: theme.z(2.5))
                    .fill(theme.background)
                    .frame(width: theme.z(10), height: theme.z(10))
                    .frame(width: theme.z(30), height: theme.z(30))
                    .background(Circle().fill(theme.textPrimary))
                    .contentShape(Circle())
            }
            .buttonStyle(FilledHoverButtonStyle())
            .help("Stop (Esc or Command-period)")
            .accessibilityLabel("Stop")
        } else {
            Button {
                submit()
            } label: {
                Image(systemName: "arrow.up")
                    .font(theme.font(size: 13, weight: .bold))
                    .foregroundStyle(hasText ? theme.onAccent : theme.textTertiary)
                    .frame(width: theme.z(30), height: theme.z(30))
                    .background(Circle().fill(hasText ? theme.accent : theme.raisedFill))
                    .contentShape(Circle())
            }
            .buttonStyle(FilledHoverButtonStyle(fill: .accent))
            .disabled(!hasText)
            .help(session.isWorking ? "Return queues, Option-Return steers now" : "Send (Return)")
            .accessibilityLabel(session.isWorking ? "Queue" : "Send")
        }
    }
}

/// The small x on an attachment chip; it darkens under the pointer.
private struct AttachmentRemoveButton: View {
    let label: String
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(theme.font(size: 9, weight: .bold))
                .foregroundStyle(hovering ? theme.textPrimary : theme.textTertiary)
                .frame(width: theme.z(16), height: theme.z(16))
                .background(Circle().fill(hovering ? theme.raisedHover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Slim dismissible bar above the composer when a model switch is staged for the next message.
private struct StagedModelBanner: View {
    let stagedName: String
    let currentName: String
    let onClear: () -> Void
    @Environment(\.theme) private var theme
    @State private var clearHovering = false

    var body: some View {
        HStack(spacing: theme.z(8)) {
            Image(systemName: "arrow.right.circle.fill")
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.accent)
            Text("Next message: \(stagedName)")
                .font(theme.font(size: 12, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: theme.z(8))
            Button(action: onClear) {
                HStack(spacing: theme.z(4)) {
                    Text(currentName.isEmpty ? "Cancel" : "Keep \(currentName)")
                        .lineLimit(1)
                    Image(systemName: "xmark")
                        .font(theme.font(size: 9, weight: .semibold))
                }
                .font(theme.font(size: 11.5))
                .foregroundStyle(clearHovering ? theme.textPrimary : theme.textSecondary)
                .padding(.horizontal, theme.z(7))
                .frame(height: theme.z(22))
                .background(
                    RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                        .fill(clearHovering ? theme.hover : .clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .onHover { clearHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: clearHovering)
            .help(currentName.isEmpty ? "Cancel staged model switch" : "Keep \(currentName)")
        }
        .padding(.horizontal, theme.z(10))
        .padding(.vertical, theme.z(5))
        .background(
            RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                .fill(theme.elevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Next message: \(stagedName)")
    }
}

/// Fast mode button in the composer's bottom row, matching `ComposerIconButton` and `ComposerChip` hover states.
private struct FastModeToggle: View {
    let isOn: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "bolt.fill" : "bolt")
                .font(theme.font(size: 13))
                .foregroundStyle(isOn ? theme.accent : (hovering ? theme.textPrimary : theme.textSecondary))
                .frame(width: theme.z(30), height: theme.z(28))
                .background(
                    RoundedRectangle(cornerRadius: theme.z(8), style: .continuous)
                        .fill(isOn ? theme.accent.opacity(hovering ? 0.20 : 0.14) : (hovering ? theme.hover : .clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(isOn ? "Fast mode is on" : "Fast mode is off")
        .accessibilityLabel("Fast mode")
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// Round icon button in the composer's bottom row.
struct ComposerIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(theme.font(size: 13.5))
                .foregroundStyle(theme.textSecondary)
                .frame(width: theme.z(30), height: theme.z(30))
                .background(Circle().fill(hovering ? theme.hover : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// How much of the composer's bottom row fits, widest first; the row shows the first level that fits its width.
enum ComposerRowLevel: Int, Comparable {
    /// Every control with its label.
    case full
    /// Permission mode and effort show their icons only (the name is in the tooltip and the accessibility value).
    case iconChips
    /// Effort and fast mode move into the More menu.
    case more
    /// Attach and Keep awake move into the More menu too.
    case compact
    /// The model's name is counted as `truncatedModelWidth` wide, and cut to the room the row leaves it.
    case truncated
    /// Two lines: permission mode, model and More above; attach, Keep awake, dictation and send below.
    case twoLines

    /// The model name's width at `.truncated`, before zoom.
    static let truncatedModelWidth: CGFloat = 58

    static func < (lhs: ComposerRowLevel, rhs: ComposerRowLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    var effortInMore: Bool { self >= .more }
    var attachInMore: Bool { self == .compact || self == .truncated }
    /// The Prompt library has its own button in the row; at the other levels it is in the More menu.
    var showsPromptLibraryButton: Bool { !attachInMore && self != .twoLines }
}

/// Text chip with an optional icon and a small chevron (mode and model pickers). Icon-only drops the text (callers give
/// the full text in the tooltip and the accessibility value).
struct ComposerChip: View {
    let symbol: String?
    let title: String
    let tint: Color?
    var badge: String? = nil
    /// After the title in a quieter colour and never cut ("API key" after a model's name).
    var detail: String? = nil
    var iconOnly = false
    /// The row counts the title as at most this wide; it is cut to the room the row gives it.
    var maxTitleWidth: CGFloat?
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.z(5)) {
                if let symbol {
                    Image(systemName: symbol).font(theme.font(size: 11.5))
                }
                if !iconOnly || symbol == nil {
                    CappedWidth(maxWidth: maxTitleWidth ?? .infinity) {
                        Text(title)
                            .font(theme.font(size: 12.5))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    if let detail {
                        Text("\u{00B7} \(detail)")
                            .font(theme.font(size: 12.5))
                            .foregroundStyle(tint == nil ? theme.textTertiary : theme.textSecondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if let badge {
                        Text(badge)
                            .font(theme.font(size: 10, weight: .semibold))
                            .foregroundStyle(theme.accent)
                            .padding(.horizontal, theme.z(5))
                            .frame(height: theme.z(16))
                            .background(Capsule().fill(theme.accent.opacity(0.14)))
                            .fixedSize()
                    }
                }
                Image(systemName: "chevron.down")
                    .font(theme.font(size: 8, weight: .bold))
                    .opacity(0.7)
            }
            .foregroundStyle(tint ?? (hovering ? theme.textPrimary : theme.textSecondary))
            .padding(.horizontal, theme.z(iconOnly && symbol != nil ? 7 : 9))
            .frame(height: theme.z(28))
            .background(
                RoundedRectangle(cornerRadius: theme.z(8), style: .continuous)
                    .fill(hovering ? theme.hover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Counts its content as at most `maxWidth` wide when the row measures its ideal width (so the row picks the level with
/// the cut name), but takes more of the name when the row has room for it.
private struct CappedWidth: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        return content.sizeThatFits(ProposedViewSize(width: proposal.width ?? maxWidth, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

/// Accepts dropped files and pictures (including screenshots or images dragged out of apps without a file).
/// Ignores sidebar session drags and plain web links, and clears its highlight if a drag ends without `dropExited`.
/// Off in snapshots, where the drop target cannot be drawn.
struct FileDrop: ViewModifier {
    let enabled: Bool
    @Binding var targeted: Bool
    let onDrop: @MainActor ([URL]) -> Void
    @State private var cleanupTask: Task<Void, Never>?

    static let acceptedTypes: [UTType] = [.fileURL, .image, .png, .tiff, .jpeg]

    func body(content: Content) -> some View {
        if enabled {
            content
                .onDrop(of: Self.acceptedTypes, delegate: Delegate(targeted: $targeted, onDrop: onDrop))
                .onChange(of: targeted) { _, active in
                    cleanupTask?.cancel()
                    cleanupTask = nil
                    guard active else { return }
                    // Guard against macOS dropping `dropExited` (Escape cancel, rapid pointer exit, nested views).
                    cleanupTask = Task { @MainActor in
                        while !Task.isCancelled, NSEvent.pressedMouseButtons & 1 != 0 {
                            try? await Task.sleep(for: .milliseconds(80))
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        targeted = false
                    }
                }
                .onDisappear {
                    cleanupTask?.cancel()
                    cleanupTask = nil
                    targeted = false
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    cleanupTask?.cancel()
                    cleanupTask = nil
                    targeted = false
                }
        } else {
            content
        }
    }

    private struct Delegate: DropDelegate {
        @Binding var targeted: Bool
        let onDrop: @MainActor ([URL]) -> Void

        func validateDrop(info: DropInfo) -> Bool { FileDrop.isSupported(info) }

        func dropEntered(info: DropInfo) {
            targeted = FileDrop.isSupported(info)
        }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            let ok = FileDrop.isSupported(info)
            targeted = ok
            return DropProposal(operation: ok ? .copy : .forbidden)
        }

        func dropExited(info: DropInfo) {
            targeted = false
        }

        func performDrop(info: DropInfo) -> Bool {
            targeted = false
            guard FileDrop.isSupported(info) else { return false }
            return FileDrop.load(info.itemProviders(for: FileDrop.acceptedTypes), onDrop: onDrop)
        }
    }

    /// True when the drag over a drop target is a file or picture this takes (not a sidebar session).
    static func isSupported(_ info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: [SessionDrag.type]) { return false }
        if MainActor.assumeIsolated({ SessionDragState.shared.activeSessionID != nil }) { return false }
        return info.hasItemsConforming(to: FileDrop.acceptedTypes)
    }

    private static let imageTypes: [UTType] = [.png, .tiff, .jpeg, .heic, .gif, .webP, .image]

    /// Reads dropped files, and pictures without a file (saved as PNGs in the picture cache), and passes each on.
    /// False when nothing in the drop can be read.
    static func load(_ providers: [NSItemProvider], onDrop: @escaping @MainActor ([URL]) -> Void) -> Bool {
        guard !providers.isEmpty else { return false }
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = if let url = item as? URL {
                        url
                    } else if let data = item as? Data {
                        URL(dataRepresentation: data, relativeTo: nil)
                    } else if let string = item as? String {
                        URL(string: string)
                    } else {
                        nil
                    }
                    guard let url, url.isFileURL else { return }
                    Task { @MainActor in onDrop([url]) }
                }
            } else if let imageType = imageTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) {
                handled = true
                _ = provider.loadDataRepresentation(forTypeIdentifier: imageType.identifier) { data, _ in
                    guard let data, let png = pngData(from: data, type: imageType) else { return }
                    Task { @MainActor in
                        let cache = MessagePictureCache(directory: MessagePictureCache.appDirectory)
                        if let url = cache.store(data: png) { onDrop([url]) }
                    }
                }
            }
        }
        return handled
    }

    /// Keeps PNG bytes as they are; converts TIFF, JPEG, HEIC or other images to PNG for the picture cache.
    private static func pngData(from data: Data, type: UTType) -> Data? {
        if type == .png { return data }
        if let bitmap = NSBitmapImageRep(data: data), let png = bitmap.representation(using: .png, properties: [:]) {
            return png
        }
        if let image = NSImage(data: data), let tiff = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff) {
            return bitmap.representation(using: .png, properties: [:])
        }
        return nil
    }
}


/// The files and pictures attached to a message, above its text: a picture shows itself, a file its name; each has
/// an x to take it off.
struct ComposerAttachmentChips: View {
    let urls: [URL]
    let onRemove: (URL) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        AdaptiveScroll(.horizontal, snapshotAlignment: .leading) {
            HStack(spacing: theme.z(6)) {
                ForEach(urls, id: \.self) { url in
                    let attachment = MessageAttachments.forFiles([url]).first
                    let isPicture = attachment?.kind == .image
                    HStack(spacing: theme.z(6)) {
                        if isPicture {
                            // A picture shows itself; its name is the tooltip.
                            PictureThumbnail(path: url.path, label: attachment?.label ?? "Picture", height: 40)
                                .help(attachment?.label ?? "Picture")
                        } else {
                            Image(systemName: "doc")
                                .font(theme.font(size: 11))
                                .foregroundStyle(theme.textTertiary)
                            Text(url.lastPathComponent)
                                .font(theme.font(size: 12))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                        }
                        AttachmentRemoveButton(label: "Remove \(attachment?.label ?? url.lastPathComponent)") {
                            onRemove(url)
                        }
                    }
                    .padding(.leading, theme.z(isPicture ? 4 : 8))
                    .padding(.trailing, theme.z(isPicture ? 4 : 8))
                    .frame(height: theme.z(isPicture ? 48 : 26))
                    .background(RoundedRectangle(cornerRadius: theme.z(isPicture ? 12 : 7)).fill(theme.hover))
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}
