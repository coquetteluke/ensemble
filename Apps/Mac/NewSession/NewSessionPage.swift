import SwiftUI
import AppKit
import EnsembleKit

/// New session, inside the main window: an empty page with the message box at the bottom and, under it, the folder,
/// the "work in a copy" box, the model with its "Always use ... in this folder" box, and the permission mode. The model
/// starts as the folder's default (`SessionStore.defaultModel(forFolder:)`) and follows the folder until one is picked
/// by hand. A model that cannot work as an agent shows the fit bar above the message box. The first message creates
/// the session and sends.
struct NewSessionPage: View {
    let store: SessionStore
    @Bindable var window: WindowState
    /// Snapshots preset the folder, the draft, the copy switch and the model.
    var initialDirectory = ""
    var initialDraft = ""
    var initialWorktree = false
    var initialModel: ModelRef?
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot

    @State private var text = ""
    @State private var textHeight: CGFloat = 22
    @State private var directory = ""
    @State private var modelID = ""
    @State private var mode: PermissionMode = .auto
    @State private var inWorktree = false
    @State private var creating = false
    @State private var error: String?
    @State private var showFolderMenu = false
    @State private var showModelMenu = false
    @State private var showModeMenu = false
    @State private var worktreeHover = false
    @State private var folderDefaultHover = false
    @State private var modelBilling: [String: ModelBilling]?
    /// True once a model was picked on this page: the folder's default no longer replaces it.
    @State private var modelPickedByHand = false
    /// Why the app chose the model shown (the folder's default, the app's). Nil for a model picked by hand.
    @State private var modelReason: ModelPickReason?
    /// Files and pictures that go with the first message.
    @State private var attachments: [URL] = []
    @State private var dictation = DictationController()
    @State private var dropTargeted = false
    @State private var textDropTargeted = false
    /// The page takes files dropped anywhere on it, under the drop overlay.
    @State private var dragHighlight = FileDragHighlight()
    @State private var pageDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ConstellationMark(size: 30, badge: true)
                .opacity(0.9)
                .padding(.bottom, theme.z(10))
            Text(directory.isEmpty ? "Choose a folder to start" : Format.folderName(directory))
                .font(theme.font(size: 15, weight: .medium))
                .foregroundStyle(theme.textSecondary)
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: theme.z(8)) {
                if let line = store.newSessionTrustLine(directory: directory, model: ModelRef(string: modelID)) {
                    NewSessionTrustRow(line: line, error: store.trustError(for: directory)) {
                        store.trustFolder(directory)
                    }
                    .padding(.horizontal, theme.z(6))
                }
                if let error {
                    Text(error)
                        .font(theme.font(size: 12))
                        .foregroundStyle(theme.danger)
                        .padding(.horizontal, theme.z(6))
                }
                if let warning = fitWarnings.first {
                    // The model stays chosen. The bar says what will not work and names the model that can.
                    ModelFitBar(sentence: warning.sentence,
                                switchTitle: warning.alternative.map { "Switch to \($0.name)" },
                                onSwitch: { if let alternative = warning.alternative { pickModel(alternative.ref) } })
                }
                messageBox
                // Only the row that fits is in the window, so each chip's popover opens from the one on screen.
                ViewThatFits(in: .horizontal) {
                    optionsRow(shortFolderDefault: false)
                    optionsRow(shortFolderDefault: true)
                }
            }
            .frame(maxWidth: theme.z(760))
            .padding(.horizontal, theme.z(24))
            .padding(.bottom, theme.z(18))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
        .background { cancelShortcut }
        .modifier(FileDrop(enabled: !isSnapshot, targeted: $pageDropTargeted) { urls in attach(urls) })
        .modifier(FileDropOverlayModifier(highlight: dragHighlight))
        .onChange(of: pageDropTargeted) { _, on in dragHighlight.report("page", on) }
        .onDisappear { dictation.cancel() }
        .task(id: "\(directory)|\(WorkspaceTrust.shared.isTrusted(directory))") {
            guard !directory.isEmpty else { return }
            await store.checkWorktreeAvailability(directory)
        }
        .task(id: store.models.count) {
            guard !isSnapshot, let billing = store.engine as? any EngineModelBilling else { return }
            modelBilling = try? await billing.modelBilling()
            // Now the catalog knows who pays for each model: show the default as the composer would list it.
            if !modelPickedByHand { applyDefaultModel() }
        }
        .onAppear(perform: loadDefaults)
        .onChange(of: window.newSessionToken) { loadDefaults() }
        .onChange(of: window.newSessionSubmitToken) { create() }
        .onChange(of: directory) {
            // Another folder brings its own default model, unless a model was picked by hand on this page.
            if !modelPickedByHand { applyDefaultModel() }
        }
        .onChange(of: store.models.count) {
            // The model list arrived after the page opened.
            if modelID.isEmpty { applyDefaultModel() }
        }
        .onChange(of: store.defaultModelChoice(forFolder: directory).model) {
            // The default changed under the page (a local runtime stopped, or the folder's default can no longer run):
            // a model the app chose follows it. A model picked by hand stays.
            if !modelPickedByHand { applyDefaultModel() }
        }
    }

    // MARK: Message box

    private var messageBox: some View {
        let targeted = dropTargeted || textDropTargeted
        return VStack(alignment: .leading, spacing: theme.z(10)) {
            if let problem = dictation.problem {
                DictationProblemRow(problem: problem) { dictation.dismissProblem() }
            }
            if !attachments.isEmpty {
                ComposerAttachmentChips(urls: attachments) { url in attachments.removeAll { $0 == url } }
            }
            messageRow
        }
        .padding(.leading, theme.z(16))
        .padding(.trailing, theme.z(10))
        .padding(.vertical, theme.z(10))
        .background(RoundedRectangle(cornerRadius: theme.z(16), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(16), style: .continuous)
            .strokeBorder(targeted ? theme.accent : theme.border, lineWidth: targeted ? 1.5 : 1))
        .shadow(color: .black.opacity(theme.isDark ? 0.25 : 0.06), radius: theme.z(10), y: theme.z(3))
        .modifier(FileDrop(enabled: !isSnapshot, targeted: $dropTargeted) { urls in attach(urls) })
        .onChange(of: targeted) { _, on in dragHighlight.report("composer", on) }
    }

    private var messageRow: some View {
        HStack(alignment: .center, spacing: theme.z(6)) {
            ComposerIconButton(symbol: "paperclip", help: "Attach files", action: attachFiles)
                .padding(.leading, theme.z(-8))
            ZStack(alignment: .leading) {
                if text.isEmpty {
                    Text("Describe a task or ask a question")
                        .font(theme.font(size: 14))
                        .foregroundStyle(theme.textTertiary)
                        .padding(.top, theme.z(2))
                        .allowsHitTesting(false)
                }
                if isSnapshot {
                    Color.clear.frame(height: theme.z(22))
                } else {
                ComposerTextView(
                    text: $text,
                    height: $textHeight,
                    focusToken: window.composerFocusToken,
                    fontSize: theme.z(14),
                    textColor: NSColor(theme.textPrimary),
                    accentColor: NSColor(theme.accent),
                    onSubmit: create,
                    onCycleMode: cycleMode,
                    dictation: dictation,
                    onAttach: attach,
                    onDropTargeted: { textDropTargeted = $0 }
                )
                .frame(height: min(max(textHeight, theme.z(22)), theme.z(220)))
                }
            }
            .frame(minHeight: theme.z(28))
            DictationButton(dictation: dictation)
            Button(action: create) {
                Image(systemName: creating ? "ellipsis" : "arrow.up")
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(canSend || dictation.isBusy ? theme.onAccent : theme.textTertiary)
                    .frame(width: theme.z(28), height: theme.z(28))
                    .background(Circle().fill(canSend || dictation.isBusy ? theme.accent : theme.hover))
            }
            .buttonStyle(FilledHoverButtonStyle(fill: .accent))
            .disabled(!canSend && !dictation.isBusy)
            .help("Start the session and send (Return)")
            .accessibilityLabel("Start the session and send")
        }
    }

    private func attach(_ urls: [URL]) {
        attachments = ComposerAttachments.adding(urls, to: attachments)
        window.composerFocusToken &+= 1
    }

    private func attachFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if !directory.isEmpty { panel.directoryURL = URL(fileURLWithPath: directory) }
        panel.prompt = "Attach"
        if panel.runModal() == .OK { attach(panel.urls) }
    }

    // MARK: Folder, copy, model, mode

    private func optionsRow(shortFolderDefault: Bool) -> some View {
        HStack(spacing: theme.z(2)) {
            folderMenu
            if showsWorktreeOption { worktreeBox }
            Spacer(minLength: theme.z(8))
            if showsFolderDefaultOption { folderDefaultBox(short: shortFolderDefault) }
            modelMenu
            modeMenu
        }
        .padding(.horizontal, theme.z(2))
    }

    private var folderMenu: some View {
        ComposerChip(symbol: "folder", title: directory.isEmpty ? "Choose folder" : Format.folderName(directory), tint: nil,
                     maxTitleWidth: theme.z(220)) {
            showFolderMenu.toggle()
        }
        .fixedSize()
        .help(directory.isEmpty ? "Folder the session works in" : Format.abbreviatedPath(directory))
        .popover(isPresented: $showFolderMenu, arrowEdge: .bottom) {
            FolderMenuContent(folders: Array(recentFolders.prefix(12)), current: directory) { folder in
                showFolderMenu = false
                directory = folder
            } onChoose: {
                showFolderMenu = false
                chooseFolder()
            }
            .ensembleTheme()
        }
    }

    private var worktreeBox: some View {
        Button {
            if worktreeAvailable { inWorktree.toggle() }
        } label: {
            HStack(spacing: theme.z(6)) {
                Image(systemName: inWorktree && worktreeAvailable ? "checkmark.square.fill" : "square")
                    .font(theme.font(size: 12))
                    .foregroundStyle(inWorktree && worktreeAvailable ? theme.accent : theme.textTertiary)
                Text("Worktree")
                    .font(theme.font(size: 12.5))
            }
            .foregroundStyle(worktreeAvailable ? theme.textSecondary : theme.textTertiary)
            .padding(.horizontal, theme.z(9))
            .frame(height: theme.z(28))
            .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(worktreeHover ? theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { worktreeHover = $0 }
        .help(worktreeAvailable ? "Work in a copy: the session gets its own checkout on a new branch, in .ensemble/worktrees inside this folder"
              : (worktreeReason ?? "Checking the folder"))
    }

    private var modelMenu: some View {
        // How the model is paid for, when it can run more than one way ("API key", "Subscription").
        let way = ModelAccess.way(for: ModelRef(string: modelID), providers: store.providers,
                                  access: ModelPickerAccess.shared.providers)
        let named = selectedModelName + (way.map { ", paid with \($0.title)" } ?? "")
        return ComposerChip(symbol: nil, title: selectedModelName, tint: nil, detail: way?.shortTitle, maxTitleWidth: theme.z(200)) {
            showModelMenu.toggle()
        }
        .fixedSize()
        // When the app chose the model, the tooltip says why.
        .help(modelReason.map { "Model: \(named). \($0.line)" } ?? "Model: \(named)")
        .accessibilityLabel("Model")
        .accessibilityValue(named)
        .popover(isPresented: $showModelMenu, arrowEdge: .bottom) {
            // The page's job is a new agent session: models that cannot do it, or whose runtime is not running, are
            // marked. With the store as context the picker offers each model's ways to pay and takes a key in place.
            ModelPickerView(models: store.models, billing: modelBilling, current: ModelRef(string: modelID),
                            context: .init(store: store, session: nil)) { ref in
                showModelMenu = false
                pickModel(ref)
            }
            .ensembleTheme()
        }
    }

    /// "Always use <model> in this folder": ticked while this folder's own default is the model shown. Ticking saves
    /// it as the folder's default (`FolderRules`), unticking removes it. `short` is the label for a narrow row.
    private func folderDefaultBox(short: Bool) -> some View {
        let on = isFolderDefault
        let name = selectedModelName
        let folder = Format.folderName(ruleFolder)
        return Button {
            store.folderRules.setDefaultModel(on ? nil : ModelRef(string: modelID), for: ruleFolder)
            // The folder's default changed under the page: a model the app chose follows it (unticking goes back to
            // the default model), and its reason is the new one. A model picked by hand stays.
            if !modelPickedByHand { applyDefaultModel() }
        } label: {
            HStack(spacing: theme.z(6)) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(theme.font(size: 12))
                    .foregroundStyle(on ? theme.accent : theme.textTertiary)
                Text(short ? "Folder default" : "Always use \(name) in this folder")
                    .font(theme.font(size: 12.5))
                    .lineLimit(1)
            }
            .foregroundStyle(theme.textSecondary)
            .padding(.horizontal, theme.z(9))
            .frame(height: theme.z(28))
            .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(folderDefaultHover ? theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { folderDefaultHover = $0 }
        .help(on ? "New sessions in \(folder) and the folders inside it start on \(name). Untick to use the default model again"
              : "Start new sessions in \(folder) and the folders inside it on \(name)")
        .accessibilityLabel("Always use \(name) in this folder")
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    private var modeMenu: some View {
        ComposerChip(symbol: mode.symbolName, title: mode.label, tint: modeTint) {
            showModeMenu.toggle()
        }
        .fixedSize()
        .help("Permission mode (Shift-Tab to switch)")
        .popover(isPresented: $showModeMenu, arrowEdge: .bottom) {
            ModeMenuContent(current: mode) { newMode in
                showModeMenu = false
                mode = newMode
            }
            .ensembleTheme()
        }
    }

    /// The composer's colours per mode, so the chip reads the same here.
    private var modeTint: Color? {
        switch mode {
        case .bypass: theme.danger
        case .plan: theme.accentSecondary
        case .auto: theme.accent
        case .ask: theme.warning
        case .acceptEdits: theme.contextBlue
        }
    }

    /// Esc leaves the page.
    private var cancelShortcut: some View {
        Button("Cancel") { window.route = .session }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    // MARK: Data

    private var canSend: Bool {
        !directory.isEmpty && !creating
            && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    private var recentFolders: [String] { store.projects.map(\.directory) }

    private var worktreeReason: String? { store.worktrees.availability[directory] }

    private var showsWorktreeOption: Bool {
        guard !directory.isEmpty, let reason = worktreeReason else { return false }
        return reason != WorktreeStatusControls.notRepository
    }

    private var worktreeAvailable: Bool { worktreeReason == "" }

    private var selectedModelName: String {
        modelID.isEmpty ? "Choose model" : store.modelName(ModelRef(string: modelID))
    }

    /// What will not work when a session starts on the model shown (a model that cannot use tools).
    private var fitWarnings: [ModelFitWarning] { store.fitWarnings(forNewSessionOn: ModelRef(string: modelID)) }

    private var showsFolderDefaultOption: Bool { !directory.isEmpty && !modelID.isEmpty }

    /// The folder the "Always use" box saves its rule for: the project folder for a session copy, which is where
    /// `SessionStore.defaultModelChoice(forFolder:)` looks.
    private var ruleFolder: String { SessionWorktreePaths.projectFolder(for: directory) }

    /// True when this folder's own default is the model shown.
    private var isFolderDefault: Bool {
        guard let saved = store.folderRules.ownRule(for: ruleFolder)?.defaultModel, let shown = ModelRef(string: modelID) else {
            return false
        }
        return saved.providerID == shown.providerID && saved.id == shown.id
    }

    private func loadDefaults() {
        directory = !initialDirectory.isEmpty ? initialDirectory
            : (window.newSessionDirectory ?? store.selected?.directory ?? recentFolders.first ?? "")
        error = nil
        inWorktree = initialWorktree
        if !initialDraft.isEmpty { text = initialDraft }
        if let initialModel {
            pickModel(initialModel)
        } else {
            applyDefaultModel()
        }
        mode = store.defaultPermissionMode
        window.composerFocusToken &+= 1
    }

    /// The folder's default model, else the app's, else the first one a session can use.
    private func applyDefaultModel() {
        let choice = store.defaultModelChoice(forFolder: directory)
        modelID = shownRef(for: choice.model)?.description ?? ""
        modelReason = choice.model == nil ? nil : choice.reason
        modelPickedByHand = false
    }

    /// `wanted` as the route the composer would use (`claude-code/default` is listed as Opus). With nothing wanted, the
    /// first model in picker order that a session can use now (signed in, able to call tools, its local runtime
    /// running), else the first that is set up. The catalog keeps every Ollama and LM Studio model apart even before
    /// the engines have said who pays, so this holds before `modelBilling` arrives too.
    private func shownRef(for wanted: ModelRef?) -> ModelRef? {
        let folders = ModelCatalog.folders(store.models, billing: modelBilling)
        let usable = { (ref: ModelRef) in store.model(for: ref).map(store.isUsable) ?? false }
        let fallback = folders.lazy.flatMap(\.all).compactMap(\.primary?.ref).first(where: usable)
            ?? store.models.first(where: store.isUsable)?.ref
            ?? store.models.first(where: \.available)?.ref
        return ModelCatalog.resolvedRef(for: wanted ?? fallback, in: folders)
    }

    /// A model picked on this page (the picker, or the fit bar's "Switch to"). The folder's default no longer replaces it.
    private func pickModel(_ ref: ModelRef) {
        modelID = ref.description
        modelReason = nil
        modelPickedByHand = true
    }

    private func cycleMode() {
        let all = PermissionMode.allCases
        let index = all.firstIndex(of: mode) ?? 0
        mode = all[(index + 1) % all.count]
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if !directory.isEmpty { panel.directoryURL = URL(fileURLWithPath: directory) }
        if panel.runModal() == .OK, let url = panel.url {
            directory = url.path
        }
    }

    private func create() {
        // Dictating: the session starts once the last words are in the box.
        if dictation.isBusy {
            dictation.finish(then: create)
            return
        }
        guard canSend else { return }
        dictation.cancel()
        creating = true
        error = nil
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = ModelRef(string: modelID)
        let reason = modelReason
        let warnings = fitWarnings
        let files = attachments
        Task {
            do {
                let session = try await store.newSession(directory: directory, model: model, permissionMode: mode,
                                                         inWorktree: inWorktree && worktreeAvailable)
                // The session's model chip can say why the app chose the model, and what this page already warned
                // about is not said again above the session's message box.
                store.noteModelPick(reason, for: session.id)
                store.acknowledgeFit(warnings, in: session.id)
                text = ""
                attachments = []
                window.open(session.id, store: store)
                window.composerFocusToken &+= 1
                await store.send(message, files: files, to: session.id)
            } catch {
                self.error = "Could not start the session: \(error.localizedDescription)"
            }
            creating = false
        }
    }
}

/// Recent folders with a check on the current one, then Choose Folder: the composer's popover look.
private struct FolderMenuContent: View {
    let folders: [String]
    let current: String
    let onPick: (String) -> Void
    let onChoose: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(2)) {
            ForEach(folders, id: \.self) { folder in
                Button { onPick(folder) } label: {
                    row(symbol: "folder", title: Format.folderName(folder), detail: Format.abbreviatedPath(folder),
                        checked: folder == current)
                }
                .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7), raised: true))
            }
            if !folders.isEmpty {
                HLine()
                    .padding(.vertical, theme.z(4))
                    .padding(.horizontal, theme.z(6))
            }
            Button(action: onChoose) {
                row(symbol: "folder.badge.plus", title: "Choose folder", detail: nil, checked: false)
            }
            .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7), raised: true))
        }
        .padding(theme.z(6))
        .frame(width: theme.z(300))
        .background(theme.popover)
    }

    private func row(symbol: String, title: String, detail: String?, checked: Bool) -> some View {
        HStack(spacing: theme.z(10)) {
            Image(systemName: symbol)
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.textSecondary)
                .frame(width: theme.z(18), height: theme.z(18))
            VStack(alignment: .leading, spacing: theme.z(1)) {
                Text(title)
                    .font(theme.font(size: 13, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(theme.font(size: 11))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: theme.z(8))
            if checked {
                Image(systemName: "checkmark")
                    .font(theme.font(size: 11, weight: .semibold))
                    .foregroundStyle(theme.accent)
            }
        }
        .padding(.horizontal, theme.z(10))
        .padding(.vertical, theme.z(6))
        .contentShape(Rectangle())
    }
}
