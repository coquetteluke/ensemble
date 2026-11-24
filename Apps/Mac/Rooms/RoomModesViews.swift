import SwiftUI
import EnsembleKit

// MARK: - Live multi-agent lanes (parallel columns)

/// Live side-by-side columns for every agent in the room: status, current step, live streaming output,
/// recent transcript activity, and spend. Clicking a column opens that agent's full session.
struct RoomLanesView: View {
    let controller: RoomsController
    let engine: RoomEngine
    let models: [ModelInfo]
    @Binding var selectedAgentID: UUID?
    @Environment(\.theme) private var theme

    var body: some View {
        let state = engine.state
        let activityMap = Dictionary(engine.agents.map { ($0.id, controller.activity(of: $0.id, in: engine)) },
                                     uniquingKeysWith: { a, _ in a })
        let members = RoomSwarm.members(state, activity: activityMap)
        let masked = state.debate?.isMasked == true
        let orderedMembers: [RoomMember] = masked
            ? members.sorted { (state.debate?.alias(for: $0.agent.id) ?? "") < (state.debate?.alias(for: $1.agent.id) ?? "") }
            : members

        AdaptiveScroll(.horizontal, snapshotAlignment: .leading) {
            HStack(alignment: .top, spacing: theme.z(12)) {
                ForEach(orderedMembers) { member in
                    AgentLaneColumn(
                        controller: controller,
                        engine: engine,
                        member: member,
                        models: models,
                        blindAlias: masked ? state.debate?.alias(for: member.agent.id) : nil,
                        isSelected: selectedAgentID == member.agent.id
                    ) {
                        selectedAgentID = selectedAgentID == member.agent.id ? nil : member.agent.id
                    }
                    .frame(width: theme.z(310))
                }
            }
            .padding(.horizontal, theme.z(20))
            .padding(.vertical, theme.z(12))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct AgentLaneColumn: View {
    let controller: RoomsController
    let engine: RoomEngine
    let member: RoomMember
    let models: [ModelInfo]
    let blindAlias: String?
    let isSelected: Bool
    let onSelect: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        let agent = member.agent
        let color = blindAlias != nil ? theme.accent : Color(hexString: agent.colorHex)
        let live = controller.liveText(of: agent.id, in: engine)
        let spent = engine.state.usage[agent.id]?.costUSD ?? 0
        let boardPosts = engine.state.board.filter {
            if case .agent(let senderID) = $0.from { return senderID == agent.id }
            return false
        }
        let sid = engine.sessionID(for: agent.id)
        let transcript = sid.flatMap { controller.transcripts[$0] }

        VStack(alignment: .leading, spacing: theme.z(0)) {
            // Header
            VStack(alignment: .leading, spacing: theme.z(5)) {
                HStack(spacing: theme.z(7)) {
                    if blindAlias != nil {
                        Image(systemName: "eye.slash")
                            .font(theme.font(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.accentSecondary)
                    } else {
                        AgentDot(hex: agent.colorHex, size: 9)
                    }
                    Text(blindAlias ?? agent.name)
                        .font(theme.font(size: 13, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    if engine.state.spec.mode != .solo {
                        RoomTag(text: member.role.label, color: [.lead, .judge].contains(member.role) ? theme.accent : nil)
                    }
                    Spacer(minLength: 4)
                    MemberStateBadge(state: member.state, agentColor: color)
                }
                HStack(spacing: theme.z(6)) {
                    Text(blindAlias != nil ? "Hidden model" : shortModelName(agent.model, models: models))
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Format.usd(spent))
                        .font(theme.font(size: 11.5).monospacedDigit())
                        .foregroundStyle(theme.textTertiary)
                }
                if let step = member.step {
                    Text(step)
                        .font(theme.font(size: 12))
                        .foregroundStyle(member.state == .waitingOnYou ? theme.warning : theme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(theme.z(12))
            .background(theme.elevated)
            .overlay(alignment: .top) {
                UnevenRoundedRectangle(topLeadingRadius: theme.z(11), topTrailingRadius: theme.z(11), style: .continuous)
                    .fill(color)
                    .frame(height: theme.z(3))
            }

            HLine()

            // Live stream + board posts + recent tools
            AdaptiveScroll(.vertical, snapshotAlignment: .bottom) {
                VStack(alignment: .leading, spacing: theme.z(10)) {
                    if let live, !live.isEmpty {
                        VStack(alignment: .leading, spacing: theme.z(5)) {
                            HStack(spacing: theme.z(5)) {
                                Spinner(size: 9, color: color)
                                Text("Streaming")
                                    .font(theme.font(size: 11, weight: .semibold))
                                    .foregroundStyle(color)
                            }
                            MarkdownView(live, fontSize: 12.5, textColor: theme.textPrimary)
                        }
                        .padding(theme.z(10))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(color.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).strokeBorder(color.opacity(0.28)))
                    }

                    if let transcript, transcript.loaded, !transcript.items.isEmpty {
                        let recentTools = transcript.items.compactMap { item -> ToolCallInfo? in
                            if case .tool(let t) = item { return t }
                            return nil
                        }.suffix(4)
                        if !recentTools.isEmpty {
                            VStack(alignment: .leading, spacing: theme.z(4)) {
                                Text("Recent tools")
                                    .font(theme.font(size: 11, weight: .semibold))
                                    .foregroundStyle(theme.textTertiary)
                                ForEach(Array(recentTools), id: \.id) { tool in
                                    HStack(spacing: theme.z(6)) {
                                        Circle()
                                            .fill(tool.status == .running ? theme.accent : (tool.status == .failed ? theme.danger : theme.success))
                                            .frame(width: theme.z(5), height: theme.z(5))
                                        Text(tool.title.isEmpty ? tool.name : tool.title)
                                            .font(theme.font(size: 11.5))
                                            .foregroundStyle(theme.textSecondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                            }
                            .padding(theme.z(9))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.codeBackground))
                        }
                    }

                    if boardPosts.isEmpty && live == nil {
                        Text("No updates on the board yet.")
                            .font(theme.font(size: 12))
                            .foregroundStyle(theme.textTertiary)
                            .padding(.vertical, theme.z(10))
                    } else {
                        ForEach(boardPosts.suffix(6)) { post in
                            VStack(alignment: .leading, spacing: theme.z(4)) {
                                if let tag = post.kind.tag {
                                    RoomTag(text: tag, color: post.kind == .verdict ? theme.accent : nil)
                                }
                                MarkdownView(post.text, fontSize: 12.5, textColor: theme.textPrimary)
                            }
                            .padding(theme.z(10))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.elevated.opacity(0.65)))
                            .overlay(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).strokeBorder(theme.border.opacity(0.75)))
                        }
                    }
                }
                .padding(theme.z(10))
            }
            .frame(maxHeight: .infinity)

            HLine()

            Button(action: onSelect) {
                HStack(spacing: theme.z(5)) {
                    Image(systemName: "text.alignleft")
                        .font(theme.font(size: 10.5))
                    Text(isSelected ? "Hide full transcript" : "Inspect full transcript")
                        .font(theme.font(size: 11.5, weight: .medium))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(theme.font(size: 9, weight: .semibold))
                }
                .foregroundStyle(isSelected ? theme.accent : theme.textSecondary)
                .padding(.horizontal, theme.z(12))
                .frame(height: theme.z(32))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(theme.elevated.opacity(0.5))
        }
        .background(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous).fill(theme.background))
        .overlay(
            RoundedRectangle(cornerRadius: theme.z(11), style: .continuous)
                .strokeBorder(isSelected ? color.opacity(0.85) : theme.border, lineWidth: isSelected ? 1.5 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous))
        .task(id: sid) {
            if let sid { _ = controller.transcript(for: sid, agentID: agent.id) }
        }
    }
}

// MARK: - Team Pieces Kanban board

/// Kanban view of a Team room's assignments across workflow stages.
struct RoomPiecesKanbanView: View {
    let engine: RoomEngine
    let models: [ModelInfo]
    @Binding var selectedAgentID: UUID?
    @Environment(\.theme) private var theme

    private struct Stage: Identifiable {
        let id: String
        let title: String
        let statuses: [AssignmentStatus]
        let symbol: String
    }

    private var stages: [Stage] {
        [
            Stage(id: "queue", title: "Queued", statuses: [.pending], symbol: "clock"),
            Stage(id: "working", title: "Building", statuses: [.working], symbol: "hammer"),
            Stage(id: "review", title: "In review", statuses: [.inReview, .changesRequested], symbol: "eye"),
            Stage(id: "done", title: "Approved & merged", statuses: [.approved, .merged, .dropped], symbol: "checkmark.circle")
        ]
    }

    var body: some View {
        let assignments = engine.state.assignments
        if assignments.isEmpty {
            VStack(spacing: theme.z(8)) {
                Image(systemName: "rectangle.3.group")
                    .font(theme.font(size: 20))
                    .foregroundStyle(theme.textTertiary)
                Text("No pieces planned yet")
                    .font(theme.font(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("Once the lead splits the task, each agent's piece appears here.")
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            AdaptiveScroll(.horizontal, snapshotAlignment: .leading) {
                HStack(alignment: .top, spacing: theme.z(12)) {
                    ForEach(stages) { stage in
                        let items = assignments.filter { stage.statuses.contains($0.status) }
                        VStack(alignment: .leading, spacing: theme.z(8)) {
                            HStack(spacing: theme.z(6)) {
                                Image(systemName: stage.symbol)
                                    .font(theme.font(size: 11, weight: .semibold))
                                    .foregroundStyle(theme.textSecondary)
                                Text(stage.title)
                                    .font(theme.font(size: 12.5, weight: .semibold))
                                    .foregroundStyle(theme.textPrimary)
                                Spacer(minLength: 4)
                                Text("\(items.count)")
                                    .font(theme.font(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(theme.textTertiary)
                                    .padding(.horizontal, theme.z(6))
                                    .frame(height: theme.z(18))
                                    .background(Capsule().fill(theme.hover))
                            }
                            .padding(.horizontal, theme.z(4))

                            AdaptiveScroll(.vertical) {
                                VStack(spacing: theme.z(8)) {
                                    if items.isEmpty {
                                        Text("Empty")
                                            .font(theme.font(size: 12))
                                            .foregroundStyle(theme.textTertiary)
                                            .frame(maxWidth: .infinity, alignment: .center)
                                            .padding(.vertical, theme.z(18))
                                    } else {
                                        ForEach(items) { item in
                                            pieceCard(item)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(theme.z(10))
                        .frame(width: theme.z(260))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous).fill(theme.elevated.opacity(0.55)))
                        .overlay(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous).strokeBorder(theme.border.opacity(0.75)))
                    }
                }
                .padding(.horizontal, theme.z(20))
                .padding(.vertical, theme.z(12))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func pieceCard(_ assignment: Assignment) -> some View {
        let owner = engine.agent(assignment.agentID)
        let reviewer = assignment.reviewerID.flatMap { engine.agent($0) }
        return Button {
            selectedAgentID = assignment.agentID
        } label: {
            VStack(alignment: .leading, spacing: theme.z(7)) {
                HStack(spacing: theme.z(6)) {
                    if let owner { AgentDot(hex: owner.colorHex, size: 8) }
                    Text(owner?.name ?? "Agent")
                        .font(theme.font(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Spacer(minLength: 4)
                    RoomTag(text: assignment.status.label, color: assignment.status.color(theme))
                }
                Text(assignment.task)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                if let reviewer {
                    HStack(spacing: theme.z(5)) {
                        Image(systemName: "eye")
                            .font(theme.font(size: 10))
                            .foregroundStyle(theme.textTertiary)
                        AgentDot(hex: reviewer.colorHex, size: 6)
                        Text("Reviewed by \(reviewer.name)")
                            .font(theme.font(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
                if !assignment.changedFiles.isEmpty || assignment.fixRounds > 0 {
                    HStack(spacing: theme.z(8)) {
                        if !assignment.changedFiles.isEmpty {
                            Text("\(assignment.changedFiles.count) \(assignment.changedFiles.count == 1 ? "file" : "files")")
                        }
                        if assignment.fixRounds > 0 {
                            Text("Fix \(assignment.fixRounds)/\(RoomEngine.maxFixRounds)")
                        }
                    }
                    .font(theme.font(size: 11).monospacedDigit())
                    .foregroundStyle(theme.textTertiary)
                }
            }
            .padding(theme.z(10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.z(9), style: .continuous).fill(theme.elevated))
            .overlay(RoundedRectangle(cornerRadius: theme.z(9), style: .continuous)
                .strokeBorder(selectedAgentID == assignment.agentID ? theme.accent.opacity(0.8) : theme.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Compete (Best-of-N) side-by-side comparison

/// Side-by-side cards comparing every contestant's attempt in a Compete room, with one-click winner selection.
struct RoomCompeteCompareView: View {
    let controller: RoomsController
    let engine: RoomEngine
    let models: [ModelInfo]
    @Binding var selectedAgentID: UUID?
    @Environment(\.theme) private var theme

    var body: some View {
        let state = engine.state
        if let compete = state.compete {
            VStack(alignment: .leading, spacing: theme.z(16)) {
                VStack(alignment: .leading, spacing: theme.z(4)) {
                    Text("Task")
                        .font(theme.font(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.textTertiary)
                    Text(compete.task)
                        .font(theme.font(size: 15, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .selectableText()
                }

                if let recID = compete.recommendedWinnerID, let rec = engine.agent(recID) {
                    HStack(alignment: .top, spacing: theme.z(8)) {
                        Image(systemName: "sparkles")
                            .font(theme.font(size: 12))
                            .foregroundStyle(theme.accentSecondary)
                            .padding(.top, theme.z(2))
                        VStack(alignment: .leading, spacing: theme.z(2)) {
                            HStack(spacing: theme.z(5)) {
                                Text("Judge recommends")
                                    .font(theme.font(size: 12.5, weight: .semibold))
                                    .foregroundStyle(theme.textPrimary)
                                AgentDot(hex: rec.colorHex, size: 7)
                                Text(rec.name)
                                    .font(theme.font(size: 12.5, weight: .semibold))
                                    .foregroundStyle(theme.textPrimary)
                            }
                            if let reason = compete.recommendationReason, !reason.isEmpty {
                                Text(reason)
                                    .font(theme.font(size: 12.5))
                                    .foregroundStyle(theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(theme.z(12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.accentSecondary.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).strokeBorder(theme.accentSecondary.opacity(0.3)))
                }

                let columns = [GridItem(.adaptive(minimum: theme.z(300)), spacing: theme.z(12), alignment: .top)]
                LazyVGrid(columns: columns, spacing: theme.z(12)) {
                    ForEach(compete.attempts) { attempt in
                        attemptCard(attempt, compete: compete)
                    }
                }
            }
        } else {
            Text("Give the room a task to start a head-to-head Compete run.")
                .font(theme.font(size: 13))
                .foregroundStyle(theme.textTertiary)
        }
    }

    private func attemptCard(_ attempt: CompeteAttempt, compete: CompeteState) -> some View {
        let agent = engine.agent(attempt.agentID)
        let color = agent.map { Color(hexString: $0.colorHex) } ?? theme.accent
        let isWinner = compete.chosenWinnerID == attempt.agentID
        let isRec = compete.recommendedWinnerID == attempt.agentID
        let cost = engine.state.usage[attempt.agentID]?.costUSD ?? 0
        let live = controller.liveText(of: attempt.agentID, in: engine)
        let canPick = compete.chosenWinnerID == nil && attempt.status == .approved

        return VStack(alignment: .leading, spacing: theme.z(10)) {
            HStack(spacing: theme.z(7)) {
                AgentHeader(agent: agent, models: models)
                Spacer(minLength: 4)
                if isWinner {
                    RoomTag(text: "Winner", color: theme.success)
                } else if isRec {
                    RoomTag(text: "Recommended", color: theme.accentSecondary)
                } else {
                    RoomTag(text: attempt.status.label, color: attempt.status.color(theme))
                }
            }

            HStack(spacing: theme.z(12)) {
                Label("\(attempt.changedFiles.count) \(attempt.changedFiles.count == 1 ? "file" : "files")", systemImage: "doc")
                if let sec = attempt.durationSeconds {
                    Label(CompeteWinnerCard.formatDuration(sec), systemImage: "clock")
                }
                Label(Format.usd(cost), systemImage: "chart.bar")
            }
            .font(theme.font(size: 11.5).monospacedDigit())
            .foregroundStyle(theme.textTertiary)

            if let summary = attempt.summary, !summary.isEmpty {
                MarkdownView(summary, fontSize: 13, textColor: theme.textPrimary)
            } else if let live, !live.isEmpty {
                MarkdownView(live, fontSize: 13, textColor: theme.textSecondary)
            } else if attempt.status == .working {
                HStack(spacing: theme.z(6)) {
                    Spinner(size: 10, color: color)
                    Text("Building solution...")
                        .font(theme.font(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                }
            } else {
                Text("No summary recorded.")
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textTertiary)
            }

            if !attempt.changedFiles.isEmpty {
                VStack(alignment: .leading, spacing: theme.z(3)) {
                    Text("Changed files")
                        .font(theme.font(size: 11, weight: .semibold))
                        .foregroundStyle(theme.textTertiary)
                    ForEach(attempt.changedFiles.prefix(6), id: \.self) { path in
                        Text(path)
                            .font(theme.font(size: 11.5, design: .monospaced))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if attempt.changedFiles.count > 6 {
                        Text("+\(attempt.changedFiles.count - 6) more")
                            .font(theme.font(size: 11))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
                .padding(theme.z(9))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.codeBackground))
            }

            HStack(spacing: theme.z(8)) {
                if canPick, let agent {
                    Button("Use this one") {
                        Task { await engine.pickCompeteWinner(agent.id, models: models) }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                Button("Inspect transcript") {
                    selectedAgentID = attempt.agentID
                }
                .buttonStyle(SecondaryButtonStyle())
                Spacer(minLength: 0)
            }
        }
        .padding(theme.z(14))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous)
            .fill(isWinner ? theme.success.opacity(0.07) : theme.elevated))
        .overlay(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: theme.z(11), topTrailingRadius: theme.z(11), style: .continuous)
                .fill(isWinner ? theme.success : color)
                .frame(height: theme.z(3))
        }
        .overlay(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous)
            .strokeBorder(isWinner ? theme.success.opacity(0.55) : (isRec ? theme.accentSecondary.opacity(0.55) : theme.border), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous))
    }
}

// MARK: - Structured Run Walkthrough Card

/// End-of-run summary artifact for completed Team and Compete runs: deliverables, files touched, and spend breakdown.
struct RoomWalkthroughCard: View {
    let engine: RoomEngine
    let models: [ModelInfo]
    @Environment(\.theme) private var theme

    var body: some View {
        let state = engine.state
        if state.phase == .finished && (shouldShowTeam(state) || shouldShowCompete(state)) {
            RoomCard(accent: theme.accentSecondary) {
                HStack(spacing: theme.z(8)) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(theme.font(size: 13, weight: .semibold))
                        .foregroundStyle(theme.accentSecondary)
                    Text("Run walkthrough")
                        .font(theme.font(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Spacer(minLength: 8)
                    Text("\(Format.usd(state.totalUsage.costUSD)) total")
                        .font(theme.font(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(theme.textTertiary)
                }

                if state.runMode == .team {
                    let merged = state.assignments.filter { [.approved, .merged].contains($0.status) }
                    let allFiles = Array(Set(state.assignments.flatMap(\.changedFiles))).sorted()
                    VStack(alignment: .leading, spacing: theme.z(6)) {
                        ForEach(state.assignments) { item in
                            if let owner = engine.agent(item.agentID) {
                                HStack(alignment: .firstTextBaseline, spacing: theme.z(7)) {
                                    AgentDot(hex: owner.colorHex, size: 7)
                                    Text(owner.name)
                                        .font(theme.font(size: 12.5, weight: .semibold))
                                        .foregroundStyle(theme.textPrimary)
                                    Text(item.task)
                                        .font(theme.font(size: 12.5))
                                        .foregroundStyle(theme.textSecondary)
                                        .lineLimit(2)
                                    Spacer(minLength: 4)
                                    RoomTag(text: item.status.label, color: item.status.color(theme))
                                }
                            }
                        }
                    }
                    HStack(spacing: theme.z(14)) {
                        Text("\(merged.count) of \(state.assignments.count) pieces complete")
                        if !allFiles.isEmpty {
                            Text("\(allFiles.count) \(allFiles.count == 1 ? "file" : "files") modified")
                        }
                    }
                    .font(theme.font(size: 11.5).monospacedDigit())
                    .foregroundStyle(theme.textTertiary)
                } else if state.runMode == .compete, let compete = state.compete,
                          let winID = compete.chosenWinnerID, let winner = engine.agent(winID),
                          let attempt = compete.attempts.first(where: { $0.agentID == winID }) {
                    HStack(spacing: theme.z(7)) {
                        Image(systemName: "trophy.fill")
                            .font(theme.font(size: 11))
                            .foregroundStyle(theme.warning)
                        AgentDot(hex: winner.colorHex, size: 8)
                        Text("\(winner.name) (\(shortModelName(winner.model, models: models))) won")
                            .font(theme.font(size: 13, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Spacer(minLength: 4)
                        Text("\(attempt.changedFiles.count) \(attempt.changedFiles.count == 1 ? "file" : "files")")
                            .font(theme.font(size: 11.5).monospacedDigit())
                            .foregroundStyle(theme.textTertiary)
                    }
                    if let summary = attempt.summary, !summary.isEmpty {
                        MarkdownView(summary, fontSize: 13, textColor: theme.textSecondary)
                    }
                }
            }
        }
    }

    private func shouldShowTeam(_ state: RoomState) -> Bool {
        state.runMode == .team && !state.assignments.isEmpty
    }

    private func shouldShowCompete(_ state: RoomState) -> Bool {
        state.runMode == .compete && state.compete?.chosenWinnerID != nil
    }
}
