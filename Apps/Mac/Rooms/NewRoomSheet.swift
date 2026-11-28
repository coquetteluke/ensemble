import SwiftUI
import AppKit
import EnsembleKit

/// What the new room sheet edits.
struct NewRoomDraft {
    struct Agent: Identifiable, Equatable {
        var id = UUID()
        var name: String
        var modelID: String
        var role: String = ""
        var colorHex: String
        var cap: String = ""
    }

    /// Who leads: an agent, or the user.
    enum Lead: Hashable {
        case user
        case agent(UUID)
    }

    var title = ""
    var directory = ""
    var mode: RoomMode = .team
    var agents: [Agent] = []
    var lead: Lead = .user
    var permissionMode: PermissionMode = .auto
    var debateRounds = 3
    var blindDebate = false

    static let maxAgents = 6
    static let minAgents = 2

    /// Agents the mode uses (Solo uses the first one).
    var activeAgents: [Agent] { mode == .solo ? Array(agents.prefix(1)) : agents }

    var problems: [String] {
        var out: [String] = []
        if title.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Give the room a title.") }
        if directory.isEmpty { out.append("Choose a project folder.") }
        let list = activeAgents
        if mode != .solo && list.count < Self.minAgents { out.append("Add at least two agents.") }
        let names = list.map { $0.name.trimmingCharacters(in: .whitespaces).lowercased() }
        if names.contains(where: \.isEmpty) { out.append("Every agent needs a name.") }
        if Set(names).count != names.count { out.append("Agent names must be different.") }
        if names.contains(where: Self.readsAsEveryone) {
            out.append("Agent names cannot start with the words All, Everyone, Everybody, Team or Room.")
        }
        if list.contains(where: { ModelRef(string: $0.modelID) == nil }) { out.append("Pick a model for every agent.") }
        if list.contains(where: { !$0.cap.trimmingCharacters(in: .whitespaces).isEmpty && Self.parseCap($0.cap) == nil }) {
            out.append("Spending caps must be amounts in dollars.")
        }
        return out
    }

    static func parseCap(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "")
        // "inf" parses too, and a room with an endless cap cannot be saved (JSON has no infinity).
        guard let value = Double(cleaned), value > 0, value.isFinite else { return nil }
        return value
    }

    /// Words that, after an @, the room reads as every agent (`RoomReplyParser`): an agent whose name starts with one
    /// of them could never be messaged on its own.
    static let everyoneWords = ["everyone", "everybody", "all", "team", "room"]

    /// True when `@name` would reach every agent: the name starts with one of `everyoneWords` as a whole word.
    static func readsAsEveryone(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespaces).lowercased()
        return everyoneWords.contains { word in
            guard lower.hasPrefix(word) else { return false }
            guard let next = lower.dropFirst(word.count).first else { return true }
            return !(next.isLetter || next.isNumber)
        }
    }

    func spec() -> RoomSpec {
        let list = activeAgents
        let agents = list.map { a in
            AgentSpec(id: a.id, name: a.name.trimmingCharacters(in: .whitespaces),
                      model: ModelRef(string: a.modelID) ?? ModelRef(providerID: "", id: a.modelID),
                      role: a.role.trimmingCharacters(in: .whitespacesAndNewlines), colorHex: a.colorHex,
                      spendingCapUSD: Self.parseCap(a.cap))
        }
        var leadID: UUID?
        if case .agent(let id) = lead, list.contains(where: { $0.id == id }) { leadID = id }
        if mode == .solo { leadID = agents.first?.id }
        return RoomSpec(title: title.trimmingCharacters(in: .whitespaces), directory: directory, agents: agents, mode: mode,
                        leadAgentID: leadID, permissionMode: permissionMode, debateRounds: debateRounds,
                        blindDebate: mode == .debate ? blindDebate : false)
    }

    /// True when the user should lead (Team and Round table fall back to the first agent otherwise).
    var userLeads: Bool { lead == .user && mode != .solo }

    /// A short name from a model name: "Opus" for "Claude Opus 5.5", "GPT" for "GPT-5.5".
    static func defaultName(for model: ModelInfo?, taken: [String]) -> String {
        var base = "Agent"
        if let model {
            let words = model.name.split(separator: " ").map(String.init).filter { $0 != "Claude" }
            if let first = words.first {
                base = first.split(separator: "-").first.map(String.init) ?? first
            }
        }
        var name = base
        var n = 2
        while taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            name = "\(base) \(n)"
            n += 1
        }
        return name
    }
}

