import SwiftUI
import AppKit
import EnsembleKit

/// What the room's main column shows.
enum RoomTab: Hashable {
    /// The board cut down for reading (`RoomSummary`): your messages, plans, decisions and each agent's last word.
    case summary
    case board
    case lanes
    case pieces
    case rounds
    case compare

    var title: String {
        switch self {
        case .summary: "Summary"
        case .board: "Board"
        case .lanes: "Lanes"
        case .pieces: "Pieces"
        case .rounds: "Rounds"
        case .compare: "Compare"
        }
    }
}

/// Filter chips for scanning long multi-agent board threads.
enum BoardFilter: String, CaseIterable, Hashable {
    case all = "All"
    case questions = "Questions"
    case reviews = "Reviews"
    case decisions = "Decisions"
    case chat = "Chat"

    func matches(_ message: BoardMessage) -> Bool {
        switch self {
        case .all: return true
        case .questions: return message.kind == .question
        case .reviews: return message.kind == .review
        case .decisions: return [.plan, .assignment, .verdict, .notice].contains(message.kind)
        case .chat: return [.chat, .update, .argument].contains(message.kind)
        }
    }
}

extension RoomEngine {
    /// While a blind debate hides who is who: the agent's alias ("Response A"). Nil otherwise.
    func maskedAlias(for agentID: UUID) -> String? {
        guard let debate = state.debate, debate.isMasked else { return nil }
        return debate.alias(for: agentID)
    }

    /// Every agent's alias while a blind debate hides who is who; empty otherwise.
    var maskedAliases: [UUID: String] {
        guard let debate = state.debate, debate.isMasked else { return [:] }
        return Dictionary(agents.map { ($0.id, debate.alias(for: $0.id)) }, uniquingKeysWith: { a, _ in a })
    }

    /// The agents in the order lists show them: by alias while a blind debate hides who is who (the aliases are
    /// shuffled, so roster order would give them away), else roster order.
    var listedAgents: [AgentSpec] {
        let aliases = maskedAliases
        guard !aliases.isEmpty else { return agents }
        return agents.sorted { (aliases[$0.id] ?? "") < (aliases[$1.id] ?? "") }
    }
}

/// A room: header (title, mode, phase, cost, Pause / Resume, Stop, Take over), agent chips, the board thread with
/// live text, decision and permission cards, the composer, and the side panel (agents, pieces or rounds, or one
/// agent's own session).
struct RoomView: View {
    let controller: RoomsController
    let engine: RoomEngine
    /// Room for the window's traffic lights when the app sidebar is hidden.
    var leadingInset: CGFloat = 0
    /// Room for the window's toolbar button when nothing is to the right of the room.
    var trailingInset: CGFloat = 0
    var showsSidePanel = true
    /// Opens an agent's session in the app's normal session view.
    var openSession: (@MainActor @Sendable (String) -> Void)?
    /// Opens Settings in the window (a picture card's "Open task routing in Settings").
    var openSettings: (@MainActor @Sendable () -> Void)?
    /// Shows the window's context panel, where the room's side panel draws (an agent chip picked while it is hidden).
    var openSidePanel: (@MainActor @Sendable () -> Void)?
    /// Snapshots set these.
    var initialTab: RoomTab = .summary
    var initialAgentID: UUID?
    var snapshotDraft: String?
    var initialReplayStep: Int?
    var initialFollow = false

    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @Environment(\.interactionStore) private var store
    @State private var tab: RoomTab?
    @State private var selectedAgentID: UUID?
    @State private var agentSelectionSet = false
    /// The message box; kept on the controller per room while the window goes elsewhere (`RoomComposerDraft`).
    @State private var draft = ""
    @State private var recipients: [UUID] = []
    @State private var isPrivate = false
    /// Replay: how many board messages are shown (`nil` is live).
    @State private var replayStep: Int?
    @State private var replaySet = false
    /// Follow mode: the side panel shows whichever agent is working.
    @State private var followSet: Bool?
    @State private var followTracker = RoomFollow()
    /// Board filter and jump-to-agent state.
    @State private var boardFilter = RoomBoardFilter()
    @State private var showBoardFilter = false
    @State private var jumpTargetID: UUID?
    @State private var jumpToken = 0
    @State private var filterFocusToken = 0

    static let columnWidth: CGFloat = 760
    static let panelWidth: CGFloat = 303
    static let transcriptPanelWidth: CGFloat = 420

