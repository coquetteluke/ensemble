import SwiftUI
import AppKit
import EnsembleKit

/// One open workspace tab in the centre stage (either a solo session or a multi-agent room).
enum WorkspaceTab: Hashable, Identifiable, Codable, Sendable {
    case session(String)
    case room(UUID)

    var id: String {
        switch self {
        case .session(let id): "session:" + id
        case .room(let id): "room:" + id.uuidString
        }
    }
}

/// Sleek horizontal tab strip above the active session or room (OpenCode / Devin Desktop / Warp pattern).
/// Shows open sessions and rooms with live status marks, close button, Option-click to split, and + to start new.
struct SessionTabsBar: View {
    let store: SessionStore
    @Bindable var window: WindowState
    var rooms: RoomsController?
    var leadingInset: CGFloat = 0
    /// Room for the window's toolbar buttons, at 100% zoom: zoomed here, like the buttons themselves.
    var trailingInset: CGFloat = 0
    @Environment(\.theme) private var theme
    @Environment(AttentionCenter.self) private var injectedAttention: AttentionCenter?

    private var attention: AttentionCenter { injectedAttention ?? .shared }

    var body: some View {
        let tabs = validTabs
        if tabs.count >= 2 && (window.route == .session || window.route == .room) && !window.split.isActive {
            HStack(spacing: 0) {
                if leadingInset > 0 { Color.clear.frame(width: leadingInset, height: 1) }
                AdaptiveScroll(.horizontal, snapshotAlignment: .leading) {
                    HStack(spacing: theme.z(3)) {
                        ForEach(tabs) { tab in
                            WorkspaceTabPill(
                                tab: tab,
                                active: isActive(tab),
                                title: title(for: tab),
                                status: status(for: tab),
                                roomColors: roomColors(for: tab),
                                onSelect: { select(tab) },
                                onClose: { window.closeTab(tab, store: store, rooms: rooms) }
                            )
                        }
                    }
                    .padding(.horizontal, theme.z(10))
                    .padding(.vertical, theme.z(5))
                }
                .scrollIndicators(.never)

                IconButton("plus", help: "New session tab (Command-N)", size: 22) {
                    window.beginNewSession()
                }
                .padding(.trailing, theme.z(8 + trailingInset))
            }
            .frame(height: theme.z(34))
            .background(theme.panel.opacity(theme.isDark ? 0.65 : 0.7))
            .overlay(alignment: .bottom) { HLine(color: theme.separator.opacity(0.8)) }
        }
    }

    private var validTabs: [WorkspaceTab] {
        window.openTabs.filter { tab in
            switch tab {
            case .session(let id):
                guard let session = store.session(id) else { return false }
                return !session.info.archived
            case .room(let id):
                return rooms?.state(id) != nil
            }
        }
    }

    private func isActive(_ tab: WorkspaceTab) -> Bool {
        switch (window.route, tab) {
        case (.session, .session(let id)): return store.selectedSessionID == id
        case (.room, .room(let id)): return rooms?.selectedRoomID == id
        default: return false
        }
    }

    private func title(for tab: WorkspaceTab) -> String {
        switch tab {
        case .session(let id): store.session(id)?.title ?? "Session"
        case .room(let id): rooms?.state(id)?.spec.title ?? "Room"
        }
    }

    private func roomColors(for tab: WorkspaceTab) -> [String] {
        guard case .room(let id) = tab, let room = rooms?.state(id) else { return [] }
        return room.spec.agents.map(\.colorHex)
    }

    private func status(for tab: WorkspaceTab) -> WorkspaceTabStatus {
        switch tab {
        case .session(let id):
            if store.needsYouCount(id) > 0 { return .needsYou(store.needsYouCount(id)) }
            if store.isRunning(id) { return .running }
            // A session the user marked completed shows no failed or unread mark, as in the sidebar.
            if attention.marks.isCompleted(id) { return .idle }
            if store.session(id)?.activity == .failed { return .failed }
            if attention.marks.isUnread(id) { return .unread }
            return .idle
        case .room(let id):
            if let rooms, rooms.needsYouCount(id) > 0 { return .needsYou(rooms.needsYouCount(id)) }
            if let rooms, rooms.isRunning(id) { return .running }
            return .idle
        }
    }

    private func select(_ tab: WorkspaceTab) {
        switch tab {
        case .session(let id):
            if NSEvent.modifierFlags.contains(.option), window.canOpenBeside(id, store: store) {
                window.openBeside(id, store: store)
            } else {
                window.open(id, store: store)
            }
        case .room(let id):
            if let rooms { window.openRoom(id, rooms: rooms) }
        }
    }
}

enum WorkspaceTabStatus: Equatable {
    case idle
    case running
    case needsYou(Int)
    case failed
    case unread
}

private struct WorkspaceTabPill: View {
    let tab: WorkspaceTab
    let active: Bool
    let title: String
    let status: WorkspaceTabStatus
    let roomColors: [String]
    let onSelect: () -> Void
    let onClose: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        HStack(spacing: theme.z(6)) {
            Button(action: onSelect) {
                HStack(spacing: theme.z(6)) {
                    leadingMark
                    Text(title)
                        .font(theme.font(size: 12, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? theme.textPrimary : (hovering ? theme.textPrimary : theme.textSecondary))
                        .lineLimit(1)
                        .frame(maxWidth: theme.z(165), alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if active || hovering {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(theme.font(size: 8.5, weight: .bold))
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: theme.z(16), height: theme.z(16))
                        .background(Circle().fill(hovering ? theme.hover : .clear))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Close tab (Option-Command-W)")
                .accessibilityLabel("Close tab \(title)")
            }
        }
        .padding(.leading, theme.z(9))
        .padding(.trailing, theme.z(active || hovering ? 5 : 9))
        .frame(height: theme.z(24))
        .background(
            RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                .fill(active ? theme.background : (hovering ? theme.hover : .clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                .strokeBorder(active ? theme.border.opacity(0.9) : .clear, lineWidth: 1)
        )
        .onHover { hovering = $0 }
        .help(title)
    }

    @ViewBuilder private var leadingMark: some View {
        switch status {
        case .needsYou:
            StatusDot(theme.accent, size: 6.5)
        case .running:
            Spinner(size: 9.5, color: theme.accent)
        case .failed:
            StatusDot(theme.danger, size: 6.5)
        case .unread:
            StatusDot(theme.contextBlue, size: 6)
        case .idle:
            if !roomColors.isEmpty {
                AgentDots(colors: roomColors, size: 5.5, ring: active ? theme.background : theme.panel)
            } else {
                Image(systemName: "bubble.left")
                    .font(theme.font(size: 9.5))
                    .foregroundStyle(theme.textTertiary)
            }
        }
    }
}