/// New room: title, folder, mode, agents (name, model, role, colour, cap), lead, permissions, debate rounds.
struct NewRoomSheet: View {
    let controller: RoomsController
    /// Folders to offer as quick picks.
    var recentFolders: [String] = []
    var onCreated: (UUID) -> Void = { _ in }
    /// Shown as a page in the window: Cancel and creating the room call this instead of closing a sheet.
    var onClose: (() -> Void)?
    /// False on the page, whose own title row names it.
    var showsTitle = true
    /// The page's own "room is being made" flag (`CenterPages.creatingRoom`), so its Back and Escape wait for it too.
    var isCreating: Binding<Bool>?

    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isSnapshot) private var isSnapshot

    @State private var draft: NewRoomDraft
    @State private var creating = false
    @State private var error: String?
    @State private var triedCreate = false
    @State private var selectedTemplate: RoomTemplate?
    /// Who pays for each model and what the priced ones cost, for the cost line. Empty until the engine answers.
    @State private var billing: [String: ModelBilling]
    @State private var prices: [String: ModelTokenPrice]
    private let prefilled: Bool
    /// Snapshots pass `billing` and `prices`; the app asks the engine.
    private let costsGiven: Bool

    init(controller: RoomsController, recentFolders: [String] = [], draft: NewRoomDraft? = nil,
         billing: [String: ModelBilling]? = nil, prices: [String: ModelTokenPrice]? = nil,
         onCreated: @escaping (UUID) -> Void = { _ in }, onClose: (() -> Void)? = nil, showsTitle: Bool = true,
         isCreating: Binding<Bool>? = nil) {
        self.controller = controller
        self.recentFolders = recentFolders
        self.onCreated = onCreated
        self.onClose = onClose
        self.showsTitle = showsTitle
        self.isCreating = isCreating
        self._draft = State(initialValue: draft ?? NewRoomDraft())
        self._billing = State(initialValue: billing ?? [:])
        self._prices = State(initialValue: prices ?? [:])
        self.prefilled = draft != nil
        self.costsGiven = billing != nil || prices != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(0)) {
            if showsTitle {
                HStack(alignment: .firstTextBaseline) {
                    Text("New room")
                        .font(theme.font(size: 15, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text("Multi-agent workspace")
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                }
                .padding(.bottom, theme.z(14))
            }

            VStack(alignment: .leading, spacing: theme.z(16)) {
                templateStrip
                titleAndFolder
                modePicker
                agentList
                options
            }

            if let message = error ?? (triedCreate ? draft.problems.first : nil) {
                Text(message)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.danger)
                    .padding(.top, theme.z(12))
            }

            HStack(spacing: theme.z(10)) {
                RoomCostLine(summary: costSummary)
                Spacer(minLength: 0)
                Button("Cancel") { close() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(creating)
                Button(creating ? "Creating..." : "Create room", action: create)
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(creating)
            }
            .padding(.top, theme.z(18))
        }
        .padding(theme.z(22))
        // Up to its own width, narrower when the centre column is (a large zoom, a wide sidebar).
        .frame(idealWidth: theme.z(680), maxWidth: theme.z(680))
        .background(theme.background)
        .onAppear(perform: fillDefaults)
        // File > New Compete Room (or a folder's New room) while this page is already open.
        .onChange(of: controller.newRoomTemplate) { _, template in
            guard let template else { return }
            controller.newRoomTemplate = nil
            apply(template)
        }
        .onChange(of: controller.newRoomDirectory) { _, directory in
            if let directory { draft.directory = directory }
        }
        .task(id: draft.directory) {
            guard !isSnapshot else { return }
            await controller.loadModels(directory: draft.directory.isEmpty ? nil : draft.directory)
            fixModels()
        }
        .task {
            guard !isSnapshot, !costsGiven else { return }
            await loadCosts()
        }
    }

    // MARK: Sections

    private var templateStrip: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            label("Templates")
            HStack(spacing: theme.z(6)) {
                ForEach(RoomTemplate.allCases) { template in
                    let active = selectedTemplate == template
                    Button { apply(template) } label: {
                        HStack(spacing: theme.z(5)) {
                            Image(systemName: template.symbol)
                                .font(theme.font(size: 11, weight: .medium))
                                .foregroundStyle(active ? theme.accent : theme.textSecondary)
                            Text(template.title)
                                .font(theme.font(size: 12, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? theme.textPrimary : theme.textSecondary)
                        }
                        .padding(.horizontal, theme.z(10))
                        .frame(height: theme.z(26))
                        .background(
                            RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                                .fill(active ? theme.accent.opacity(0.14) : theme.elevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                                .strokeBorder(active ? theme.accent.opacity(0.65) : theme.border, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var titleAndFolder: some View {
        HStack(alignment: .top, spacing: theme.z(14)) {
            VStack(alignment: .leading, spacing: theme.z(8)) {
                label("Title")
                InputField("Room title", text: $draft.title, height: 30)
            }
            .frame(width: theme.z(220))

            VStack(alignment: .leading, spacing: theme.z(8)) {
                label("Project folder")
                HStack(spacing: theme.z(8)) {
                    HStack(spacing: theme.z(8)) {
                        Image(systemName: "folder")
                            .foregroundStyle(theme.textSecondary)
                        Text(draft.directory.isEmpty ? "Choose a project folder" : Format.abbreviatedPath(draft.directory))
                            .foregroundStyle(draft.directory.isEmpty ? theme.textTertiary : theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer(minLength: 0)
                    }
                    .font(theme.font(size: 13))
                    .padding(.horizontal, theme.z(10))
                    .frame(height: theme.z(30))
                    .background(RoundedRectangle(cornerRadius: theme.z(7)).fill(theme.elevated))
                    .overlay(RoundedRectangle(cornerRadius: theme.z(7)).strokeBorder(theme.border))
                    Button("Choose...", action: chooseFolder)
                        .buttonStyle(SecondaryButtonStyle())
                }
                let quick = folders.filter { $0 != draft.directory }.prefix(4)
                if !quick.isEmpty {
                    HStack(spacing: theme.z(6)) {
                        ForEach(Array(quick), id: \.self) { folder in
                            Button(Format.folderName(folder)) { draft.directory = folder }
                                .buttonStyle(.plain)
                                .font(theme.font(size: 12))
                                .foregroundStyle(theme.textSecondary)
                                .padding(.horizontal, theme.z(8))
                                .frame(height: theme.z(22))
                                .background(RoundedRectangle(cornerRadius: theme.z(6)).fill(theme.hover))
                                .help(folder)
                        }
                    }
                }
            }
        }
    }

    private var modePicker: some View {
        let topRow = Array(RoomMode.sheetOrder.prefix(3))
        let bottomRow = Array(RoomMode.sheetOrder.dropFirst(3))
        return VStack(alignment: .leading, spacing: theme.z(8)) {
            label("Mode")
            VStack(spacing: theme.z(8)) {
                HStack(spacing: theme.z(8)) {
                    ForEach(topRow, id: \.self) { mode in
                        ModeCard(mode: mode, selected: draft.mode == mode) { select(mode) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if !bottomRow.isEmpty {
                    HStack(spacing: theme.z(8)) {
                        ForEach(bottomRow, id: \.self) { mode in
                            ModeCard(mode: mode, selected: draft.mode == mode) { select(mode) }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var agentList: some View {
        VStack(alignment: .leading, spacing: theme.z(8)) {
            HStack {
                label(draft.mode == .solo ? "Agent" : "Agents")
                if draft.mode != .solo {
                    Text("\(draft.agents.count) of \(NewRoomDraft.maxAgents)")
                        .font(theme.font(size: 11.5).monospacedDigit())
                        .foregroundStyle(theme.textTertiary)
                }
                Spacer()
                if draft.mode != .solo {
                    Button {
                        addAgent()
                    } label: {
                        Label("Add agent", systemImage: "plus")
                            .font(theme.font(size: 12, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(draft.agents.count >= NewRoomDraft.maxAgents)
                }
            }
            HStack(spacing: theme.z(8)) {
                columnLabel("").frame(width: theme.z(22))
                columnLabel("Name").frame(width: theme.z(94), alignment: .leading)
                columnLabel("Model").frame(width: theme.z(150), alignment: .leading)
                columnLabel("Role").frame(maxWidth: .infinity, alignment: .leading)
                columnLabel("Spending cap").frame(width: theme.z(86), alignment: .leading)
                Color.clear.frame(width: theme.z(20), height: theme.z(1))
            }
            VStack(spacing: theme.z(6)) {
                ForEach($draft.agents) { $agent in
                    if draft.mode != .solo || agent.id == draft.agents.first?.id {
                        AgentDraftRow(agent: $agent, models: models, usedColors: draft.agents.map(\.colorHex),
                                      canRemove: draft.agents.count > NewRoomDraft.minAgents && draft.mode != .solo) {
                            remove(agent.id)
                        }
                    }
                }
            }
        }
    }

    private var options: some View {
        let usesJudge = draft.mode == .debate || draft.mode == .compete
        return HStack(alignment: .top, spacing: theme.z(20)) {
            if draft.mode != .solo {
                VStack(alignment: .leading, spacing: theme.z(8)) {
                    label(usesJudge ? "Judge" : "Lead")
                    ChoiceChip(title: leadTitle, dotHex: leadDot, options: leadOptions, selection: draft.lead) { draft.lead = $0 }
                }
            }
            VStack(alignment: .leading, spacing: theme.z(8)) {
                label("Permissions")
                ChoiceChip(title: draft.permissionMode.label, symbol: draft.permissionMode.symbolName,
                           tint: draft.permissionMode.isDangerous ? theme.danger : nil,
                           // Rooms do not offer Plan mode: room agents plan on the board instead.
                           options: PermissionMode.allCases.filter { $0 != .plan }.map { ($0, $0.label, $0.summary, nil, true) },
                           selection: draft.permissionMode) { draft.permissionMode = $0 }
                Text(draft.permissionMode.summary)
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(draft.permissionMode.isDangerous ? theme.danger : theme.textTertiary)
            }
            if draft.mode == .debate {
                VStack(alignment: .leading, spacing: theme.z(8)) {
                    label("Rounds")
                    RoundStepper(value: $draft.debateRounds, range: 1...6)
                }
                VStack(alignment: .leading, spacing: theme.z(8)) {
                    label("Blind judging")
                    Button {
                        draft.blindDebate.toggle()
                    } label: {
                        HStack(spacing: theme.z(6)) {
                            Image(systemName: draft.blindDebate ? "eye.slash.fill" : "eye")
                                .font(theme.font(size: 11.5))
                                .foregroundStyle(draft.blindDebate ? theme.accent : theme.textSecondary)
                            Text(draft.blindDebate ? "Hidden until verdict" : "Show models")
                                .font(theme.font(size: 12.5))
                                .foregroundStyle(draft.blindDebate ? theme.textPrimary : theme.textSecondary)
                        }
                        .padding(.horizontal, theme.z(10))
                        .frame(height: theme.z(28))
                        .background(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                            .fill(draft.blindDebate ? theme.accent.opacity(0.14) : theme.elevated))
                        .overlay(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                            .strokeBorder(draft.blindDebate ? theme.accent.opacity(0.6) : theme.border, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Anonymize agents as Response A, B, C so arguments are judged without model bias")
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Lead

    private var leadOptions: [(value: NewRoomDraft.Lead, title: String, detail: String?, dotHex: String?, enabled: Bool)] {
        let usesJudge = draft.mode == .debate || draft.mode == .compete
        var out: [(NewRoomDraft.Lead, String, String?, String?, Bool)] = draft.agents.map { agent in
            (.agent(agent.id), agent.name.isEmpty ? "Unnamed agent" : agent.name, nil, agent.colorHex, true)
        }
        out.append((.user, usesJudge ? "You judge" : "You lead", nil, nil, true))
        return out
    }

    private var leadTitle: String {
        let usesJudge = draft.mode == .debate || draft.mode == .compete
        switch draft.lead {
        case .user: return usesJudge ? "You judge" : "You lead"
        case .agent(let id): return draft.agents.first { $0.id == id }?.name ?? (usesJudge ? "You judge" : "You lead")
        }
    }

    private var leadDot: String? {
        if case .agent(let id) = draft.lead { return draft.agents.first { $0.id == id }?.colorHex }
        return nil
    }

    // MARK: Helpers

    private var models: [ModelInfo] {
        controller.models(for: draft.directory.isEmpty ? nil : draft.directory)
    }

    /// The models agents get by default: available, and not known to lack tool calling.
    private var agentModels: [ModelInfo] {
        models.filter { $0.available && Self.canWorkAsAgent($0) }
    }

    /// False when the engine says the model cannot call tools: a room agent works through tool calls, so its first
    /// turn would fail (`ModelFit`, as a room member).
    static func canWorkAsAgent(_ model: ModelInfo) -> Bool {
        !ModelFit.problems(for: model, sending: ModelFitRequest(use: .roomMember)).contains(.noTools)
    }

    private var folders: [String] {
        var seen = Set<String>()
        return (recentFolders + controller.rooms.map(\.spec.directory)).filter { seen.insert($0).inserted }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(theme.font(size: 12, weight: .medium))
            .foregroundStyle(theme.textSecondary)
    }

    private func columnLabel(_ text: String) -> some View {
        Text(text)
            .font(theme.font(size: 11))
            .foregroundStyle(theme.textTertiary)
    }

    /// What the picked models cost, as far as the engine says: dollars only for API-key models with a price, the plan
    /// or this Mac where that is who runs them, and nothing for a model whose billing or price is not known.
    private var costSummary: RoomCostEstimate.Summary {
        RoomCostEstimate.summary(mode: draft.mode, debateRounds: draft.debateRounds,
                                 models: draft.activeAgents.map { ModelRef(string: $0.modelID) }, billing: billing, prices: prices)
    }

    /// Asks the engine who pays for each model and what the priced ones cost. A failed answer leaves the line empty.
    private func loadCosts() async {
        if let source = controller.baseAPI as? any EngineModelBilling, let map = try? await source.modelBilling() {
            billing = map
        }
        if let source = controller.baseAPI as? any EngineSafetyCheckSupport, let list = try? await source.safetyCheckModels() {
            prices = RoomCostEstimate.prices(from: list)
        }
    }

    private func fillDefaults() {
        guard !prefilled, draft.agents.isEmpty else { return }
        draft.directory = controller.newRoomDirectory ?? folders.first ?? ""
        if let template = controller.newRoomTemplate {
            controller.newRoomTemplate = nil
            apply(template)
            return
        }
        let available = agentModels
        for i in 0..<2 {
            let model = available.isEmpty ? nil : available[min(i, available.count - 1)]
            draft.agents.append(newAgent(model: model))
        }
        if let first = draft.agents.first { draft.lead = .agent(first.id) }
    }

    private func apply(_ template: RoomTemplate) {
        selectedTemplate = template
        draft.mode = template.mode
        draft.blindDebate = template.blindDebate
        draft.debateRounds = template.debateRounds
        if draft.title.trimmingCharacters(in: .whitespaces).isEmpty || RoomTemplate.allCases.contains(where: { $0.title == draft.title }) {
            draft.title = template.title
        }
        let available = agentModels
        var usedColors: [String] = []
        draft.agents = template.agentRoles.enumerated().map { idx, spec in
            let model = available.isEmpty ? nil : available[idx % available.count]
            let hex = RoomPalette.next(after: usedColors)
            usedColors.append(hex)
            return NewRoomDraft.Agent(
                name: spec.name,
                modelID: model?.ref.description ?? "",
                role: spec.role,
                colorHex: hex
            )
        }
        if template.mode == .debate || template.mode == .compete {
            draft.lead = .user
        } else if let first = draft.agents.first {
            draft.lead = .agent(first.id)
        }
    }

    private func newAgent(model: ModelInfo?) -> NewRoomDraft.Agent {
        NewRoomDraft.Agent(name: NewRoomDraft.defaultName(for: model, taken: draft.agents.map(\.name)),
                           modelID: model?.ref.description ?? "",
                           colorHex: RoomPalette.next(after: draft.agents.map(\.colorHex)))
    }

    /// Gives agents without a usable model the first available one (after the folder's models load).
    private func fixModels() {
        let available = agentModels
        guard !available.isEmpty else { return }
        for i in draft.agents.indices where !available.contains(where: { $0.ref.description == draft.agents[i].modelID }) {
            let model = available[min(i, available.count - 1)]
            let taken = draft.agents.enumerated().filter { $0.offset != i }.map(\.element.name)
            let wasDefault = draft.agents[i].name.isEmpty || draft.agents[i].name.hasPrefix("Agent")
            draft.agents[i].modelID = model.ref.description
            if wasDefault { draft.agents[i].name = NewRoomDraft.defaultName(for: model, taken: taken) }
        }
    }

    private func addAgent() {
        guard draft.agents.count < NewRoomDraft.maxAgents else { return }
        let available = agentModels
        let model = available.isEmpty ? nil : available[draft.agents.count % available.count]
        draft.agents.append(newAgent(model: model))
    }

    private func remove(_ id: UUID) {
        draft.agents.removeAll { $0.id == id }
        if draft.lead == .agent(id) { draft.lead = draft.agents.first.map { .agent($0.id) } ?? .user }
    }

    private func select(_ mode: RoomMode) {
        let old = draft.mode
        draft.mode = mode
        if mode == .debate && old != .debate { draft.lead = .user }
        if old == .debate && mode != .debate, draft.lead == .user, let first = draft.agents.first { draft.lead = .agent(first.id) }
        if mode != .solo && draft.agents.count < NewRoomDraft.minAgents { addAgent() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if !draft.directory.isEmpty { panel.directoryURL = URL(fileURLWithPath: draft.directory) }
        if panel.runModal() == .OK, let url = panel.url {
            draft.directory = url.path
            if draft.title.isEmpty { draft.title = url.lastPathComponent }
        }
    }

    /// Closes the sheet, or the page it is shown on.
    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private func create() {
        triedCreate = true
        error = nil
        guard draft.problems.isEmpty, !creating else { return }
        creating = true
        isCreating?.wrappedValue = true
        let spec = draft.spec()
        let userLeads = draft.userLeads
        Task {
            do {
                try await controller.create(spec: spec, userLeads: userLeads)
                onCreated(spec.id)
                close()
            } catch {
                self.error = "Could not create the room: \(error.localizedDescription)"
            }
            creating = false
            isCreating?.wrappedValue = false
        }
    }
}

/// One of the four mode choices.
private struct ModeCard: View {
    let mode: RoomMode
    let selected: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: theme.z(10)) {
                Image(systemName: mode.symbolName)
                    .font(theme.font(size: 14))
                    .foregroundStyle(selected ? theme.accent : theme.textSecondary)
                    .frame(width: theme.z(20), height: theme.z(18))
                VStack(alignment: .leading, spacing: theme.z(3)) {
                    Text(mode.label)
                        .font(theme.font(size: 13, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text(mode.explanation)
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(theme.z(10))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: theme.z(9), style: .continuous)
                    .fill(selected ? theme.accent.opacity(0.1) : (hovering ? theme.elevatedHover : theme.elevated))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.z(9), style: .continuous)
                    .strokeBorder(selected ? theme.accent.opacity(0.8) : theme.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One agent in the new room sheet.
private struct AgentDraftRow: View {
    @Binding var agent: NewRoomDraft.Agent
    let models: [ModelInfo]
    let usedColors: [String]
    let canRemove: Bool
    let onRemove: () -> Void
    @Environment(\.theme) private var theme
    @State private var choosingColor = false
    @State private var choosingRole = false

    private static let rolePresets: [(title: String, detail: String)] = [
        ("Architect", "Design clean interfaces and split the work"),
        ("Builder", "Write clean, well-tested implementation"),
        ("Reviewer", "Audit diffs for bugs, edge cases, and regressions"),
        ("Security", "Check for injection, leaks, auth, and race bugs"),
        ("Devil's advocate", "Challenge every assumption and propose alternatives"),
        ("Researcher", "Trace the codebase and verify assumptions against facts")
    ]

    var body: some View {
        HStack(spacing: theme.z(8)) {
            Button { choosingColor.toggle() } label: {
                AgentDot(hex: agent.colorHex, size: 14)
                    .frame(width: theme.z(22), height: theme.z(28))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Colour")
            // Escape closes the popover itself; the page behind lets it through while a popover is open.
            .background(EscapeKeyMonitor(isActive: choosingColor, onEscape: { choosingColor = false }))
            .popover(isPresented: $choosingColor, arrowEdge: .bottom) {
                HStack(spacing: theme.z(8)) {
                    ForEach(RoomPalette.colors, id: \.self) { hex in
                        Button {
                            agent.colorHex = hex
                            choosingColor = false
                        } label: {
                            Circle()
                                .fill(Color(hexString: hex))
                                .frame(width: theme.z(18), height: theme.z(18))
                                .overlay(Circle().strokeBorder(Color.white.opacity(hex == agent.colorHex ? 0.9 : 0), lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .help(usedColors.contains(hex) && hex != agent.colorHex ? "Used by another agent" : "")
                    }
                }
                .padding(theme.z(10))
                .ensembleTheme()
            }

            InputField("Name", text: $agent.name, height: 28)
                .frame(width: theme.z(94))

            ChoiceChip(title: modelTitle, maxWidth: 112, options: modelOptions, selection: agent.modelID) { id in
                agent.modelID = id
            }
            .frame(width: theme.z(150), alignment: .leading)

            HStack(spacing: theme.z(4)) {
                InputField("What this agent does", text: $agent.role, height: 28)
                    .frame(maxWidth: .infinity)
                Button { choosingRole.toggle() } label: {
                    Image(systemName: "sparkles")
                        .font(theme.font(size: 10.5))
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: theme.z(24), height: theme.z(28))
                        .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).fill(theme.elevated))
                        .overlay(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).strokeBorder(theme.border))
                }
                .buttonStyle(.plain)
                .help("Pick a role preset")
                .accessibilityLabel("Pick a role preset")
                .background(EscapeKeyMonitor(isActive: choosingRole, onEscape: { choosingRole = false }))
                .popover(isPresented: $choosingRole, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: theme.z(2)) {
                        ForEach(Self.rolePresets, id: \.title) { preset in
                            Button {
                                agent.role = preset.detail
                                choosingRole = false
                            } label: {
                                VStack(alignment: .leading, spacing: theme.z(1)) {
                                    Text(preset.title)
                                        .font(theme.font(size: 12.5, weight: .medium))
                                        .foregroundStyle(theme.textPrimary)
                                    Text(preset.detail)
                                        .font(theme.font(size: 11))
                                        .foregroundStyle(theme.textTertiary)
                                }
                                .padding(.horizontal, theme.z(8))
                                .padding(.vertical, theme.z(5))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(RowButtonStyle(cornerRadius: theme.z(6)))
                        }
                    }
                    .padding(theme.z(6))
                    .frame(width: theme.z(220))
                    .background(theme.popover)
                    .ensembleTheme()
                }
            }
            .frame(maxWidth: .infinity)

            InputField("No cap", text: $agent.cap, icon: "dollarsign", height: 28)
                .frame(width: theme.z(86))
                .help("Stop this agent when it has spent this many dollars")

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(theme.font(size: 10, weight: .semibold))
                    .foregroundStyle(theme.textTertiary)
                    .frame(width: theme.z(20), height: theme.z(28))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(canRemove ? 1 : 0)
            .disabled(!canRemove)
            .help("Remove \(agent.name)")
            .accessibilityLabel("Remove \(agent.name)")
            .accessibilityHidden(!canRemove)
        }
    }

    private var modelTitle: String {
        guard let ref = ModelRef(string: agent.modelID) else { return "Choose a model" }
        return shortModelName(ref, models: models)
    }

    private var modelOptions: [(value: String, title: String, detail: String?, dotHex: String?, enabled: Bool)] {
        models.map { model in
            let canWork = NewRoomSheet.canWorkAsAgent(model)
            let detail = !model.available ? "\(model.providerName), no key"
                : canWork ? model.providerName : "\(model.providerName), no tool calling"
            return (model.ref.description, model.name, detail, nil, model.available && canWork)
        }
    }
}

/// "- 3 +" stepper drawn in SwiftUI.
private struct RoundStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(0)) {
            stepButton("minus", label: "Decrease") { value = max(range.lowerBound, value - 1) }
                .disabled(value <= range.lowerBound)
            Text("\(value)")
                .font(theme.font(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(theme.textPrimary)
                .frame(width: theme.z(30))
            stepButton("plus", label: "Increase") { value = min(range.upperBound, value + 1) }
                .disabled(value >= range.upperBound)
        }
        .frame(height: theme.z(28))
        .background(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).strokeBorder(theme.border))
    }

    private func stepButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(theme.font(size: 10, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
                .frame(width: theme.z(28), height: theme.z(28))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue("\(value)")
    }
}
