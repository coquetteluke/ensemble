import SwiftUI
import Observation
import EnsembleKit

/// One entry in the in-app Notification Inbox (Warp / Devin style bell mailbox).
struct NotificationInboxItem: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case needsYou
        case finished
        case failed
        case notice

        var symbol: String {
            switch self {
            case .needsYou: "hand.raised.fill"
            case .finished: "checkmark.circle.fill"
            case .failed: "exclamationmark.triangle.fill"
            case .notice: "bell.fill"
            }
        }

        func color(_ theme: Theme) -> Color {
            switch self {
            case .needsYou: theme.warning
            case .finished: theme.success
            case .failed: theme.danger
            case .notice: theme.accent
            }
        }
    }

    let id: UUID
    let kind: Kind
    let title: String
    let detail: String
    let sessionID: String?
    let roomID: UUID?
    let date: Date
    var isRead: Bool

    init(id: UUID = UUID(), kind: Kind, title: String, detail: String,
         sessionID: String? = nil, roomID: UUID? = nil, date: Date = Date(), isRead: Bool = false) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.sessionID = sessionID
        self.roomID = roomID
        self.date = date
        self.isRead = isRead
    }
}

enum NotificationInboxFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unread = "Unread"
    case errors = "Errors"
    var id: String { rawValue }
}

/// App-wide notification history with All / Unread / Errors filtering and click-to-jump.
@MainActor
@Observable
final class NotificationInbox {
    static let shared = NotificationInbox()
    static let maxItems = 80

    private(set) var items: [NotificationInboxItem] = []

    var unreadCount: Int { items.count(where: { !$0.isRead }) }

    func record(kind: NotificationInboxItem.Kind, title: String, detail: String,
                sessionID: String? = nil, roomID: UUID? = nil, date: Date = Date()) {
        // Collapse immediate duplicates for the same session/kind within 3 seconds.
        if let first = items.first, first.kind == kind, first.sessionID == sessionID, first.roomID == roomID,
           first.detail == detail, abs(date.timeIntervalSince(first.date)) < 3 {
            return
        }
        items.insert(NotificationInboxItem(kind: kind, title: title, detail: detail,
                                           sessionID: sessionID, roomID: roomID, date: date), at: 0)
        if items.count > Self.maxItems {
            items.removeLast(items.count - Self.maxItems)
        }
    }

    func record(event: SessionAttentionEvent, title: String, detail: String) {
        let kind: NotificationInboxItem.Kind
        switch event {
        case .needsYou: kind = .needsYou
        case .finished: kind = .finished
        case .failed: kind = .failed
        case .promptClosed, .started: return
        }
        record(kind: kind, title: title, detail: detail, sessionID: event.sessionID)
    }

    func markRead(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isRead = true
    }

    func markAllRead() {
        for index in items.indices { items[index].isRead = true }
    }

    func clear() {
        items.removeAll()
    }

    /// Drops a deleted session's entries.
    func forget(sessionID: String) {
        items.removeAll { $0.sessionID == sessionID }
    }

    func filtered(by filter: NotificationInboxFilter) -> [NotificationInboxItem] {
        switch filter {
        case .all: items
        case .unread: items.filter { !$0.isRead }
        case .errors: items.filter { $0.kind == .failed }
        }
    }
}

/// Bell button for the sidebar header showing an unread dot and opening the Notification Inbox popover.
struct NotificationBellButton: View {
    let store: SessionStore
    @Bindable var window: WindowState
    var rooms: RoomsController?
    @State private var open = false
    @Environment(\.theme) private var theme

    private let inbox = NotificationInbox.shared

    var body: some View {
        Button {
            open.toggle()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: inbox.unreadCount > 0 ? "bell.badge" : "bell")
                    .font(theme.font(size: 13))
                    .foregroundStyle(inbox.unreadCount > 0 ? theme.textPrimary : theme.textSecondary)
                    .frame(width: theme.z(24), height: theme.z(24))
                    .contentShape(Rectangle())
                if inbox.unreadCount > 0 {
                    Circle()
                        .fill(theme.accent)
                        .frame(width: theme.z(6), height: theme.z(6))
                        .offset(x: theme.z(-2), y: theme.z(2))
                }
            }
        }
        .buttonStyle(RowButtonStyle(cornerRadius: theme.z(6)))
        .help(inbox.unreadCount > 0 ? "Notifications (\(inbox.unreadCount) unread)" : "Notifications")
        .accessibilityLabel("Notifications")
        .accessibilityValue(inbox.unreadCount > 0 ? "\(inbox.unreadCount) unread" : "None unread")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            NotificationInboxPopover(store: store, window: window, rooms: rooms) {
                open = false
            }
            .ensembleTheme()
        }
    }
}

