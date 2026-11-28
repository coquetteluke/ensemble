import SwiftUI
import EnsembleKit

/// Promotes an active solo chat into a multi-agent room in the same folder with a compact context handoff.
struct PromoteToRoomSheet: View {
    let store: SessionStore
    let session: SessionModel
    let rooms: RoomsController
    @Binding var isCreating: Bool
    var onPromoted: (UUID) -> Void
    /// Shown as a page in the window: Cancel and starting the room call this instead of closing a sheet.
    var onClose: (() -> Void)?
    /// False on the page, whose own title row names it.
    var showsTitle = true

    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var mode: RoomMode = .team
    @State private var selectedIDs: [String] = []
    @State private var modelQuery = ""
    @State private var selectionNote: String?
    @State private var starterPrompt = ""
    @State private var error: String?

    init(
        store: SessionStore,
        session: SessionModel,
        rooms: RoomsController,
        isCreating: Binding<Bool>,
        onPromoted: @escaping (UUID) -> Void,
        onClose: (() -> Void)? = nil,
        showsTitle: Bool = true
    ) {
        self.store = store
        self.session = session
        self.rooms = rooms
        self._isCreating = isCreating
        self.onPromoted = onPromoted
        self.onClose = onClose
        self.showsTitle = showsTitle
        let rawTitle = session.info.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderTitle = Format.folderName(store.projectFolder(for: session))
        self._title = State(initialValue: rawTitle.isEmpty || rawTitle == "New session" ? folderTitle : rawTitle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(16)) {
            header
            titleAndFolder
            leadSummary
            modeSection
            additionalAgentsSection
            starterSection

            if let error {
                Text(error)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.danger)
            }

            footer
        }
        .padding(theme.z(22))
        // Up to its own width, narrower when the centre column is (a large zoom, a wide sidebar).
        .frame(idealWidth: theme.z(560), maxWidth: theme.z(560))
        .background(theme.background)
        .onAppear(perform: selectDefaultModel)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: theme.z(4)) {
            if showsTitle {
                Text("Add agents to a room")
                    .font(theme.font(size: 15, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
            }
            Text("Folder: \(Format.abbreviatedPath(store.projectFolder(for: session)))")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            if worksInCopy {
                Label("This chat works in its own copy. The room works in the project folder, without the copy's changes.",
                      systemImage: "exclamationmark.triangle")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The chat runs in its own worktree copy, so its edits are not in the folder the room is made in.
    private var worksInCopy: Bool {
        let folder = store.projectFolder(for: session)
        return !session.directory.isEmpty && (session.directory as NSString).standardizingPath != (folder as NSString).standardizingPath
    }

    private var titleAndFolder: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            sectionLabel("Room title")
            InputField("Room title", text: $title, height: 30)
        }
    }

    private var leadSummary: some View {
        HStack(spacing: theme.z(8)) {
            Image(systemName: "person.badge.shield.checkmark")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.accent)
            Text("Lead participant:")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
            Text(store.modelName(session.info.model))
                .font(theme.font(size: 12, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
            Spacer(minLength: 0)
            Text(hasConversationMessages ? "Up to 12,000 chars of chat handed off" : "Starts a fresh room in this folder")
                .font(theme.font(size: 11))
                .foregroundStyle(theme.textTertiary)
        }
        .padding(.horizontal, theme.z(10))
        .padding(.vertical, theme.z(8))
        .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).strokeBorder(theme.border))
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: theme.z(8)) {
            sectionLabel("Room mode")
            HStack(spacing: theme.z(8)) {
                ForEach([RoomMode.team, .debate, .roundTable], id: \.self) { candidate in
                    let selected = mode == candidate
                    Button {
                        mode = candidate
                    } label: {
                        HStack(spacing: theme.z(6)) {
                            Image(systemName: candidate.symbolName)
                                .font(theme.font(size: 11))
                            Text(candidate.label)
                                .font(theme.font(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(selected ? theme.onAccent : theme.textPrimary)
                        .padding(.horizontal, theme.z(10))
                        .frame(height: theme.z(28))
                        .background(
                            RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                                .fill(selected ? theme.accent : theme.elevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                                .strokeBorder(selected ? theme.accent : theme.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            Text(mode.explanation)
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var additionalAgentsSection: some View {
        let options = availableOptions
        let visibleOptions = filteredOptions(in: options)
        return VStack(alignment: .leading, spacing: theme.z(8)) {
            HStack {
                sectionLabel("Add 1 to 3 models")
                Spacer()
                Text("\(selectedIDs.count) of 3 selected")
                    .font(theme.font(size: 11))
                    .foregroundStyle(theme.textTertiary)
            }

            if options.count > 6 {
                InputField("Filter models", text: $modelQuery, icon: "magnifyingglass", height: 26)
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: theme.z(4)) {
                    if visibleOptions.isEmpty {
                        // The list leaves out this chat's own model and models that cannot call tools.
                        Text(options.isEmpty ? "No other model here can work as an agent" : "No matching models")
                            .font(theme.font(size: 12))
                            .foregroundStyle(theme.textTertiary)
                            .padding(.horizontal, theme.z(8))
                            .padding(.vertical, theme.z(8))
                    } else {
                        ForEach(visibleOptions) { option in
                            let checked = selectedIDs.contains(option.id)
                            Button {
                                toggle(option.id)
                            } label: {
                                HStack(spacing: theme.z(8)) {
                                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                        .font(theme.font(size: 13))
                                        .foregroundStyle(checked ? theme.accent : theme.textTertiary)
                                    Text(option.name)
                                        .font(theme.font(size: 12.5, weight: .medium))
                                        .foregroundStyle(theme.textPrimary)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(option.makerName)
                                        .font(theme.font(size: 11))
                                        .foregroundStyle(theme.textTertiary)
                                        .padding(.horizontal, theme.z(6))
                                        .padding(.vertical, theme.z(2))
                                        .background(Capsule().fill(theme.codeBackground))
                                }
                                .padding(.horizontal, theme.z(8))
                                .padding(.vertical, theme.z(6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowButtonStyle(selected: checked, cornerRadius: theme.z(6), raised: true))
                        }
                    }
                }
            }
            .frame(maxHeight: theme.z(160))
            .padding(theme.z(6))
            .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.elevated))
            .overlay(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).strokeBorder(theme.border))

            if let selectionNote {
                Text(selectionNote)
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textSecondary)
            }
        }
    }

    private var starterSection: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            sectionLabel("Opening instruction (optional)")
            // Left blank with no chat to continue, or in a debate, the room waits for its first message (`promoteSessionToRoom`).
            RoomTextEditor(
                placeholder: mode == .debate
                    ? "The question to debate, or leave blank and ask it in the room"
                    : hasConversationMessages
                        ? "Leave blank to continue straight from the handed-off solo chat"
                        : "Describe what the room should work on, or leave blank and tell it in the room",
                text: $starterPrompt,
                minHeight: 54,
                maxHeight: 96
            )
        }
    }

    private var footer: some View {
        HStack(spacing: theme.z(8)) {
            Spacer()
            Button("Cancel") { close() }
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                .disabled(isCreating)

            Button(isCreating ? "Starting..." : "Start") {
                startRoom()
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(selectedIDs.isEmpty || isCreating)
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(theme.font(size: 12, weight: .medium))
            .foregroundStyle(theme.textSecondary)
    }

    private var hasConversationMessages: Bool {
        session.items.contains { item in
            switch item {
            case .user, .agentText: true
            default: false
            }
        }
    }

    private var availableOptions: [SecondOpinionModelOption] {
        SecondOpinionModels.options(from: store.models, current: session.info.model)
    }

    private func filteredOptions(in options: [SecondOpinionModelOption]) -> [SecondOpinionModelOption] {
        let query = modelQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return options }
        return options.filter { option in
            option.name.localizedCaseInsensitiveContains(query)
                || option.makerName.localizedCaseInsensitiveContains(query)
                || option.providerName.localizedCaseInsensitiveContains(query)
        }
    }

    private func selectDefaultModel() {
        guard selectedIDs.isEmpty, let first = availableOptions.first else { return }
        selectedIDs = [first.id]
    }

    private func toggle(_ id: String) {
        if let index = selectedIDs.firstIndex(of: id) {
            if selectedIDs.count > 1 {
                selectedIDs.remove(at: index)
                selectionNote = nil
            } else {
                selectionNote = "Keep at least one model selected."
            }
        } else if selectedIDs.count < 3 {
            selectedIDs.append(id)
            selectionNote = nil
        }
    }

    /// Closes the sheet, or the page it is shown on.
    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private func startRoom() {
        let pickedModels = selectedIDs.compactMap { id in
            store.models.first { $0.available && $0.ref.description == id }
        }
        guard !pickedModels.isEmpty else {
            error = "Choose at least one available model."
            return
        }
        isCreating = true
        error = nil
        Task { @MainActor in
            defer { isCreating = false }
            do {
                let engine = try await rooms.promoteSessionToRoom(
                    session: session,
                    store: store,
                    title: title,
                    additionalModels: pickedModels,
                    mode: mode,
                    starterPrompt: starterPrompt
                )
                close()
                onPromoted(engine.state.id)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
