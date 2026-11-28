import SwiftUI
import EnsembleKit

/// Floating banner shown at the top of a session or room when *another* session or room waits on you.
/// Lets you approve a short command, reject, or jump straight there (Option-J) without hunting in the sidebar.
struct AttentionStripView: View {
    let store: SessionStore
    @Bindable var window: WindowState
    var rooms: RoomsController?
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @Environment(AttentionCenter.self) private var injectedAttention: AttentionCenter?

    private var attention: AttentionCenter { injectedAttention ?? .shared }
    /// Item IDs dismissed by the user (a new request has a new ID, so it shows). Kept by the attention centre, so a
    /// strip built again (the layout changed) still leaves them hidden.
    private var dismissedKeys: Set<String> { attention.dismissedBannerKeys }

    var body: some View {
        let items = offscreenWaitingItems
        if let first = items.first {
            HStack(spacing: theme.z(10)) {
                Image(systemName: first.symbol)
                    .font(theme.font(size: 12, weight: .semibold))
                    .foregroundStyle(first.tint(theme))
                    .frame(width: theme.z(22), height: theme.z(22))
                    .background(Circle().fill(first.tint(theme).opacity(0.16)))

                VStack(alignment: .leading, spacing: theme.z(1)) {
                    HStack(spacing: theme.z(6)) {
                        Text(first.title)
                            .font(theme.font(size: 12, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        if let agentName = first.agentName {
                            Text(agentName)
                                .font(theme.font(size: 11, weight: .medium))
                                .foregroundStyle(theme.accent)
                                .lineLimit(1)
                        }
                        if items.count > 1 {
                            Text("+\(items.count - 1) more")
                                .font(theme.font(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(theme.textTertiary)
                                .padding(.horizontal, theme.z(5))
                                .frame(height: theme.z(16))
                                .background(Capsule().fill(theme.hover))
                        }
                    }
                    Text(first.summary)
                        .font(theme.font(size: 11.5, design: first.monospacedSummary ? .monospaced : .default))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: theme.z(8))

                HStack(spacing: theme.z(6)) {
                    if let request = first.quickApprovalRequest {
                        Button("Allow once") {
                            approve(request, decision: .once, isRoom: first.roomID != nil)
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .help("Allow this once without leaving your current view")

                        Button("Reject") {
                            approve(request, decision: .reject, isRoom: first.roomID != nil)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }

                    Button("Jump") {
                        open(first)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Jump to this waiting item (Option-J)")

                    IconButton("xmark", help: "Hide this banner", size: 22) {
                        attention.dismissedBannerKeys.insert(first.dismissKey)
                    }
                }
            }
            .padding(.horizontal, theme.z(14))
            .padding(.vertical, theme.z(8))
            .background(
                RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                    .fill(theme.elevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                    .strokeBorder(first.tint(theme).opacity(0.45), lineWidth: 1)
            )
            .shadow(color: .black.opacity(theme.isDark ? 0.25 : 0.06), radius: theme.z(8), y: theme.z(2))
            .padding(.horizontal, theme.z(16))
            .padding(.top, theme.z(8))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func approve(_ request: PermissionRequest, decision: PermissionDecision, isRoom: Bool) {
        if isRoom, let rooms {
            Task { await rooms.reply(to: request, decision: decision) }
        } else {
            Task { await store.reply(to: request, decision: decision) }
        }
    }

    private func open(_ item: OffscreenAttentionItem) {
        if let roomID = item.roomID, let rooms {
            window.openRoom(roomID, rooms: rooms)
        } else if let sessionID = item.sessionID {
            window.open(sessionID, store: store)
        }
    }

    /// Waiting items belonging to sessions or rooms NOT currently visible on screen.
    private var offscreenWaitingItems: [OffscreenAttentionItem] {
        guard window.route == .session || window.route == .room else { return [] }
        let dismissedKeys = self.dismissedKeys
        // `attentionSnapshots()` lists top-level sessions with their subagents' prompts folded in, so a pane showing a
        // subagent counts as its top-level session (as `AttentionCenter` counts it).
        let visibleSessions: Set<String> = {
            guard window.route == .session else { return [] }
            let shown = window.split.isActive ? window.split.panes.map(\.sessionID) : (store.selectedSessionID.map { [$0] } ?? [])
            return Set(shown.map { store.rootSessionID(of: $0) })
        }()
        let visibleRoomID: UUID? = window.route == .room ? rooms?.selectedRoomID : nil
        let snapshots = store.attentionSnapshots()
        let hiddenRoomSessions = rooms?.hiddenSessions(snapshots.map(\.id), store: store) ?? []

        var out: [OffscreenAttentionItem] = []

        for snapshot in snapshots where !hiddenRoomSessions.contains(snapshot.id) && !visibleSessions.contains(snapshot.id) {
            guard let session = store.session(snapshot.id) else { continue }
            // The oldest prompt not hidden: hiding one leaves a later prompt of the same session to show.
            if let req = snapshot.prompts.first(where: { !dismissedKeys.contains("req:\($0.id)") }) {
                let key = "req:\(req.id)"
                let summary: String
                let mono: Bool
                let quick: PermissionRequest?
                if req.isPlan {
                    summary = "Plan ready: " + (req.plan?.title ?? req.title)
                    mono = false
                    quick = nil
                } else if req.isQuestion {
                    summary = req.questions?.first?.text ?? req.title
                    mono = false
                    quick = nil
                } else {
                    summary = PermissionDisplay.visible(req.title)
                    mono = true
                    quick = HubSorter.allowsQuickApproval(req) ? req : nil
                }
                out.append(OffscreenAttentionItem(
                    id: key, dismissKey: key, title: session.title, agentName: nil, summary: summary,
                    monospacedSummary: mono, symbol: req.isPlan ? "list.bullet.clipboard" : (req.isQuestion ? "questionmark.bubble" : "hand.raised.fill"),
                    isWarning: !req.isPlan, sessionID: session.id, roomID: nil, quickApprovalRequest: quick
                ))
            }
        }

        if let rooms, rooms.isLoaded {
            for room in rooms.rooms where room.id != visibleRoomID {
                let reqs = room.sessions.values.flatMap { rooms.permissions[$0] ?? [] }
                    .sorted { ($0.created, $0.id) < ($1.created, $1.id) }
                if !reqs.isEmpty {
                    guard let req = reqs.first(where: { !dismissedKeys.contains("roomreq:\($0.id)") }) else { continue }
                    let key = "roomreq:\(req.id)"
                    let root = rooms.roomSession(for: req.sessionID) ?? req.sessionID
                    let agentName = room.sessions.first { $0.value == root }
                        .flatMap { pair in room.spec.agents.first { $0.id == pair.key }?.name }
                    let quick = (!req.isInteraction && HubSorter.allowsQuickApproval(req)) ? req : nil
                    out.append(OffscreenAttentionItem(
                        id: key, dismissKey: key, title: room.spec.title, agentName: agentName,
                        summary: PermissionDisplay.visible(req.title), monospacedSummary: !req.isInteraction,
                        symbol: "hand.raised.fill", isWarning: true, sessionID: nil, roomID: room.id,
                        quickApprovalRequest: quick
                    ))
                } else if let decision = room.pendingDecision {
                    let key = "roomdec:\(room.id):\(String(describing: decision))"
                    if dismissedKeys.contains(key) { continue }
                    let text = HubSorter.decisionText(decision) { id in room.spec.agents.first { $0.id == id }?.name }
                    out.append(OffscreenAttentionItem(
                        id: key, dismissKey: key, title: room.spec.title, agentName: room.runMode.label,
                        summary: text, monospacedSummary: false, symbol: "sparkles",
                        isWarning: false, sessionID: nil, roomID: room.id, quickApprovalRequest: nil
                    ))
                }
            }
        }
        return out
    }
}

private struct OffscreenAttentionItem: Identifiable {
    let id: String
    let dismissKey: String
    let title: String
    let agentName: String?
    let summary: String
    let monospacedSummary: Bool
    let symbol: String
    let isWarning: Bool
    let sessionID: String?
    let roomID: UUID?
    let quickApprovalRequest: PermissionRequest?

    func tint(_ theme: Theme) -> Color { isWarning ? theme.warning : theme.accent }
}
