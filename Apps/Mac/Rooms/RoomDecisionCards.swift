import SwiftUI
import EnsembleKit

/// The card for whatever the room is waiting on the user for, plus the verdict card after a debate.
struct RoomDecisionArea: View {
    let engine: RoomEngine
    let models: [ModelInfo]
    var onOpenCompare: (() -> Void)?
    @Environment(\.theme) private var theme

    var body: some View {
        let state = engine.state
        VStack(alignment: .leading, spacing: theme.z(12)) {
            switch state.pendingDecision {
            case .approvePlan?:
                PlanApprovalCard(engine: engine)
            case .writePlan?:
                WritePlanCard(engine: engine)
            case .reviewStalemate(let agentID)?:
                ReviewStalemateCard(engine: engine, authorID: agentID)
            case .takeover(let agentID)?:
                TakeoverCard(engine: engine, agentID: agentID)
            case .judge?:
                JudgeCard(engine: engine)
            case .mergeConflict(let agentID, let files)?:
                MergeConflictCard(engine: engine, agentID: agentID, files: files)
            case .pickWinner?:
                CompeteWinnerCard(engine: engine, models: models, onOpenCompare: onOpenCompare)
            case nil:
                EmptyView()
            }
            if state.phase == .verdict, let verdict = state.debate?.verdict {
                VerdictCard(engine: engine, verdict: verdict, models: models, actionable: true)
            }
        }
    }
}

/// Card title row: icon, title, and who it is about.
private struct DecisionHeader: View {
    let symbol: String
    let title: String
    var agent: AgentSpec?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(8)) {
            Image(systemName: symbol)
                .font(theme.font(size: 12, weight: .medium))
                .foregroundStyle(theme.accent)
            Text(title)
                .font(theme.font(size: 13, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let agent {
                HStack(spacing: theme.z(5)) {
                    AgentDot(hex: agent.colorHex, size: 7)
                    Text(agent.name)
                }
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
            }
        }
    }
}

/// Team in Ask or Accept-edits mode: approve, edit or redo the lead's plan.
struct PlanApprovalCard: View {
    let engine: RoomEngine
    @Environment(\.theme) private var theme
    @State private var editing = false
    @State private var redoing = false
    @State private var editText = ""
    @State private var feedback = ""

