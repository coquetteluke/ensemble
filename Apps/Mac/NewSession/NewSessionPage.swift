import SwiftUI
import AppKit
import EnsembleKit

/// New session, inside the main window: an empty page with the message box at the bottom and, under it, the folder,
/// the "work in a copy" box, the model and the permission mode. The first message creates the session and sends.
struct NewSessionPage: View {
    let store: SessionStore
    @Bindable var window: WindowState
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
    @State private var modelBilling: [String: ModelBilling]?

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
                messageBox
                optionsRow
            }
            .frame(maxWidth: theme.z(760))
            .padding(.horizontal, theme.z(24))
            .padding(.bottom, theme.z(18))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
        .background { cancelShortcut }
        .task(id: "\(directory)|\(WorkspaceTrust.shared.isTrusted(directory))") {
            guard !directory.isEmpty else { return }
            await store.checkWorktreeAvailability(directory)
        }
        .task(id: store.models.count) {
            guard !isSnapshot, let billing = store.engine as? any EngineModelBilling else { return }
            modelBilling = try? await billing.modelBilling()
        }
        .onAppear(perform: loadDefaults)
        .onChange(of: window.newSessionToken) { loadDefaults() }
    }

    // MARK: Message box

    private var messageBox: some View {
        HStack(alignment: .center, spacing: theme.z(10)) {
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
                    onCycleMode: cycleMode
                )
                .frame(height: min(max(textHeight, theme.z(22)), theme.z(220)))
                }
            }
            .frame(minHeight: theme.z(28))
            Button(action: create) {
                Image(systemName: creating ? "ellipsis" : "arrow.up")
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(canSend ? theme.onAccent : theme.textTertiary)
                    .frame(width: theme.z(28), height: theme.z(28))
                    .background(Circle().fill(canSend ? theme.accent : theme.hover))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("Start the session and send (Return)")
        }
        .padding(.leading, theme.z(16))
        .padding(.trailing, theme.z(10))
        .padding(.vertical, theme.z(10))
        .background(RoundedRectangle(cornerRadius: theme.z(16), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(16), style: .continuous).strokeBorder(theme.border))
        .shadow(color: .black.opacity(theme.isDark ? 0.25 : 0.06), radius: theme.z(10), y: theme.z(3))
    }

    // MARK: Folder, copy, model, mode

    private var optionsRow: some View {
        HStack(spacing: theme.z(2)) {
            folderMenu
            if showsWorktreeOption { worktreeBox }
            Spacer(minLength: theme.z(8))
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
        ComposerChip(symbol: nil, title: selectedModelName, tint: nil, maxTitleWidth: theme.z(200)) {
            showModelMenu.toggle()
        }
        .fixedSize()
        .help("Model: \(selectedModelName)")
        .popover(isPresented: $showModelMenu, arrowEdge: .bottom) {
            ModelPickerView(models: store.models, billing: modelBilling, current: ModelRef(string: modelID), context: nil) { ref in
                showModelMenu = false
                modelID = ref.description
            }
            .ensembleTheme()
        }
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
        Button("Cancel") { window.showNewSession = false }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    // MARK: Data

    private var canSend: Bool {
        !directory.isEmpty && !creating && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var recentFolders: [String] { store.projects.map(\.directory) }

    private var worktreeReason: String? { store.worktrees.availability[directory] }

    private var showsWorktreeOption: Bool {
        guard !directory.isEmpty, let reason = worktreeReason else { return false }
        return reason != WorktreeStatusControls.notRepository
    }

    private var worktreeAvailable: Bool { worktreeReason == "" }

    /// One entry per model, even when several engines offer it (the composer's grouping).
    private var modelOptions: [ModelInfo] {
        let choices = ModelCatalog.folders(store.models, billing: nil).flatMap(\.all)
        guard !choices.isEmpty else { return store.models }
        var seen: Set<String> = []
        var out: [ModelInfo] = []
        for choice in choices {
            guard let route = choice.primary, seen.insert(route.ref.description).inserted else { continue }
            out.append(ModelInfo(ref: route.ref, name: choice.name, providerName: route.providerName,
                                 contextLimit: choice.contextLimit, available: route.available))
        }
        return out
    }

    private var selectedModelName: String {
        modelOptions.first { $0.ref.description == modelID }?.name ?? "Choose model"
    }

    private func loadDefaults() {
        directory = window.newSessionDirectory ?? store.selected?.directory ?? recentFolders.first ?? ""
        error = nil
        inWorktree = false
        let options = modelOptions
        if let def = store.defaultModel,
           let choice = ModelCatalog.folders(store.models, billing: nil).flatMap(\.all).first(where: { $0.contains(def) }),
           let route = choice.primary {
            modelID = route.ref.description
        } else {
            modelID = (options.first(where: \.available) ?? options.first)?.ref.description ?? ""
        }
        mode = store.defaultPermissionMode
        window.composerFocusToken &+= 1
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
        guard canSend else { return }
        creating = true
        error = nil
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = ModelRef(string: modelID)
        Task {
            do {
                let session = try await store.newSession(directory: directory, model: model, permissionMode: mode,
                                                         inWorktree: inWorktree && worktreeAvailable)
                text = ""
                window.showNewSession = false
                window.route = .session
                window.registerTab(.session(session.id))
                window.composerFocusToken &+= 1
                await store.send(message, to: session.id)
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
                .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7)))
            }
            if !folders.isEmpty {
                HLine()
                    .padding(.vertical, theme.z(4))
                    .padding(.horizontal, theme.z(6))
            }
            Button(action: onChoose) {
                row(symbol: "folder.badge.plus", title: "Choose folder", detail: nil, checked: false)
            }
            .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7)))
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
