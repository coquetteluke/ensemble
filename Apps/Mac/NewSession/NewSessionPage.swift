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
        .onAppear(perform: loadDefaults)
        .onChange(of: window.newSessionToken) { loadDefaults() }
    }

    // MARK: Message box

    private var messageBox: some View {
        HStack(alignment: .bottom, spacing: theme.z(10)) {
            ZStack(alignment: .topLeading) {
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
        .padding(.horizontal, theme.z(16))
        .padding(.vertical, theme.z(12))
        .background(RoundedRectangle(cornerRadius: theme.z(16), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(16), style: .continuous).strokeBorder(theme.border))
        .shadow(color: .black.opacity(theme.isDark ? 0.25 : 0.06), radius: theme.z(10), y: theme.z(3))
    }

    // MARK: Folder, copy, model, mode

    private var optionsRow: some View {
        HStack(spacing: theme.z(14)) {
            folderMenu
            if showsWorktreeOption { worktreeBox }
            Spacer(minLength: theme.z(8))
            modelMenu
            modeMenu
        }
        .padding(.horizontal, theme.z(6))
    }

    private var folderMenu: some View {
        Menu {
            ForEach(recentFolders.prefix(12), id: \.self) { folder in
                Button {
                    directory = folder
                } label: {
                    if folder == directory {
                        Label(Format.folderName(folder), systemImage: "checkmark")
                    } else {
                        Text(Format.folderName(folder))
                    }
                }
                .help(Format.abbreviatedPath(folder))
            }
            if !recentFolders.isEmpty { Divider() }
            Button("Choose Folder...", action: chooseFolder)
        } label: {
            optionLabel(symbol: "folder", title: directory.isEmpty ? "Choose folder" : Format.folderName(directory), chevron: true)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(directory.isEmpty ? "Folder the session works in" : Format.abbreviatedPath(directory))
    }

    private var worktreeBox: some View {
        Button {
            if worktreeAvailable { inWorktree.toggle() }
        } label: {
            HStack(spacing: theme.z(6)) {
                Image(systemName: inWorktree && worktreeAvailable ? "checkmark.square.fill" : "square")
                    .font(theme.font(size: 13))
                Text("Worktree")
                    .font(theme.font(size: 13))
            }
            .foregroundStyle(worktreeAvailable ? theme.textSecondary : theme.textTertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(worktreeAvailable ? "Work in a copy: the session gets its own checkout on a new branch, in .ensemble/worktrees inside this folder"
              : (worktreeReason ?? "Checking the folder"))
    }

    private var modelMenu: some View {
        Menu {
            ForEach(providerGroups, id: \.name) { group in
                Section(group.name) {
                    ForEach(group.models) { option in
                        Button {
                            modelID = option.ref.description
                        } label: {
                            if option.ref.description == modelID {
                                Label(option.name, systemImage: "checkmark")
                            } else {
                                Text(option.name)
                            }
                        }
                        .disabled(!option.available)
                    }
                }
            }
        } label: {
            optionLabel(symbol: nil, title: selectedModelName, chevron: true, primary: true)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Model")
    }

    private var modeMenu: some View {
        Menu {
            ForEach(PermissionMode.allCases, id: \.self) { option in
                Button {
                    mode = option
                } label: {
                    if option == mode {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            optionLabel(symbol: mode.symbolName, title: mode.label, chevron: true, tint: mode == .bypass ? theme.danger : nil)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Permissions (Shift-Tab cycles)")
    }

    private func optionLabel(symbol: String?, title: String, chevron: Bool, primary: Bool = false, tint: Color? = nil) -> some View {
        HStack(spacing: theme.z(5)) {
            if let symbol {
                Image(systemName: symbol).font(theme.font(size: 12))
            }
            Text(title)
                .font(theme.font(size: 13))
                .lineLimit(1)
            if chevron {
                Image(systemName: "chevron.down").font(theme.font(size: 9, weight: .semibold))
                    .foregroundStyle(theme.textTertiary)
            }
        }
        .foregroundStyle(tint ?? (primary ? theme.textPrimary : theme.textSecondary))
        .padding(.vertical, theme.z(3))
        .contentShape(Rectangle())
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

    private var providerGroups: [(name: String, models: [ModelInfo])] {
        var order: [String] = []
        var byName: [String: [ModelInfo]] = [:]
        for option in modelOptions {
            if byName[option.providerName] == nil { order.append(option.providerName) }
            byName[option.providerName, default: []].append(option)
        }
        return order.map { ($0, byName[$0] ?? []) }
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