    var body: some View {
        let state = engine.state
        RoomCard(accent: theme.accent) {
            DecisionHeader(symbol: "checklist", title: "The plan is ready", agent: engine.leadID.flatMap { engine.agent($0) })
            if editing {
                RoomTextEditor(placeholder: "PLAN: ...\nASSIGN @Name: task", text: $editText, minHeight: 140, maxHeight: 320, monospaced: true)
                Text("Keep one ASSIGN @Name: line per agent.")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                HStack(spacing: theme.z(8)) {
                    Button("Start with this plan") { Task { await engine.submitPlan(editText) } }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel") { editing = false }
                        .buttonStyle(SecondaryButtonStyle())
                    Spacer(minLength: 0)
                }
            } else {
                if let plan = displayPlan(state), !plan.isEmpty {
                    MarkdownView(plan, fontSize: 13.5, textColor: theme.textPrimary)
                }
                if !state.assignments.isEmpty {
                    VStack(alignment: .leading, spacing: theme.z(6)) {
                        ForEach(state.assignments) { a in
                            HStack(alignment: .firstTextBaseline, spacing: theme.z(8)) {
                                if let agent = engine.agent(a.agentID) {
                                    AgentDot(hex: agent.colorHex, size: 7)
                                    Text(agent.name)
                                        .font(theme.font(size: 12.5, weight: .semibold))
                                        .foregroundStyle(theme.textPrimary)
                                        .frame(minWidth: theme.z(60), alignment: .leading)
                                }
                                Text(a.task)
                                    .font(theme.font(size: 13))
                                    .foregroundStyle(theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(theme.z(10))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.codeBackground))
                }
                if redoing {
                    RoomTextEditor(placeholder: "What should change (optional)", text: $feedback, minHeight: 56, maxHeight: 120)
                }
                HStack(spacing: theme.z(8)) {
                    if redoing {
                        Button("Send back to the lead") { Task { await engine.redoPlan(feedback: feedback) } }
                            .buttonStyle(PrimaryButtonStyle())
                        Button("Cancel") { redoing = false }
                            .buttonStyle(SecondaryButtonStyle())
                    } else {
                        Button("Approve") { Task { await engine.approvePlan() } }
                            .buttonStyle(PrimaryButtonStyle())
                        Button("Edit") {
                            editText = editableText(state)
                            editing = true
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        Button("Redo") { redoing = true }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    /// The plan without its ASSIGN lines (they show in the list below it).
    private func displayPlan(_ state: RoomState) -> String? {
        guard let plan = state.plan else { return nil }
        return plan.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("ASSIGN") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func editableText(_ state: RoomState) -> String {
        var lines = ["PLAN: " + (displayPlan(state) ?? ""), ""]
        for a in state.assignments {
            lines.append("ASSIGN @\(engine.agent(a.agentID)?.name ?? "Name"): \(a.task)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Team with the user as lead: the user writes the plan.
struct WritePlanCard: View {
    let engine: RoomEngine
    @Environment(\.theme) private var theme
    @State private var text = ""

    var body: some View {
        RoomCard(accent: theme.accent) {
            DecisionHeader(symbol: "square.and.pencil", title: "You lead this room. Write the plan.")
            RoomTextEditor(placeholder: template, text: $text, minHeight: 130, maxHeight: 320, monospaced: true)
            HStack(spacing: theme.z(8)) {
                Button("Start the work") { Task { await engine.submitPlan(text) } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!text.uppercased().contains("ASSIGN"))
                Text("One ASSIGN @Name: line per agent.")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                Spacer(minLength: 0)
            }
        }
        .onAppear { if text.isEmpty { text = template } }
    }

    private var template: String {
        (["PLAN: ", ""] + engine.agents.map { "ASSIGN @\($0.name): " }).joined(separator: "\n")
    }
}

/// A piece still has requested changes after the fix rounds.
struct ReviewStalemateCard: View {
    let engine: RoomEngine
    let authorID: UUID
    @Environment(\.theme) private var theme

    var body: some View {
        let assignment = engine.state.assignments.first { $0.agentID == authorID }
        let reviewer = assignment?.reviewerID.flatMap { engine.agent($0) }
        RoomCard(accent: theme.warning) {
            DecisionHeader(symbol: "exclamationmark.bubble",
                           title: "\(reviewer?.name ?? "The reviewer") still asks for changes to \(engine.agent(authorID)?.name ?? "this")'s piece after \(RoomEngine.maxFixRounds) fix rounds",
                           agent: engine.agent(authorID))
            if let review = assignment?.lastReview, !review.isEmpty {
                MarkdownView(review, fontSize: 13, textColor: theme.textSecondary)
                    .padding(theme.z(10))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.codeBackground))
            }
            HStack(spacing: theme.z(8)) {
                Button("Approve it") { Task { await engine.decideReview(for: authorID, .approve) } }
                    .buttonStyle(PrimaryButtonStyle())
                Button("Another round") { Task { await engine.decideReview(for: authorID, .anotherRound) } }
                    .buttonStyle(SecondaryButtonStyle())
                Button("Drop the piece") { Task { await engine.decideReview(for: authorID, .drop) } }
                    .buttonStyle(SecondaryButtonStyle(foreground: theme.danger))
                Spacer(minLength: 0)
            }
        }
    }
}

/// Round table: a reviewer offers to take over building.
struct TakeoverCard: View {
    let engine: RoomEngine
    let agentID: UUID
    @Environment(\.theme) private var theme

    var body: some View {
        let rt = engine.state.roundTable
        let builder = rt?.builderID.flatMap { engine.agent($0) }
        RoomCard(accent: theme.accent) {
            DecisionHeader(symbol: "arrow.left.arrow.right",
                           title: "\(engine.agent(agentID)?.name ?? "A reviewer") offers to take over building from \(builder?.name ?? "the builder")",
                           agent: engine.agent(agentID))
            if case .takeover(let reason)? = rt?.reviews[agentID], !reason.isEmpty {
                MarkdownView(reason, fontSize: 13, textColor: theme.textSecondary)
            }
            HStack(spacing: theme.z(8)) {
                Button("Accept") { Task { await engine.acceptTakeover() } }
                    .buttonStyle(PrimaryButtonStyle())
                Button("Keep \(builder?.name ?? "the builder")") { Task { await engine.rejectTakeover() } }
                    .buttonStyle(SecondaryButtonStyle())
                Spacer(minLength: 0)
            }
        }
    }
}

/// Debate without a judge agent: the user writes the verdict.
struct JudgeCard: View {
    let engine: RoomEngine
    @Environment(\.theme) private var theme
    @State private var text = ""

    var body: some View {
        RoomCard(accent: theme.accent) {
            DecisionHeader(symbol: "scalemass", title: "The arguments are in. Write the verdict.")
            RoomTextEditor(placeholder: "The decision, the reasons, and the strongest dissent", text: $text, minHeight: 90, maxHeight: 240)
            HStack(spacing: theme.z(8)) {
                Button("Give the verdict") { Task { await engine.submitVerdict(text) } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer(minLength: 0)
            }
        }
    }
}

/// A merge stopped and no lead agent can resolve it.
struct MergeConflictCard: View {
    let engine: RoomEngine
    let agentID: UUID
    let files: [String]
    @Environment(\.theme) private var theme

    var body: some View {
        let state = engine.state
        let branch = state.assignments.first { $0.agentID == agentID }?.branch
            ?? state.compete?.attempts.first { $0.agentID == agentID }?.branch
            ?? "the branch"
        RoomCard(accent: theme.danger) {
            DecisionHeader(symbol: "arrow.triangle.merge",
                           title: "Merging \(branch) into \(state.git?.baseBranch ?? "the base branch") stopped",
                           agent: engine.agent(agentID))
            if !files.isEmpty {
                VStack(alignment: .leading, spacing: theme.z(3)) {
                    ForEach(files, id: \.self) { file in
                        Text(file).font(theme.font(size: 12, design: .monospaced)).foregroundStyle(theme.textPrimary)
                    }
                }
                .padding(theme.z(10))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.codeBackground))
            }
            Text("Resolve it in \(Format.abbreviatedPath(state.spec.directory)), commit, then continue.")
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.textSecondary)
            HStack(spacing: theme.z(8)) {
                Button("Continue merging") { Task { await engine.resolveMergeConflict() } }
                    .buttonStyle(PrimaryButtonStyle())
                Button("Show in Finder") { revealInFinder(state.spec.directory) }
                    .buttonStyle(SecondaryButtonStyle())
                Spacer(minLength: 0)
            }
        }
    }
}

/// Compete (Best-of-N): pick which parallel attempt to merge and keep.
struct CompeteWinnerCard: View {
    let engine: RoomEngine
    let models: [ModelInfo]
    var onOpenCompare: (() -> Void)?
    @Environment(\.theme) private var theme

    var body: some View {
        let compete = engine.state.compete
        let finished = (compete?.attempts ?? []).filter { $0.status == .approved || $0.status == .merged }
        RoomCard(accent: theme.warning) {
            HStack(spacing: theme.z(8)) {
                Image(systemName: "trophy.fill")
                    .font(theme.font(size: 12, weight: .medium))
                    .foregroundStyle(theme.warning)
                Text("Pick the winning attempt")
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 8)
                if let onOpenCompare {
                    Button {
                        onOpenCompare()
                    } label: {
                        HStack(spacing: theme.z(4)) {
                            Image(systemName: "square.split.2x1")
                                .font(theme.font(size: 10.5))
                            Text("Compare side by side")
                                .font(theme.font(size: 12, weight: .medium))
                        }
                        .foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let recID = compete?.recommendedWinnerID, let recAgent = engine.agent(recID) {
                HStack(alignment: .top, spacing: theme.z(8)) {
                    Image(systemName: "sparkles")
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.accentSecondary)
                        .padding(.top, theme.z(2))
                    VStack(alignment: .leading, spacing: theme.z(2)) {
                        HStack(spacing: theme.z(5)) {
                            Text("Recommended:")
                                .font(theme.font(size: 12, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            AgentDot(hex: recAgent.colorHex, size: 7)
                            Text(recAgent.name)
                                .font(theme.font(size: 12, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                        }
                        if let reason = compete?.recommendationReason, !reason.isEmpty {
                            Text(reason)
                                .font(theme.font(size: 12))
                                .foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(theme.z(10))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.accentSecondary.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).strokeBorder(theme.accentSecondary.opacity(0.28)))
            }

            VStack(spacing: theme.z(6)) {
                ForEach(finished) { attempt in
                    if let agent = engine.agent(attempt.agentID) {
                        let isRec = compete?.recommendedWinnerID == agent.id
                        let cost = engine.state.usage[agent.id]?.costUSD ?? 0
                        HStack(spacing: theme.z(10)) {
                            AgentDot(hex: agent.colorHex, size: 9)
                            VStack(alignment: .leading, spacing: theme.z(2)) {
                                HStack(spacing: theme.z(6)) {
                                    Text(agent.name)
                                        .font(theme.font(size: 12.5, weight: .semibold))
                                        .foregroundStyle(theme.textPrimary)
                                    Text(shortModelName(agent.model, models: models))
                                        .font(theme.font(size: 11.5))
                                        .foregroundStyle(theme.textTertiary)
                                    if isRec { RoomTag(text: "Judge pick", color: theme.accentSecondary) }
                                }
                                HStack(spacing: theme.z(10)) {
                                    Text("\(attempt.changedFiles.count) \(attempt.changedFiles.count == 1 ? "file" : "files")")
                                    if let sec = attempt.durationSeconds {
                                        Text(Self.formatDuration(sec))
                                    }
                                    Text(Format.usd(cost))
                                }
                                .font(theme.font(size: 11).monospacedDigit())
                                .foregroundStyle(theme.textTertiary)
                            }
                            Spacer(minLength: 8)
                            Button("Use \(agent.name)") {
                                Task { await engine.pickCompeteWinner(agent.id, models: models) }
                            }
                            .buttonStyle(isRec ? AnyButtonStyle(PrimaryButtonStyle()) : AnyButtonStyle(SecondaryButtonStyle()))
                        }
                        .padding(.horizontal, theme.z(10))
                        .padding(.vertical, theme.z(8))
                        .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.codeBackground))
                        .overlay(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous)
                            .strokeBorder(isRec ? theme.accentSecondary.opacity(0.4) : theme.border.opacity(0.7)))
                    }
                }
            }
        }
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s)s" }
        return "\(s / 60)m \(s % 60)s"
    }
}

private struct AnyButtonStyle: ButtonStyle {
    private let builder: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) {
        self.builder = { AnyView(style.makeBody(configuration: $0)) }
    }
    func makeBody(configuration: Configuration) -> some View {
        builder(configuration)
    }
}

/// The judge's decision, with Agreement Map, Blind Debate reveal, model upvotes, Build it and Debate again.
struct VerdictCard: View {
    let engine: RoomEngine
    let verdict: String
    var models: [ModelInfo] = []
    var actionable: Bool
    @Environment(\.theme) private var theme
    @State private var buildMode: RoomMode?
    @State private var votedAgentID: UUID?

    var body: some View {
        let debate = engine.state.debate
        let masked = debate?.isMasked == true
        let judge = debate?.judgeID.flatMap { engine.agent($0) }
        let breakdown = VerdictBreakdown.parse(verdict)
        RoomCard(accent: theme.accent) {
            HStack(spacing: theme.z(8)) {
                Image(systemName: "scalemass")
                    .font(theme.font(size: 12, weight: .medium))
                    .foregroundStyle(theme.accent)
                Text("Verdict")
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                if masked {
                    RoomTag(text: "Blind", color: theme.accentSecondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: theme.z(5)) {
                    if let judge {
                        if masked {
                            Text("Judged by \(debate?.alias(for: judge.id) ?? "Judge")")
                        } else {
                            AgentDot(hex: judge.colorHex, size: 7)
                            Text("Judged by \(judge.name)")
                        }
                    } else {
                        Text("Judged by you")
                    }
                }
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
            }
            if let question = debate?.question {
                Text(question)
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if breakdown.hasMap {
                MarkdownView(breakdown.decision, fontSize: 14, textColor: theme.textPrimary)
                AgreementMapView(breakdown: breakdown)
            } else {
                MarkdownView(verdict, fontSize: 14, textColor: theme.textPrimary)
            }

            if masked {
                HStack(spacing: theme.z(10)) {
                    Button {
                        engine.revealBlindDebate()
                    } label: {
                        HStack(spacing: theme.z(6)) {
                            Image(systemName: "eye")
                                .font(theme.font(size: 11.5, weight: .semibold))
                            Text("Reveal models")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    Text("Unmask which model wrote each response.")
                        .font(theme.font(size: 12))
                        .foregroundStyle(theme.textTertiary)
                    Spacer(minLength: 0)
                }
                .padding(.top, theme.z(2))
            } else if engine.agents.count > 1 {
                HStack(spacing: theme.z(6)) {
                    Text(votedAgentID == nil ? "Strongest voice:" : "Voted:")
                        .font(theme.font(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textTertiary)
                    ForEach(engine.agents) { agent in
                        let voted = votedAgentID == agent.id
                        Button {
                            guard votedAgentID == nil else { return }
                            votedAgentID = agent.id
                            let modelName = shortModelName(agent.model, models: models)
                            ModelScoreboardStore.shared.recordVote(modelID: agent.model.description, modelName: modelName)
                        } label: {
                            HStack(spacing: theme.z(4)) {
                                AgentDot(hex: agent.colorHex, size: 6)
                                Text(agent.name)
                                    .font(theme.font(size: 11.5, weight: voted ? .semibold : .medium))
                                Image(systemName: voted ? "hand.thumbsup.fill" : "hand.thumbsup")
                                    .font(theme.font(size: 9.5))
                            }
                            .foregroundStyle(voted ? theme.accentSecondary : theme.textSecondary)
                            .padding(.horizontal, theme.z(8))
                            .frame(height: theme.z(22))
                            .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                                .fill(voted ? theme.accentSecondary.opacity(0.14) : theme.hover))
                            .overlay(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                                .strokeBorder(voted ? theme.accentSecondary.opacity(0.45) : .clear))
                        }
                        .buttonStyle(.plain)
                        .disabled(votedAgentID != nil && !voted)
                        .opacity(votedAgentID != nil && !voted ? 0.5 : 1)
                        .help("Record a scoreboard vote for \(shortModelName(agent.model, models: models))")
                    }
                    Spacer(minLength: 0)
                }
            }

            if actionable {
                HStack(spacing: theme.z(8)) {
                    Button("Build it") { Task { await engine.buildVerdict(as: buildMode ?? defaultMode) } }
                        .buttonStyle(PrimaryButtonStyle())
                    ChoiceChip(title: "As \((buildMode ?? defaultMode).label)", bordered: false,
                               options: buildModes.map { ($0, $0.label, $0.explanation, nil, true) },
                               selection: buildMode ?? defaultMode) { buildMode = $0 }
                    Spacer(minLength: 0)
                    Button("Debate again") { Task { await engine.debateAgain() } }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    private var defaultMode: RoomMode { engine.agents.count > 1 ? .team : .solo }

    private var buildModes: [RoomMode] {
        engine.agents.count > 1 ? [.team, .compete, .roundTable, .solo] : [.solo]
    }
}

/// Visual consensus / disagreement / unique-point / dissent matrix parsed from a structured verdict.
struct AgreementMapView: View {
    let breakdown: VerdictBreakdown
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(8)) {
            if !breakdown.agreed.isEmpty {
                section(title: "Everyone agreed", symbol: "checkmark.seal.fill", color: theme.accentSecondary, items: breakdown.agreed)
            }
            if !breakdown.disagreed.isEmpty {
                section(title: "Key disagreements", symbol: "arrow.left.arrow.right", color: theme.warning, items: breakdown.disagreed)
            }
            if !breakdown.uniquePoints.isEmpty {
                section(title: "Unique insights", symbol: "sparkle", color: theme.accent, items: breakdown.uniquePoints)
            }
            if let dissent = breakdown.dissent {
                section(title: "Strongest dissent", symbol: "exclamationmark.triangle.fill", color: theme.danger, items: [dissent])
            }
        }
        .padding(.vertical, theme.z(2))
    }

    private func section(title: String, symbol: String, color: Color, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: theme.z(4)) {
            HStack(spacing: theme.z(6)) {
                Image(systemName: symbol)
                    .font(theme.font(size: 10.5, weight: .semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(theme.font(size: 11.5, weight: .semibold))
                    .foregroundStyle(color)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: theme.z(6)) {
                    Circle()
                        .fill(color.opacity(0.65))
                        .frame(width: theme.z(4), height: theme.z(4))
                    // Agents write these in Markdown: **bold**, `code` and links show styled, not as raw marks.
                    Text(MarkdownInline.attributed(item, theme: theme, size: 12.5))
                        .font(theme.font(size: 12.5))
                        .foregroundStyle(theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .selectableText()
                }
                .padding(.leading, theme.z(4))
            }
        }
        .padding(theme.z(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(color.opacity(theme.isDark ? 0.08 : 0.06)))
        .overlay(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).strokeBorder(color.opacity(0.24)))
    }
}