    var body: some View {
        let onBoard = tabBinding.wrappedValue == .board
        let allMessages = currentBoardMessages
        let agentsByID = Dictionary(engine.agents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let filteredCount = boardFilter.isActive ? boardFilter.filter(allMessages, agents: agentsByID).count : allMessages.count

        HStack(spacing: theme.z(0)) {
            VStack(spacing: theme.z(0)) {
                RoomHeader(controller: controller, engine: engine, leadingInset: leadingInset,
                           trailingInset: showsSidePanel ? 0 : trailingInset)
                AgentChipRow(controller: controller, engine: engine, selectedAgentID: chipSelection,
                             tab: shownTabBinding, availableTabs: availableTabs,
                             follow: showsSidePanel && engine.agents.count > 1 ? followBinding : nil,
                             filterOpen: onBoard ? $showBoardFilter : nil,
                             filterActive: boardFilter.isActive,
                             onFilterAgent: { filterBoard(to: $0) },
                             onJumpToLatest: { jumpToLatestMessage(for: $0) })
                if onBoard && showBoardFilter {
                    RoomBoardFilterBar(
                        filter: $boardFilter,
                        agents: engine.listedAgents,
                        aliases: engine.maskedAliases,
                        messages: allMessages,
                        filteredCount: filteredCount,
                        focusToken: filterFocusToken,
                        onJumpToAgent: { jumpToLatestMessage(for: $0) },
                        onClose: {
                            withAnimation(.easeOut(duration: 0.12)) { showBoardFilter = false }
                        }
                    )
                }
                content
                VStack(spacing: theme.z(0)) {
                    if engine.state.isPaused, let reason = engine.state.pauseReason {
                        PauseBanner(reason: reason) { Task { await engine.resume() } }
                            .padding(.bottom, theme.z(8))
                    }
                    RoomComposer(engine: engine, models: models, draft: $draft, recipients: $recipients, isPrivate: $isPrivate,
                                 snapshotDraft: snapshotDraft)
                    RoomStatusLine(engine: engine)
                }
                .modifier(AdaptiveInsetModifier(wide: 20, narrow: 10, maxContentWidth: Self.columnWidth + 24))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.background)
            if showsSidePanel {
                VLine()
                RoomSidePanel(controller: controller, engine: engine, selectedAgentID: agentSelection, openSession: openSession,
                              replayStep: replayBinding, following: isFollowing)
                    .frame(width: theme.z(agentSelection.wrappedValue == nil ? Self.panelWidth : Self.transcriptPanelWidth))
            }
        }
        .environment(\.transcriptActions, actions)
        .environment(\.sessionDirectory, engine.state.spec.directory)
        .onChange(of: workingAgentIDs) { followWorkingAgent() }
        .onChange(of: isFollowing) { if isFollowing { followWorkingAgent() } }
        .onChange(of: tab) { _, nextTab in
            // The board's scroll view is made again when the Board tab comes back: it must not replay an old jump.
            if nextTab != .board { jumpTargetID = nil }
        }
        // A tab that goes away (Pieces when a new run clears the pieces) gives way to Summary for good, so it is not
        // highlighted while hidden and does not come back on its own.
        .onChange(of: availableTabs) {
            if !availableTabs.contains(tabBinding.wrappedValue) { tab = .summary }
        }
        // A changed error (or none) is shown again, even one hidden before.
        .onChange(of: engine.lastError) { controller.dismissedErrors[engine.state.id] = nil }
        .onAppear(perform: restoreComposerDraft)
        .onChange(of: draft) { saveComposerDraft() }
        .onChange(of: recipients) { saveComposerDraft() }
        .onChange(of: isPrivate) { saveComposerDraft() }
        .onReceive(NotificationCenter.default.publisher(for: .ensembleFindInCurrentView)) { _ in
            guard !isSnapshot else { return }
            if tabBinding.wrappedValue != .board { tabBinding.wrappedValue = .board }
            withAnimation(.easeOut(duration: 0.14)) { showBoardFilter = true }
            filterFocusToken &+= 1
        }
    }

    private var currentBoardMessages: [BoardMessage] {
        let state = engine.state
        if let step = RoomReplay.clamp(replayBinding.wrappedValue, board: state.board) {
            return RoomReplay.messages(state.board, at: step)
        }
        return RoomBoardContent.rawBoardMessages(state)
    }

    private func filterBoard(to agentID: UUID) {
        if tabBinding.wrappedValue != .board { tabBinding.wrappedValue = .board }
        boardFilter.agentID = agentID
        withAnimation(.easeOut(duration: 0.14)) { showBoardFilter = true }
    }

    private func jumpToLatestMessage(for agentID: UUID) {
        guard let targetID = RoomBoardFilter.latestMessageID(for: agentID, in: engine.state.board) else { return }
        if tabBinding.wrappedValue != .board { tabBinding.wrappedValue = .board }
        if replayBinding.wrappedValue != nil { replayBinding.wrappedValue = nil }
        if boardFilter.isActive { boardFilter.clear() }
        jumpTargetID = targetID
        jumpToken &+= 1
    }

    // MARK: Replay and Follow

    private var replayBinding: Binding<Int?> {
        Binding(get: { replaySet ? replayStep : initialReplayStep },
                set: { replayStep = $0; replaySet = true })
    }

    private var isFollowing: Bool { followSet ?? initialFollow }

    private var followBinding: Binding<Bool> {
        Binding(get: { isFollowing }, set: { followSet = $0 })
    }

    /// Agents in a turn or waiting for permission, in roster order.
    private var workingAgentIDs: [UUID] {
        RoomFollow.working(engine.agents) { controller.activity(of: $0, in: engine) }
    }

    /// Follow mode: shows the agent that works now, moving on when it hands off. Leaves the panel alone when nobody works.
    private func followWorkingAgent() {
        guard isFollowing else { return }
        if let id = followTracker.update(working: workingAgentIDs), id != agentSelection.wrappedValue {
            selectedAgentID = id
            agentSelectionSet = true
        }
    }

    private var models: [ModelInfo] { controller.models(for: engine.state.spec.directory) }

    private var tabBinding: Binding<RoomTab> {
        Binding(get: { tab ?? initialTab }, set: { tab = $0 })
    }

    /// The tab bar's selection: the tab the room shows, which is Summary while the chosen tab is not offered.
    private var shownTabBinding: Binding<RoomTab> {
        Binding(get: { activeTab }, set: { tab = $0 })
    }

    /// The agent chips' selection. With the side panel hidden, picking an agent (or clicking the one already picked)
    /// shows the panel with that agent's session, which is what the chip offers.
    private var chipSelection: Binding<UUID?> {
        Binding(get: { agentSelection.wrappedValue }, set: { id in
            guard !showsSidePanel, let openSidePanel else {
                agentSelection.wrappedValue = id
                return
            }
            if let id { agentSelection.wrappedValue = id }
            openSidePanel()
        })
    }

    private func restoreComposerDraft() {
        guard let saved = controller.composerDrafts[engine.state.id] else { return }
        draft = saved.text
        recipients = saved.recipients.filter { engine.agent($0) != nil }
        isPrivate = saved.isPrivate && recipients.count == 1
    }

    private func saveComposerDraft() {
        let saved = RoomComposerDraft(text: draft, recipients: recipients, isPrivate: isPrivate)
        controller.composerDrafts[engine.state.id] = saved.isEmpty ? nil : saved
    }

    /// The agent whose session the side panel shows. Picking one by hand (or closing it) turns Follow off.
    private var agentSelection: Binding<UUID?> {
        Binding(get: { agentSelectionSet ? selectedAgentID : initialAgentID },
                set: {
                    selectedAgentID = $0
                    agentSelectionSet = true
                    if isFollowing { followSet = false }
                })
    }

    private var actions: TranscriptActions {
        let controller = controller
        let openSession = openSession
        let openSettings = openSettings
        var actions = TranscriptActions(
            openSession: { id in openSession?(id) },
            replyPermission: { request, decision in Task { await controller.reply(to: request, decision: decision) } }
        )
        // What the picture cards of room agents (`generate_image`) can do, the same as in a session
        // (ConversationView). The cards come from the board's asking cards (`RoomPermissionCards`) and from the
        // agent panel, which adds its session's cards (`AgentSessionPanel`).
        actions.imageModels = store?.taskRouting.imageModels ?? []
        actions.answerImage = { cardID, answer in
            AgentToolsCenter.shared.coordinator?.answerImage(cardID, answer)
        }
        actions.retryImage = { cardID in
            guard let coordinator = AgentToolsCenter.shared.coordinator else { return }
            Task { await coordinator.retryImage(cardID) }
        }
        actions.dismissImage = { cardID in
            AgentToolsCenter.shared.dismissImage(cardID)
        }
        actions.chooseImageModel = { cardID, ref in
            AgentToolsCenter.shared.chooseImageModel(ref, for: cardID)
        }
        actions.openImageSettings = {
            UserDefaults.standard.set(SettingsSection.models.rawValue, forKey: CustomizationsFocus.tabKey)
            openSettings?()
        }
        actions.revealFile = { path in
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
        actions.copyPicture = { path in
            PictureClipboard.copy(path)
        }
        return actions
    }

    private var availableTabs: [RoomTab] {
        var list: [RoomTab] = [.summary, .board]
        let state = engine.state
        if engine.agents.count > 1 {
            list.append(.lanes)
        }
        if state.runMode == .team && !state.assignments.isEmpty {
            list.append(.pieces)
        }
        if state.runMode == .debate || state.debate != nil {
            list.append(.rounds)
        }
        if state.runMode == .compete || state.compete != nil {
            list.append(.compare)
        }
        return list
    }

    private var activeTab: RoomTab {
        let chosen = tabBinding.wrappedValue
        return availableTabs.contains(chosen) ? chosen : .summary
    }

    @ViewBuilder private var content: some View {
        switch activeTab {
        case .lanes:
            RoomLanesView(controller: controller, engine: engine, models: models, selectedAgentID: agentSelection)
        case .pieces:
            RoomPiecesKanbanView(engine: engine, models: models, selectedAgentID: agentSelection)
        case .rounds:
            RoomScroll(scrollKey: scrollKey, roomID: engine.state.id) {
                VStack(alignment: .leading, spacing: theme.z(18)) {
                    DebateRoundsView(controller: controller, engine: engine, models: models)
                    RoomPermissionCards(controller: controller, engine: engine)
                    RoomDecisionArea(engine: engine, models: models)
                }
            }
        case .compare:
            RoomScroll(scrollKey: scrollKey, roomID: engine.state.id) {
                VStack(alignment: .leading, spacing: theme.z(18)) {
                    RoomCompeteCompareView(controller: controller, engine: engine, models: models, selectedAgentID: agentSelection)
                    RoomPermissionCards(controller: controller, engine: engine)
                    RoomDecisionArea(engine: engine, models: models)
                }
            }
        case .summary:
            RoomScroll(scrollKey: summaryScrollKey, roomID: engine.state.id) {
                VStack(alignment: .leading, spacing: theme.z(12)) {
                    RoomSummaryCaption { tab = .board }
                    RoomBoardContent(controller: controller, engine: engine, models: models, summary: true,
                                     onOpenCompare: availableTabs.contains(.compare) ? { tab = .compare } : nil)
                }
            }
        case .board:
            let step = RoomReplay.clamp(replayBinding.wrappedValue, board: engine.state.board)
            VStack(spacing: theme.z(0)) {
                if let step {
                    ReplayBanner(step: step, count: engine.state.board.count) { replayBinding.wrappedValue = nil }
                        .frame(maxWidth: theme.z(RoomView.columnWidth))
                        .padding(.top, theme.z(6))
                        .modifier(AdaptiveInsetModifier(wide: 32, narrow: 16))
                }
                RoomScroll(scrollKey: scrollKey, roomID: engine.state.id,
                           jumpMessageID: jumpTargetID, jumpToken: jumpToken) {
                    RoomBoardContent(
                        controller: controller,
                        engine: engine,
                        models: models,
                        replayStep: step,
                        boardFilter: boardFilter,
                        onClearFilter: { boardFilter.clear() },
                        onOpenCompare: availableTabs.contains(.compare) ? { tab = .compare } : nil
                    )
                }
            }
        }
    }

    /// The summary moves only when a message it shows arrives, so it does not jump with every agent reply.
    private var summaryScrollKey: Int {
        var hasher = Hasher()
        hasher.combine(RoomSummary.messages(engine.state.board).count)
        hasher.combine(engine.state.phase.hashValue)
        return hasher.finalize()
    }

    /// Changes whenever new content should pull the thread to the bottom.
    private var scrollKey: Int {
        var hasher = Hasher()
        hasher.combine(engine.state.board.count)
        hasher.combine(replayBinding.wrappedValue)
        hasher.combine(engine.state.pendingDecision)
        hasher.combine(engine.state.phase)
        hasher.combine(engine.state.debate?.arguments.count)
        for agent in engine.agents {
            hasher.combine(controller.liveText(of: agent.id, in: engine)?.count ?? 0)
            hasher.combine(controller.activity(of: agent.id, in: engine))
        }
        hasher.combine(controller.pendingPermissions(in: engine).count)
        return hasher.finalize()
    }
}

/// Board messages, streaming text, working agents, permission prompts, decisions and errors.
struct RoomBoardContent: View {
    let controller: RoomsController
    let engine: RoomEngine
    let models: [ModelInfo]
    /// Replay: the board as it was after this many messages (`nil` is live). Live text, prompts and decisions are left
    /// out while replaying.
    var replayStep: Int?
    var boardFilter = RoomBoardFilter()
    var onClearFilter: (() -> Void)? = nil
    /// The Summary tab: only the messages `RoomSummary` keeps, and no live text while agents write.
    var summary = false
    var onOpenCompare: (() -> Void)?
    @Environment(\.theme) private var theme

    private var activeBlindLabels: [UUID: String] {
        guard let debate = engine.state.debate, debate.isMasked else { return [:] }
        return debate.blindLabels
    }

    var body: some View {
        if let step = replayStep {
            let agentsByID = Dictionary(engine.agents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let raw = RoomReplay.messages(engine.state.board, at: step)
            let shown = boardFilter.filter(raw, agents: agentsByID)
            if boardFilter.isActive && shown.isEmpty && !raw.isEmpty {
                filteredEmptyState
            } else {
                RoomBoardThread(messages: shown, agents: agentsByID, models: models, blindLabels: activeBlindLabels)
            }
        } else {
            live
        }
    }

    @ViewBuilder private var live: some View {
        let state = engine.state
        let agentsByID = Dictionary(engine.agents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let rawMessages = Self.rawBoardMessages(state)
        let shownMessages = summary ? RoomSummary.messages(rawMessages) : boardMessages(state, agents: agentsByID)
        let blindLabels = activeBlindLabels
        // In alias order while a blind debate hides who is who (`listedAgents`).
        let listed = engine.listedAgents
        // The summary shows who is writing, not the text streaming in.
        let live = summary ? [] : listed.compactMap { agent in controller.liveText(of: agent.id, in: engine).map { (agent, $0) } }
        let working = listed.filter { agent in
            controller.activity(of: agent.id, in: engine) == .working && !live.contains { $0.0.id == agent.id }
        }
        let prompted = Set(controller.pendingPermissions(in: engine).map(\.agent.id))
        let waiting = listed.filter {
            controller.activity(of: $0.id, in: engine) == .waitingForPermission && !prompted.contains($0.id)
        }
        VStack(alignment: .leading, spacing: theme.z(18)) {
            if state.board.isEmpty {
                RoomEmptyState(engine: engine, models: models)
            }
            if boardFilter.isActive && shownMessages.isEmpty && !rawMessages.isEmpty {
                filteredEmptyState
            } else {
                RoomBoardThread(messages: shownMessages, agents: agentsByID, models: models, blindLabels: blindLabels)
            }
            ForEach(live, id: \.0.id) { agent, text in
                LiveAgentRow(agent: agent, text: text, models: models, blindAlias: blindLabels[agent.id])
            }
            if !working.isEmpty || !waiting.isEmpty {
                WorkingAgentsRow(working: working, waiting: waiting, aliases: engine.maskedAliases)
            }
            RoomPermissionCards(controller: controller, engine: engine)
            if let verdictID = Self.verdictCardMessageID(state) {
                RoomDecisionArea(engine: engine, models: models, onOpenCompare: onOpenCompare)
                    .id(verdictID)
            } else {
                RoomDecisionArea(engine: engine, models: models, onOpenCompare: onOpenCompare)
            }
            RoomWalkthroughCard(engine: engine, models: models)
            // Hidden for the room, not for this tab: Summary and Board each draw the board.
            if let error = engine.lastError, error != controller.dismissedErrors[state.id] {
                HStack(alignment: .top, spacing: theme.z(6)) {
                    ErrorRow(message: error)
                    IconButton("xmark", help: "Hide this error", size: 22) { controller.dismissedErrors[state.id] = error }
                }
            }
        }
    }

    private var filteredEmptyState: some View {
        HStack(spacing: theme.z(12)) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(theme.font(size: 15))
                .foregroundStyle(theme.textTertiary)
            Text("No board messages match this filter.")
                .font(theme.font(size: 13))
                .foregroundStyle(theme.textSecondary)
            Spacer(minLength: theme.z(8))
            if let onClearFilter {
                Button("Clear filter", action: onClearFilter)
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(.horizontal, theme.z(14))
        .padding(.vertical, theme.z(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.elevated.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).strokeBorder(theme.separator))
    }
}

extension RoomBoardContent {
    /// The verdict board message currently rendered by `RoomDecisionArea` instead of `RoomBoardThread`.
    static func verdictCardMessageID(_ state: RoomState) -> UUID? {
        guard state.phase == .verdict, state.debate?.verdict != nil else { return nil }
        return state.board.last(where: { $0.kind == .verdict })?.id
    }

    /// While the verdict card is up, the verdict message itself is shown by the card.
    static func rawBoardMessages(_ state: RoomState) -> [BoardMessage] {
        guard state.phase == .verdict, state.debate?.verdict != nil,
              let index = state.board.lastIndex(where: { $0.kind == .verdict }) else { return state.board }
        var list = state.board
        list.remove(at: index)
        return list
    }

    func boardMessages(_ state: RoomState, agents: [UUID: AgentSpec] = [:]) -> [BoardMessage] {
        boardFilter.filter(Self.rawBoardMessages(state), agents: agents)
    }
}

/// Permission prompts from the room's agents, each with the agent's name and colour.
struct RoomPermissionCards: View {
    let controller: RoomsController
    let engine: RoomEngine
    @Environment(\.theme) private var theme
    @Environment(\.interactionStore) private var store

    var body: some View {
        let pending = controller.pendingPermissions(in: engine)
        let pictures = askingPictures
        if !pending.isEmpty || !pictures.isEmpty {
            VStack(alignment: .leading, spacing: theme.z(12)) {
                ForEach(pending, id: \.request.id) { item in
                    VStack(alignment: .leading, spacing: theme.z(6)) {
                        asksLine(item.agent)
                        PermissionCardView(request: item.request)
                    }
                }
                // A picture a room agent asked for (`generate_image`) that waits on you: without it here, the card
                // would only be seen in the agent's panel and would be refused when nobody answered in time.
                ForEach(pictures, id: \.image.id) { item in
                    VStack(alignment: .leading, spacing: theme.z(6)) {
                        asksLine(item.agent)
                        GeneratedImageCardView(image: item.image)
                    }
                }
            }
        }
    }

    /// While a blind debate hides who is who, the alias and no colour, as on the agent chips.
    private func asksLine(_ agent: AgentSpec) -> some View {
        let alias = engine.maskedAlias(for: agent.id)
        return HStack(spacing: theme.z(6)) {
            if alias != nil {
                Image(systemName: "eye.slash")
                    .font(theme.font(size: 10, weight: .semibold))
                    .foregroundStyle(theme.accentSecondary)
            } else {
                AgentDot(hex: agent.colorHex, size: 8)
            }
            Text(alias ?? agent.name)
                .font(theme.font(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
            Text("asks")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textTertiary)
        }
    }

    /// The room agents' picture cards that wait for an answer or a model, oldest first.
    private var askingPictures: [(agent: AgentSpec, image: GeneratedImage)] {
        guard let store else { return [] }
        var agentBySession: [String: AgentSpec] = [:]
        for agent in engine.agents {
            if let sid = engine.sessionID(for: agent.id) { agentBySession[sid] = agent }
        }
        guard !agentBySession.isEmpty else { return [] }
        return store.generatedImages.records.compactMap { image in
            guard image.status == .waitingForApproval || image.status == .needsModel else { return nil }
            let root = controller.roomSession(for: image.sessionID) ?? image.sessionID
            guard let agent = agentBySession[root] else { return nil }
            return (agent, image)
        }
    }
}

/// Shown before the first message: what the mode does and who is in the room.
private struct RoomEmptyState: View {
    let engine: RoomEngine
    let models: [ModelInfo]
    @Environment(\.theme) private var theme

    var body: some View {
        let mode = engine.state.spec.mode
        VStack(alignment: .leading, spacing: theme.z(12)) {
            HStack(spacing: theme.z(8)) {
                Image(systemName: mode.symbolName)
                    .font(theme.font(size: 14))
                    .foregroundStyle(theme.accent)
                Text(mode.label)
                    .font(theme.font(size: 14, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
            }
            Text(mode.explanation)
                .font(theme.font(size: 13))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: theme.z(6)) {
                ForEach(engine.agents) { agent in
                    HStack(spacing: theme.z(8)) {
                        AgentHeader(agent: agent, models: models)
                        if !agent.role.isEmpty {
                            Text(agent.role)
                                .font(theme.font(size: 12))
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(theme.z(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.elevated.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).strokeBorder(theme.separator))
    }
}

/// Scrolls to the bottom when new content arrives, unless the user scrolled up.
struct RoomScroll<Content: View>: View {
    let scrollKey: Int
    let roomID: UUID
    var jumpMessageID: UUID? = nil
    var jumpToken: Int = 0
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var pinnedToBottom = true
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var lastHandledJumpToken = 0

    var body: some View {
        if isSnapshot {
            padded
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: theme.z(0), maxHeight: .infinity, alignment: .bottom)
                .clipped()
        } else {
            ScrollViewReader { proxy in
                ScrollView { padded }
                    .scrollPosition($position)
                    .defaultScrollAnchor(.bottom)
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 80
                    } action: { _, atBottom in
                        pinnedToBottom = atBottom
                    }
                    .onChange(of: scrollKey) {
                        if pinnedToBottom { position.scrollTo(edge: .bottom) }
                    }
                    .onAppear { performPendingJump(proxy: proxy) }
                    .onChange(of: jumpToken) { performPendingJump(proxy: proxy) }
                    .overlay(alignment: .bottom) {
                        if !pinnedToBottom {
                            Button {
                                withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(edge: .bottom) }
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(theme.font(size: 12, weight: .semibold))
                                    .foregroundStyle(theme.textPrimary)
                                    .frame(width: theme.z(30), height: theme.z(30))
                                    .background(Circle().fill(theme.elevated))
                                    .overlay(Circle().strokeBorder(theme.border))
                                    .shadow(color: .black.opacity(0.25), radius: theme.z(6), y: theme.z(2))
                            }
                            .buttonStyle(FilledHoverButtonStyle())
                            .help("Jump to the newest message")
                            .accessibilityLabel("Jump to the newest message")
                            .padding(.bottom, theme.z(10))
                        }
                    }
                    .clipped()
                    .id(roomID)
            }
        }
    }

    private func performPendingJump(proxy: ScrollViewProxy) {
        guard jumpToken != lastHandledJumpToken, let targetID = jumpMessageID else { return }
        lastHandledJumpToken = jumpToken
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo(targetID, anchor: .center)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
        }
    }

    private var padded: some View {
        content
            .frame(maxWidth: theme.z(RoomView.columnWidth), alignment: .leading)
            .padding(.top, theme.z(14))
            .padding(.bottom, theme.z(22))
            .modifier(AdaptiveInsetModifier(wide: 32, narrow: 16))
    }
}

// MARK: - Header

/// Title, mode, phase, total cost, and Pause / Resume, Stop, Take over.
struct RoomHeader: View {
    let controller: RoomsController
    let engine: RoomEngine
    var leadingInset: CGFloat = 0
    var trailingInset: CGFloat = 0
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.z(0)) {
            HStack(spacing: 0) {
                if leadingInset > 0 { Color.clear.frame(width: leadingInset, height: 1) }
                // Narrow windows (or a large zoom) first drop the cost and shorten the title, then show icon-only controls.
                ViewThatFits(in: .horizontal) {
                    row(compact: false, showsCost: true, showsMode: true, compactPhase: false, titleLimit: nil, minTitleWidth: nil)
                    row(compact: false, showsCost: false, showsMode: true, compactPhase: false, titleLimit: theme.z(180), minTitleWidth: nil)
                    row(compact: true, showsCost: false, showsMode: true, compactPhase: false, titleLimit: nil, minTitleWidth: theme.z(100))
                    row(compact: true, showsCost: false, showsMode: false, compactPhase: true, titleLimit: nil, minTitleWidth: nil)
                }
            }
            .padding(.leading, theme.z(20))
            .padding(.trailing, theme.z(20 + trailingInset))
            .frame(height: 52)
            if let goal = engine.state.goal {
                RoomGoalBar(engine: engine, goal: goal,
                            waitingOnYou: engine.state.needsUser || !controller.pendingPermissions(in: engine).isEmpty)
                    .padding(.leading, theme.z(20))
                    .padding(.trailing, theme.z(20 + trailingInset))
                    .padding(.bottom, theme.z(8))
            }
        }
        .background(theme.background)
    }

    private func row(compact: Bool, showsCost: Bool, showsMode: Bool, compactPhase: Bool,
                     titleLimit: CGFloat?, minTitleWidth: CGFloat?) -> some View {
        let state = engine.state
        return HStack(spacing: theme.z(compactPhase ? 6 : 10)) {
            title(state.spec.title, limit: titleLimit, minWidth: minTitleWidth, flexible: compact)
            if showsMode {
                HStack(spacing: theme.z(4)) {
                    Image(systemName: state.runMode.symbolName).font(theme.font(size: 10.5))
                    if !compact { Text(state.runMode.label).lineLimit(1) }
                }
                .font(theme.font(size: 11.5, weight: .medium))
                .foregroundStyle(theme.textSecondary)
                .padding(.horizontal, theme.z(7))
                .frame(height: theme.z(20))
                .background(RoundedRectangle(cornerRadius: theme.z(5), style: .continuous).fill(theme.elevated))
                .overlay(RoundedRectangle(cornerRadius: theme.z(5), style: .continuous).strokeBorder(theme.border))
                .help(state.runMode.label)
                .fixedSize()
            }
            phase(compact: compactPhase).fixedSize()
            if showsCost {
                Text(Format.usd(state.totalUsage.costUSD))
                    .font(theme.font(size: 12).monospacedDigit())
                    .foregroundStyle(theme.textTertiary)
                    .help("\(Format.tokens(state.totalUsage.inputTokens + state.totalUsage.outputTokens)) tokens across the room")
                    .fixedSize()
            }
            Spacer(minLength: theme.z(compactPhase ? 6 : 12))
            controls(compact: compact).fixedSize()
        }
    }

    @ViewBuilder private func title(_ text: String, limit: CGFloat?, minWidth: CGFloat?, flexible: Bool) -> some View {
        let label = Text(text)
            .font(theme.font(size: 13, weight: .semibold))
            .foregroundStyle(theme.textPrimary)
            .lineLimit(1)
            .help(text)
        if let minWidth {
            label.truncationMode(.tail).frame(minWidth: minWidth, alignment: .leading)
        } else if flexible {
            label.truncationMode(.tail)
        } else if let limit {
            label.truncationMode(.tail).frame(maxWidth: limit, alignment: .leading)
        } else {
            label.fixedSize()
        }
    }

    private func phase(compact: Bool) -> some View {
        let state = engine.state
        let info = phaseInfo(state, compact: compact)
        return HStack(spacing: theme.z(6)) {
            if state.isPaused {
                Image(systemName: "pause.circle.fill")
                    .font(theme.font(size: 11))
                    .foregroundStyle(theme.warning)
            } else if state.pendingDecision != nil || state.phase == .verdict {
                Circle()
                    .fill(theme.accent)
                    .frame(width: theme.z(6), height: theme.z(6))
            } else if state.phase.isRunning {
                Spinner(size: 10, color: theme.accent)
            }
            Text(info.text)
                .foregroundStyle(info.color)
                .lineLimit(1)
        }
        .font(theme.font(size: 12, weight: info.pill ? .medium : .regular).monospacedDigit())
        .padding(.horizontal, info.pill ? theme.z(8) : 0)
        .frame(height: info.pill ? theme.z(20) : nil)
        .background {
            if info.pill {
                Capsule().fill(info.pillFill)
            }
        }
        .help(state.phase.label)
    }

    private func phaseInfo(_ state: RoomState, compact: Bool) -> (text: String, color: Color, pill: Bool, pillFill: Color) {
        if state.isPaused {
            return ("Paused", theme.warning, true, theme.warning.opacity(theme.isDark ? 0.14 : 0.12))
        }
        if state.pendingDecision != nil {
            return ("Needs you", theme.accent, true, theme.accent.opacity(theme.isDark ? 0.15 : 0.11))
        }
        if state.phase == .verdict {
            return (state.phase.label, theme.accent, true, theme.accent.opacity(theme.isDark ? 0.15 : 0.11))
        }
        if state.phase == .debating, let debate = state.debate {
            let label = compact ? "R\(min(debate.round, debate.totalRounds))/\(debate.totalRounds)" : "Round \(min(debate.round, debate.totalRounds))/\(debate.totalRounds)"
            return (label, theme.textSecondary, true, theme.hover)
        }
        if state.phase == .discussing, let rt = state.roundTable {
            let label = compact ? "R\(min(rt.round, rt.maxRounds))/\(rt.maxRounds)" : "Round \(min(rt.round, rt.maxRounds))/\(rt.maxRounds)"
            return (label, theme.textSecondary, true, theme.hover)
        }
        if state.phase == .working, !state.assignments.isEmpty {
            let done = state.assignments.filter { [.approved, .merged].contains($0.status) }.count
            let label = compact ? "\(done)/\(state.assignments.count)" : "Working \(done)/\(state.assignments.count)"
            return (label, theme.textSecondary, true, theme.hover)
        }
        if state.phase.isRunning {
            return (state.phase.label, theme.textSecondary, false, .clear)
        }
        return (state.phase.label, theme.textTertiary, false, .clear)
    }

    @ViewBuilder private func controls(compact: Bool) -> some View {
        let state = engine.state
        HStack(spacing: theme.z(6)) {
            if state.goal?.isActive != true {
                GoalButton(engine: engine, compact: compact)
            }
            if state.isPaused {
                RoomHeaderButton(title: "Resume", symbol: "play.fill", compact: compact) { Task { await engine.resume() } }
            } else {
                RoomHeaderButton(title: "Pause", symbol: "pause.fill", compact: compact) { Task { await engine.pause() } }
                    .disabled(!state.phase.isRunActive)
            }
            // An agent the user messaged outside a run works without a run going: Stop interrupts it too.
            let agentWorking = engine.agents.contains { controller.activity(of: $0.id, in: engine) == .working }
            RoomHeaderButton(title: "Stop", symbol: "stop.fill", tint: theme.danger, compact: compact) {
                Task { await controller.stopRoom(engine) }
            }
            .disabled(!(state.phase.isRunActive || state.isPaused || agentWorking))
            if state.spec.mode != .solo {
                // Debate and Compete have a judge where the other modes have a lead.
                let judges = state.runMode == .debate || state.runMode == .compete
                // A debate with no judge agent is judged by the user, who never took over (`RoomsController.create`).
                if state.userIsLead || (state.runMode == .debate && engine.leadID == nil) {
                    ChoiceChip(title: compact ? "" : (judges ? "You judge" : "You lead"), symbol: "person.crop.circle",
                               options: leadOptions(judges: judges), selection: UUID()) { engine.setLead($0) }
                        .help(judges ? "You judge. Choose an agent to judge instead." : "You lead. Choose an agent to lead instead.")
                } else {
                    RoomHeaderButton(title: "Take over", symbol: "person.crop.circle", compact: compact,
                                     tooltip: state.runMode == .debate ? "Take over: you write the verdict"
                                         : state.runMode == .compete ? "Take over: you judge the attempts"
                                         : "Take over: plans, conflicts and verdicts come to you") { engine.takeOver() }
                }
            }
        }
    }

    /// The agents the user can hand the lead (or the judging) to. While a blind debate hides who is who, by alias and
    /// without colours.
    private func leadOptions(judges: Bool) -> [(value: UUID, title: String, detail: String?, dotHex: String?, enabled: Bool)] {
        engine.listedAgents.map { agent in
            let alias = engine.maskedAlias(for: agent.id)
            let name = alias ?? agent.name
            return (agent.id, judges ? "Let \(name) judge" : "Give the lead to \(name)", nil, alias == nil ? agent.colorHex : nil, true)
        }
    }
}

// MARK: - Agent chips

/// One chip per agent (colour, name, model, activity); click to open its session. Debate rooms also get
/// Board and Rounds tabs.
struct AgentChipRow: View {
    let controller: RoomsController
    let engine: RoomEngine
    @Binding var selectedAgentID: UUID?
    @Binding var tab: RoomTab
    var availableTabs: [RoomTab]
    /// Follow mode's switch; nil hides it (no side panel, or one agent).
    var follow: Binding<Bool>?
    /// Board filter toggle; nil hides it.
    var filterOpen: Binding<Bool>? = nil
    var filterActive: Bool = false
    var onFilterAgent: ((UUID) -> Void)? = nil
    var onJumpToLatest: ((UUID) -> Void)? = nil
    @Environment(\.theme) private var theme

    private var sortedAgents: [AgentSpec] {
        let debate = engine.state.debate
        if debate?.isMasked == true {
            return engine.agents.sorted { (debate?.alias(for: $0.id) ?? "") < (debate?.alias(for: $1.id) ?? "") }
        }
        return engine.agents.sorted { a, b in
            let pa = priority(controller.activity(of: a.id, in: engine))
            let pb = priority(controller.activity(of: b.id, in: engine))
            return pa < pb
        }
    }

    private func priority(_ activity: AgentActivity) -> Int {
        switch activity {
        case .waitingForPermission: 0
        case .capped: 1
        case .working: 2
        case .idle: 3
        }
    }

    var body: some View {
        // The switches and tabs keep their full width, so when one line is too narrow for them and some chips (a large
        // zoom beside the side panel) they move to a line of their own, then the tabs to one of theirs.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.z(10)) {
                chips.frame(minWidth: theme.z(160), idealWidth: theme.z(160), maxWidth: .infinity, alignment: .leading)
                switches
                tabs
            }
            VStack(alignment: .leading, spacing: theme.z(6)) {
                chips.frame(idealWidth: theme.z(160), maxWidth: .infinity, alignment: .leading)
                HStack(spacing: theme.z(10)) {
                    Spacer(minLength: 0)
                    switches
                    tabs
                }
            }
            VStack(alignment: .leading, spacing: theme.z(6)) {
                chips.frame(idealWidth: theme.z(160), maxWidth: .infinity, alignment: .leading)
                HStack(spacing: theme.z(10)) {
                    Spacer(minLength: 0)
                    switches
                }
                HStack(spacing: theme.z(10)) {
                    Spacer(minLength: 0)
                    tabs
                }
            }
        }
        .padding(.horizontal, theme.z(20))
        .padding(.bottom, theme.z(8))
    }

    private var chips: some View {
        let masked = engine.state.debate?.isMasked == true
        return AdaptiveScroll(.horizontal, snapshotAlignment: .leading) {
            HStack(spacing: theme.z(6)) {
                ForEach(sortedAgents) { agent in
                    AgentChip(agent: agent,
                              blindAlias: masked ? engine.state.debate?.alias(for: agent.id) : nil,
                              model: shortModelName(agent.model, models: controller.models(for: engine.state.spec.directory)),
                              activity: controller.activity(of: agent.id, in: engine),
                              isLead: engine.leadID == agent.id && engine.state.spec.mode != .solo,
                              leadLabel: (engine.state.runMode == .debate || engine.state.runMode == .compete) ? "Judge" : "Lead",
                              selected: selectedAgentID == agent.id,
                              onOpenTranscript: { selectedAgentID = agent.id },
                              onFilterAgent: onFilterAgent.map { cb in { cb(agent.id) } },
                              onJumpToLatest: onJumpToLatest.map { cb in { cb(agent.id) } }) {
                        selectedAgentID = selectedAgentID == agent.id ? nil : agent.id
                    }
                }
            }
            .padding(.vertical, theme.z(1))
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder private var switches: some View {
        if let filterOpen {
            BoardFilterToggle(isOpen: filterOpen, isActive: filterActive)
                .fixedSize()
        }
        if let follow {
            FollowToggle(isOn: follow)
                .fixedSize()
        }
    }

    @ViewBuilder private var tabs: some View {
        if availableTabs.count > 1 {
            RoomTabs(tab: $tab, tabs: availableTabs)
                .fixedSize()
        }
    }
}

struct AgentChip: View {
    let agent: AgentSpec
    var blindAlias: String?
    let model: String
    let activity: AgentActivity
    let isLead: Bool
    let leadLabel: String
    let selected: Bool
    var onOpenTranscript: (() -> Void)? = nil
    var onFilterAgent: (() -> Void)? = nil
    var onJumpToLatest: (() -> Void)? = nil
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let agentColor = blindAlias != nil ? theme.accent : Color(hexString: agent.colorHex)
        Button(action: action) {
            HStack(spacing: theme.z(6)) {
                if blindAlias != nil {
                    Image(systemName: "eye.slash")
                        .font(theme.font(size: 10, weight: .semibold))
                        .foregroundStyle(theme.accentSecondary)
                } else {
                    AgentDot(hex: agent.colorHex, size: 8)
                }
                Text(blindAlias ?? agent.name)
                    .font(theme.font(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                if blindAlias == nil {
                    Text(model)
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                }
                if isLead { RoomTag(text: leadLabel, color: theme.accent) }
                ActivityBadge(activity: activity, color: agentColor)
            }
            .padding(.horizontal, theme.z(10))
            .frame(height: theme.z(28))
            .background(
                RoundedRectangle(cornerRadius: theme.z(8), style: .continuous)
                    .fill(selected ? agentColor.opacity(theme.isDark ? 0.14 : 0.10) : (hovering ? theme.elevatedHover : theme.elevated))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.z(8), style: .continuous)
                    .strokeBorder(selected ? agentColor.opacity(0.8) : (activity == .waitingForPermission ? theme.warning.opacity(0.7) : theme.border), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .modifier(AgentChipMenu(name: blindAlias ?? agent.name, open: onOpenTranscript ?? action,
                                filter: onFilterAgent, jump: onJumpToLatest))
        .help("\(blindAlias ?? agent.name): \(activity.label). Click to see its session.")
        .accessibilityLabel("\(blindAlias ?? agent.name), \(blindAlias == nil ? model : "Hidden model"), \(activity.label)")
    }
}

/// An agent chip's menu on a secondary click, when the board offers more than opening the transcript: Open transcript,
/// Filter board to the agent, Jump to latest message.
private struct AgentChipMenu: ViewModifier {
    let name: String
    let open: () -> Void
    let filter: (() -> Void)?
    let jump: (() -> Void)?

    func body(content: Content) -> some View {
        if filter != nil || jump != nil {
            content.secondaryClickAppMenu("Agent menu", width: 240) {
                var items = [AppMenuItem(id: "open", title: "Open transcript", symbol: "text.bubble", action: open)]
                if let filter {
                    items.append(AppMenuItem(id: "filter", title: "Filter board to \(name)", symbol: "line.3.horizontal.decrease.circle",
                                             action: filter))
                }
                if let jump {
                    items.append(AppMenuItem(id: "jump", title: "Jump to latest message", symbol: "arrow.down.to.line", action: jump))
                }
                return [AppMenuSection(id: "agent", items: items)]
            }
        } else {
            content
        }
    }
}

/// Compact toggle button in `AgentChipRow` for opening and closing the board filter bar.
private struct BoardFilterToggle: View {
    @Binding var isOpen: Bool
    let isActive: Bool
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let highlighted = isOpen || isActive
        Button {
            withAnimation(.easeOut(duration: 0.14)) { isOpen.toggle() }
        } label: {
            HStack(spacing: theme.z(5)) {
                Image(systemName: isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(theme.font(size: 11.5))
                Text("Filter")
                    .font(theme.font(size: 12, weight: .medium))
                if isActive {
                    Circle()
                        .fill(theme.accent)
                        .frame(width: theme.z(5), height: theme.z(5))
                }
            }
            .foregroundStyle(isActive ? theme.accent : (highlighted || hovering ? theme.textPrimary : theme.textSecondary))
            .padding(.horizontal, theme.z(9))
            .frame(height: theme.z(26))
            .background(
                RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                    .fill(isActive ? theme.accent.opacity(0.13) : (highlighted ? theme.selection : (hovering ? theme.elevatedHover : theme.elevated)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                    .strokeBorder(isActive ? theme.accent.opacity(0.45) : theme.border)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(isOpen ? "Hide board filter" : "Filter board messages (Command-F)")
        .accessibilityLabel("Filter board")
        .accessibilityValue(isActive ? "Active" : (isOpen ? "Open" : "Off"))
    }
}

/// Compact filter bar below `AgentChipRow` for filtering room board messages by category, agent, or search text.
private struct RoomBoardFilterBar: View {
    @Binding var filter: RoomBoardFilter
    let agents: [AgentSpec]
    /// While a blind debate hides who is who, each agent's alias (`RoomEngine.maskedAliases`).
    var aliases: [UUID: String] = [:]
    let messages: [BoardMessage]
    let filteredCount: Int
    let focusToken: Int
    let onJumpToAgent: (UUID) -> Void
    let onClose: () -> Void
    @Environment(\.theme) private var theme
    @FocusState private var searchFocused: Bool

    var body: some View {
        let counts = RoomBoardFilter.messageCountsByAgent(in: messages)
        VStack(alignment: .leading, spacing: theme.z(7)) {
            HStack(spacing: theme.z(8)) {
                HStack(spacing: theme.z(6)) {
                    Image(systemName: "magnifyingglass")
                        .font(theme.font(size: 11))
                        .foregroundStyle(theme.textTertiary)
                    TextField("", text: $filter.query, prompt: Text("Filter board").foregroundStyle(theme.textTertiary))
                        .textFieldStyle(.plain)
                        .font(theme.font(size: 12))
                        .foregroundStyle(theme.textPrimary)
                        .focused($searchFocused)
                        .onExitCommand {
                            if !filter.query.isEmpty {
                                filter.query = ""
                            } else if !filter.isActive {
                                onClose()
                            } else {
                                searchFocused = false
                            }
                        }
                    if !filter.query.isEmpty {
                        Button {
                            filter.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(theme.font(size: 11))
                                .foregroundStyle(theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Clear search text")
                        .accessibilityLabel("Clear search text")
                    }
                }
                .padding(.horizontal, theme.z(8))
                .frame(height: theme.z(26))
                .frame(minWidth: theme.z(140), maxWidth: theme.z(240))
                .background(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).fill(theme.elevated))
                .overlay(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                    .strokeBorder(searchFocused ? theme.accent.opacity(0.55) : theme.border, lineWidth: 1))

                AdaptiveScroll(.horizontal, snapshotAlignment: .leading) {
                    HStack(spacing: theme.z(4)) {
                        ForEach(RoomBoardCategory.allCases) { category in
                            RoomFilterCategoryPill(
                                label: category.label,
                                selected: filter.category == category
                            ) {
                                filter.category = category
                            }
                        }
                    }
                }
                .scrollIndicators(.never)

                Spacer(minLength: theme.z(4))

                if filter.isActive {
                    Text("Showing \(filteredCount) of \(messages.count)")
                        .font(theme.font(size: 11.5).monospacedDigit())
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                        .fixedSize()
                    Button {
                        filter.clear()
                    } label: {
                        Text("Clear")
                            .font(theme.font(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.accent)
                            .padding(.horizontal, theme.z(7))
                            .frame(height: theme.z(22))
                            .background(RoundedRectangle(cornerRadius: theme.z(5), style: .continuous).fill(theme.accent.opacity(0.12)))
                    }
                    .buttonStyle(FilledHoverButtonStyle())
                    .fixedSize()
                    .help("Clear all board filters")
                } else {
                    IconButton("xmark", help: "Hide filter bar", size: 22, action: onClose)
                }
            }

            if !agents.isEmpty {
                AdaptiveScroll(.horizontal, snapshotAlignment: .leading) {
                    HStack(spacing: theme.z(5)) {
                        RoomFilterAgentAllPill(selected: filter.agentID == nil) {
                            filter.agentID = nil
                        }
                        ForEach(agents) { agent in
                            let count = counts[agent.id] ?? 0
                            RoomFilterAgentPill(
                                agent: agent,
                                alias: aliases[agent.id],
                                count: count,
                                selected: filter.agentID == agent.id,
                                onToggle: {
                                    filter.agentID = filter.agentID == agent.id ? nil : agent.id
                                },
                                onJump: count > 0 ? { onJumpToAgent(agent.id) } : nil
                            )
                        }
                    }
                    .padding(.vertical, theme.z(1))
                }
                .scrollIndicators(.never)
            }
        }
        .padding(.horizontal, theme.z(20))
        .padding(.bottom, theme.z(8))
        .onChange(of: focusToken) {
            searchFocused = true
        }
        .onAppear {
            if focusToken > 0 { searchFocused = true }
        }
    }
}

private struct RoomFilterCategoryPill: View {
    let label: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(theme.font(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? theme.textPrimary : (hovering ? theme.textPrimary : theme.textSecondary))
                .lineLimit(1)
                .padding(.horizontal, theme.z(8))
                .frame(height: theme.z(24))
                .background(
                    RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                        .fill(selected ? theme.selection : (hovering ? theme.hover : .clear))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                        .strokeBorder(selected ? theme.border : .clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
    }
}

private struct RoomFilterAgentAllPill: View {
    let selected: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("All agents")
                .font(theme.font(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? theme.textPrimary : (hovering ? theme.textPrimary : theme.textSecondary))
                .lineLimit(1)
                .padding(.horizontal, theme.z(8))
                .frame(height: theme.z(24))
                .background(
                    RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                        .fill(selected ? theme.selection : (hovering ? theme.elevatedHover : theme.elevated))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                        .strokeBorder(selected ? theme.accent.opacity(0.45) : theme.border, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
    }
}

private struct RoomFilterAgentPill: View {
    let agent: AgentSpec
    /// The blind debate alias, shown with the accent colour in place of the agent's name and colour.
    var alias: String?
    let count: Int
    let selected: Bool
    let onToggle: () -> Void
    let onJump: (() -> Void)?
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var jumpHovering = false

    var body: some View {
        let agentColor = alias != nil ? theme.accent : Color(hexString: agent.colorHex)
        let name = alias ?? agent.name
        HStack(spacing: theme.z(4)) {
            Button(action: onToggle) {
                HStack(spacing: theme.z(5)) {
                    if alias != nil {
                        Image(systemName: "eye.slash")
                            .font(theme.font(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.accentSecondary)
                    } else {
                        AgentDot(hex: agent.colorHex, size: 7)
                    }
                    Text(name)
                        .font(theme.font(size: 11.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Text("\(count)")
                        .font(theme.font(size: 10.5).monospacedDigit())
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(selected ? "Show all agents" : "Filter board to \(name)")

            if let onJump, selected || hovering {
                Button(action: onJump) {
                    Image(systemName: "arrow.down.to.line")
                        .font(theme.font(size: 9.5, weight: .semibold))
                        .foregroundStyle(jumpHovering ? theme.accent : theme.textSecondary)
                        .frame(width: theme.z(18), height: theme.z(18))
                        .background(
                            RoundedRectangle(cornerRadius: theme.z(4), style: .continuous)
                                .fill(jumpHovering ? theme.accent.opacity(0.14) : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { jumpHovering = $0 }
                .help("Jump to \(name)'s latest message")
                .accessibilityLabel("Jump to \(name)'s latest message")
            }
        }
        .padding(.leading, theme.z(8))
        .padding(.trailing, (onJump != nil && (selected || hovering)) ? theme.z(4) : theme.z(8))
        .frame(height: theme.z(24))
        .background(
            RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                .fill(selected ? agentColor.opacity(theme.isDark ? 0.16 : 0.11) : (hovering ? theme.elevatedHover : theme.elevated))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                .strokeBorder(selected ? agentColor.opacity(0.7) : theme.border, lineWidth: 1)
        )
        .fixedSize()
        .onHover { hovering = $0 }
    }
}

/// Dynamic room tab bar (Board, Lanes, Pieces, Rounds, Compare).
private struct RoomTabs: View {
    @Binding var tab: RoomTab
    let tabs: [RoomTab]
    @Environment(\.theme) private var theme
    @State private var hoveredTab: RoomTab?

    var body: some View {
        HStack(spacing: theme.z(2)) {
            ForEach(tabs, id: \.self) { value in
                item(value.title, value)
            }
        }
        .padding(theme.z(2))
        .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).strokeBorder(theme.border))
    }

    private func item(_ title: String, _ value: RoomTab) -> some View {
        let selected = tab == value
        let hovered = hoveredTab == value
        return Button { tab = value } label: {
            Text(title)
                .font(theme.font(size: 12, weight: .medium))
                .foregroundStyle(selected || hovered ? theme.textPrimary : theme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, theme.z(10))
                .frame(height: theme.z(22))
                .background(
                    RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                        .fill(selected ? theme.raisedSelection : (hovered ? theme.raisedHover : .clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredTab = $0 ? value : (hoveredTab == value ? nil : hoveredTab) }
        .animation(.easeOut(duration: 0.12), value: hoveredTab)
    }
}

// MARK: - Composer

/// Message box for the room: to everyone, or one agent (chip or a leading @name).
struct RoomComposer: View {
    let engine: RoomEngine
    let models: [ModelInfo]
    @Binding var draft: String
    @Binding var recipients: [UUID]
    @Binding var isPrivate: Bool
    var snapshotDraft: String?
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @Environment(\.interactionStore) private var store
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(10)) {
            if !mentions.isEmpty { mentionRow }
            textArea
            HStack(spacing: theme.z(6)) {
                ChoiceChip(title: recipientTitle, dotHex: recipientDot, bordered: false,
                           options: recipientOptions, selection: recipients.first) { id in
                    recipients = id.map { [$0] } ?? []
                    if recipients.isEmpty { isPrivate = false }
                }
                .help("Who gets the message. You can also start it with @name or @all.")
                if recipients.count == 1 {
                    Button {
                        isPrivate.toggle()
                    } label: {
                        HStack(spacing: theme.z(4)) {
                            Image(systemName: isPrivate ? "lock.fill" : "lock.open")
                                .font(theme.font(size: 10.5))
                            Text(isPrivate ? "Private" : "Shared")
                                .font(theme.font(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(isPrivate ? theme.accentSecondary : theme.textTertiary)
                        .padding(.horizontal, theme.z(8))
                        .frame(height: theme.z(24))
                        .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                            .fill(isPrivate ? theme.accentSecondary.opacity(0.14) : theme.hover))
                        .overlay(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                            .strokeBorder(isPrivate ? theme.accentSecondary.opacity(0.45) : .clear))
                    }
                    .buttonStyle(.plain)
                    .help(isPrivate ? "Only this agent sees the message" : "Visible to other agents on the room board")
                }
                Spacer(minLength: 8)
                sendButton
            }
        }
        .padding(.horizontal, theme.z(14))
        .padding(.top, theme.z(12))
        .padding(.bottom, theme.z(10))
        .background(RoundedRectangle(cornerRadius: theme.z(16), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(16), style: .continuous).strokeBorder(focused ? theme.accent.opacity(0.5) : theme.border, lineWidth: 1))
        .shadow(color: .black.opacity(theme.isDark ? 0.25 : 0.06), radius: theme.z(10), y: theme.z(3))
    }

    private var startsRun: Bool {
        recipients.isEmpty && [.idle, .finished, .stopped].contains(engine.state.phase) && !engine.state.isPaused
    }

    private var placeholder: String {
        if startsRun {
            return engine.state.spec.mode == .debate ? "Ask the room a question" : "Give the room a task"
        }
        if let id = recipients.first, let agent = engine.agent(id) { return "Message \(engine.maskedAlias(for: id) ?? agent.name)" }
        return "Message the room, or start with @name for one agent"
    }

    @ViewBuilder private var textArea: some View {
        let text = snapshotDraft ?? draft
        if isSnapshot {
            Text(text.isEmpty ? placeholder : text)
                .font(theme.font(size: 14))
                .foregroundStyle(text.isEmpty ? theme.textTertiary : theme.textPrimary)
                .padding(.top, theme.z(2))
                .frame(maxWidth: .infinity, minHeight: theme.z(22), alignment: .topLeading)
        } else {
            TextField("", text: $draft, prompt: Text(placeholder).foregroundStyle(theme.textTertiary), axis: .vertical)
                .textFieldStyle(.plain)
                .font(theme.font(size: 14))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1...10)
                .focused($focused)
                .onSubmit(send)
                // Shift-Tab may come as Tab with Shift or as the back-tab character.
                .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { press in
                    if press.modifiers.contains(.shift) || press.key == KeyEquivalent("\u{19}") {
                        cycleMode()
                        return .handled
                    }
                    guard let first = mentions.first else { return .ignored }
                    complete(first.name)
                    return .handled
                }
                .padding(.top, theme.z(2))
        }
    }

    // MARK: @name completion

    /// Agents (and "all") matching an `@` typed at the start of the message, before the first space.
    private var mentions: [(name: String, colorHex: String?)] {
        let text = snapshotDraft ?? draft
        guard recipients.isEmpty, text.hasPrefix("@"), !text.contains(where: \.isWhitespace) else { return [] }
        let query = text.dropFirst().lowercased()
        // While a blind debate hides who is who, names are not offered: the recipient chip picks agents by alias.
        let named = engine.maskedAliases.isEmpty ? engine.agents : []
        var out: [(String, String?)] = named
            .filter { query.isEmpty || $0.name.lowercased().hasPrefix(query) }
            .map { ($0.name, $0.colorHex) }
        if engine.agents.count > 1, query.isEmpty || "all".hasPrefix(query) { out.append(("all", nil)) }
        if out.count == 1, out[0].0.lowercased() == query { return [] }
        return out
    }

    private var mentionRow: some View {
        HStack(spacing: theme.z(6)) {
            ForEach(Array(mentions.enumerated()), id: \.offset) { index, mention in
                Button { complete(mention.name) } label: {
                    HStack(spacing: theme.z(5)) {
                        if let hex = mention.colorHex { AgentDot(hex: hex, size: 7) }
                        Text("@" + mention.name)
                            .font(theme.font(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                    }
                    .padding(.horizontal, theme.z(8))
                    .frame(height: theme.z(24))
                    .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                        .fill(index == 0 ? theme.raisedSelection : theme.raisedFill))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(mention.name == "all" ? "Message every agent" : "Message only \(mention.name)")
            }
            Text("Tab to complete")
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.textTertiary)
                .padding(.leading, theme.z(4))
            Spacer(minLength: 0)
        }
    }

    private func complete(_ name: String) {
        draft = "@\(name) "
        focused = true
    }

    private var recipientTitle: String {
        guard let id = recipients.first, let agent = engine.agent(id) else { return "To everyone" }
        return "To \(engine.maskedAlias(for: id) ?? agent.name)"
    }

    private var recipientDot: String? {
        guard let id = recipients.first, engine.maskedAlias(for: id) == nil else { return nil }
        return engine.agent(id)?.colorHex
    }

    /// While a blind debate hides who is who: aliases in alias order, with no model or colour.
    private var recipientOptions: [(value: UUID?, title: String, detail: String?, dotHex: String?, enabled: Bool)] {
        let aliases = engine.maskedAliases
        let agents: [(value: UUID?, title: String, detail: String?, dotHex: String?, enabled: Bool)] = engine.listedAgents.map { agent in
            if let alias = aliases[agent.id] { return (agent.id, alias, nil, nil, true) }
            return (agent.id, agent.name, shortModelName(agent.model, models: models), agent.colorHex, true)
        }
        return [(nil, "Everyone", nil, nil, true)] + agents
    }

    /// Shift-Tab: the next permission mode for every agent, as in a session's message box (rooms leave out Plan mode).
    private func cycleMode() {
        let modes = PermissionMode.allCases.filter { $0 != .plan }
        let index = modes.firstIndex(of: engine.state.spec.permissionMode) ?? -1
        let next = modes[(index + 1) % modes.count]
        let store = store
        Task {
            await engine.setPermissionMode(next) { sessionID, mode in
                // Only a session the store knows: for any other it would change the selected one.
                guard let store, store.session(sessionID) != nil else { return false }
                await store.setPermissionMode(mode, for: sessionID)
                return true
            }
        }
    }

    private var sendButton: some View {
        let hasText = canSend
        return Button(action: send) {
            Image(systemName: "arrow.up")
                .font(theme.font(size: 13, weight: .bold))
                .foregroundStyle(hasText ? theme.onAccent : theme.textTertiary)
                .frame(width: theme.z(30), height: theme.z(30))
                .background(Circle().fill(hasText ? theme.accent : theme.hover))
        }
        .buttonStyle(.plain)
        .disabled(!hasText)
        .help(startsRun ? "Start the run (Return)" : "Send (Return)")
        .accessibilityLabel("Send")
    }

    /// Some text beyond a bare `@name`.
    private var canSend: Bool {
        let text = (snapshotDraft ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && !(text.hasPrefix("@") && !text.contains(where: \.isWhitespace))
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        let to = recipients
        let privateFlag = to.count == 1 && isPrivate
        draft = ""
        // `/goal <condition>`, `/goal stop` and `/goal` are the room's own command.
        if let command = SlashCommands.parse(text), command.name.lowercased() == "goal" {
            Task { await engine.runGoalCommand(command.arguments) }
            return
        }
        Task { await engine.send(text, to: to, isPrivate: privateFlag) }
    }
}

/// Under the composer: room spend and the permission mode, which opens the same mode menu as a session's composer.
struct RoomStatusLine: View {
    let engine: RoomEngine
    @Environment(\.theme) private var theme
    @Environment(\.interactionStore) private var store
    @State private var showModeMenu = false

    var body: some View {
        let state = engine.state
        let usage = state.totalUsage
        HStack(spacing: theme.z(12)) {
            HStack(spacing: theme.z(5)) {
                Image(systemName: "chart.bar").font(theme.font(size: 10.5))
                Text("\(Format.usd(usage.costUSD))  \(Format.tokens(usage.inputTokens + usage.outputTokens)) tokens")
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .help("Spend across the room's agents")
            Spacer(minLength: theme.z(8))
            ComposerChip(symbol: state.spec.permissionMode.symbolName, title: state.spec.permissionMode.label,
                         tint: state.spec.permissionMode.isDangerous ? theme.danger : nil) {
                showModeMenu.toggle()
            }
            .fixedSize()
            .help("Permission mode for every agent in the room")
            .popover(isPresented: $showModeMenu, arrowEdge: .top) {
                ModeMenuContent(current: state.spec.permissionMode,
                                planSupport: .unsupported(reason: "Rooms plan through their own run, not Plan mode")) { mode in
                    showModeMenu = false
                    Task {
                        await engine.setPermissionMode(mode) { sessionID, mode in
                            // Only a session the store knows: for any other it would change the selected one.
                            guard let store, store.session(sessionID) != nil else { return false }
                            await store.setPermissionMode(mode, for: sessionID)
                            return true
                        }
                    }
                }
                .ensembleTheme()
            }
        }
        .font(theme.font(size: 11.5))
        .foregroundStyle(theme.textTertiary)
        .padding(.horizontal, theme.z(10))
        .frame(height: theme.z(30))
    }
}

/// Why the room is paused, with Resume.
struct PauseBanner: View {
    let reason: String
    let resume: () -> Void
    @Environment(\.theme) private var theme
    @State private var resumeHovered = false

    var body: some View {
        HStack(spacing: theme.z(8)) {
            Image(systemName: "pause.circle.fill")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.warning)
            Text(reason)
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(action: resume) {
                Text("Resume")
                    .font(theme.font(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, theme.z(8))
                    .padding(.vertical, theme.z(4))
                    .background(
                        RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                            .fill(resumeHovered ? theme.accent.opacity(theme.isDark ? 0.18 : 0.12) : .clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { resumeHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: resumeHovered)
        }
        .padding(.horizontal, theme.z(12))
        .padding(.vertical, theme.z(8))
        .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.warning.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).strokeBorder(theme.warning.opacity(0.3)))
    }
}

/// One line above the Summary tab: what it leaves out, and the way to everything.
struct RoomSummaryCaption: View {
    let openBoard: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(8)) {
            Text("Your messages, plans, decisions and each agent's last word per turn.")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textTertiary)
                .lineLimit(2)
            Spacer(minLength: theme.z(8))
            Button("Show every message", action: openBoard)
                .buttonStyle(SecondaryButtonStyle())
                .fixedSize()
        }
    }
}