struct NotificationInboxPopover: View {
    let store: SessionStore
    @Bindable var window: WindowState
    var rooms: RoomsController?
    let onClose: () -> Void
    @State private var filter: NotificationInboxFilter = .all
    @Environment(\.theme) private var theme

    private let inbox = NotificationInbox.shared

    var body: some View {
        let shown = inbox.filtered(by: filter)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: theme.z(8)) {
                Text("Notifications")
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 0)
                if inbox.unreadCount > 0 {
                    headerButton("Mark all read", color: theme.accent, weight: .medium) { inbox.markAllRead() }
                }
                if !inbox.items.isEmpty {
                    headerButton("Clear", color: theme.textTertiary, weight: .regular) { inbox.clear() }
                        .help("Remove every notification from this list")
                }
            }
            .padding(.horizontal, theme.z(14))
            .padding(.top, theme.z(12))
            .padding(.bottom, theme.z(8))

            HStack(spacing: theme.z(4)) {
                ForEach(NotificationInboxFilter.allCases) { option in
                    Button {
                        filter = option
                    } label: {
                        Text(option.rawValue)
                            .font(theme.font(size: 11.5, weight: filter == option ? .semibold : .regular))
                            .foregroundStyle(filter == option ? theme.textPrimary : theme.textSecondary)
                            .padding(.horizontal, theme.z(9))
                            .frame(height: theme.z(22))
                            .background(Capsule().fill(filter == option ? theme.selection : .clear))
                            .overlay(Capsule().strokeBorder(filter == option ? theme.border : .clear))
                    }
                    // The popover's hover fill, behind a filter that is not the chosen one.
                    .buttonStyle(RowButtonStyle(cornerRadius: theme.z(11), raised: true))
                    .accessibilityAddTraits(filter == option ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, theme.z(12))
            .padding(.bottom, theme.z(8))

            HLine()

            if shown.isEmpty {
                VStack(spacing: theme.z(6)) {
                    Image(systemName: "bell.slash")
                        .font(theme.font(size: 18, weight: .light))
                        .foregroundStyle(theme.textTertiary)
                    Text(emptyMessage)
                        .font(theme.font(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: theme.z(140))
            } else {
                ScrollView {
                    VStack(spacing: theme.z(2)) {
                        ForEach(shown) { item in
                            Button {
                                open(item)
                            } label: {
                                HStack(alignment: .top, spacing: theme.z(9)) {
                                    Image(systemName: item.kind.symbol)
                                        .font(theme.font(size: 12))
                                        .foregroundStyle(item.kind.color(theme))
                                        .frame(width: theme.z(16))
                                        .padding(.top, theme.z(2))
                                    VStack(alignment: .leading, spacing: theme.z(2)) {
                                        HStack(spacing: theme.z(6)) {
                                            Text(item.title)
                                                .font(theme.font(size: 12.5, weight: item.isRead ? .medium : .semibold))
                                                .foregroundStyle(theme.textPrimary)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text(Format.relative(item.date))
                                                .font(theme.font(size: 11).monospacedDigit())
                                                .foregroundStyle(theme.textTertiary)
                                        }
                                        Text(item.detail)
                                            .font(theme.font(size: 12))
                                            .foregroundStyle(theme.textSecondary)
                                            .lineLimit(2)
                                    }
                                    if !item.isRead {
                                        StatusDot(theme.accent, size: 6)
                                            .padding(.top, theme.z(5))
                                    }
                                }
                                .padding(.horizontal, theme.z(10))
                                .padding(.vertical, theme.z(8))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(RowButtonStyle())
                        }
                    }
                    .padding(theme.z(6))
                }
                .frame(maxHeight: theme.z(320))
            }
        }
        .frame(width: theme.z(330))
        .background(theme.popover)
    }

    /// A text button in the popover's title row, with the popover's hover fill behind it.
    private func headerButton(_ title: String, color: Color, weight: Font.Weight, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(theme.font(size: 11.5, weight: weight))
                .foregroundStyle(color)
                .padding(.horizontal, theme.z(6))
                .frame(height: theme.z(20))
                .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(cornerRadius: theme.z(5), raised: true))
        // The fill reaches past the text; the text stays where it was.
        .padding(.horizontal, -theme.z(6))
    }

    private var emptyMessage: String {
        switch filter {
        case .all: "No notifications yet"
        case .unread: "All caught up"
        case .errors: "No errors"
        }
    }

    private func open(_ item: NotificationInboxItem) {
        inbox.markRead(item.id)
        if let roomID = item.roomID, let rooms {
            window.openRoom(roomID, rooms: rooms)
        } else if let sessionID = item.sessionID {
            // A session deleted since is not opened (it would leave an empty page, or empty a split pane): its entries go.
            guard store.session(sessionID) != nil else {
                if store.isLoaded { inbox.forget(sessionID: sessionID) }
                return
            }
            window.open(sessionID, store: store)
        }
        onClose()
    }
}
