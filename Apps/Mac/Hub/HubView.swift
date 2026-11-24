import SwiftUI
import EnsembleKit

/// Layout mode for the Session Hub: vertical List or multi-column Kanban Board.
enum HubLayoutMode: String, CaseIterable, Identifiable {
    case list
    case board

    static let storageKey = "hubLayoutMode"
    var id: String { rawValue }
    var label: String { self == .list ? "List" : "Board" }
    var symbol: String { self == .list ? "list.bullet" : "rectangle.split.3x1" }
}

/// Filter on what items the Session Hub shows.
enum HubKindFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case sessions = "Sessions"
    case rooms = "Rooms"
    var id: String { rawValue }
}

/// The Session Hub: every session and room sorted into Needs you, Running, Finished and Old, in either List or
/// Kanban Board layout, with keyboard triage (J/K or arrows move, Space peeks, Y approves, R rejects, E replies,
/// D marks done, A archives, Return opens). Updates live.
struct HubView: View {
    let store: SessionStore
    @Bindable var window: WindowState
    var rooms: RoomsController?

    @Environment(\.hubSnapshotOptions) private var snapshotOptions
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    /// Snapshots inject their own; the app uses `AttentionCenter.shared`.
    @Environment(AttentionCenter.self) private var injectedAttention: AttentionCenter?
    @AppStorage("hubShowOld") private var showOldStored = false
    @AppStorage("hubShowArchived") private var showArchivedStored = false
    @AppStorage(HubLayoutMode.storageKey) private var layoutRaw = HubLayoutMode.list.rawValue
    @State private var selection: String?
    @State private var filter: HubKindFilter = .all
    @State private var peekingID: String?
    @FocusState private var boardFocused: Bool

    static let columnWidth: CGFloat = 880

    private var attention: AttentionCenter { injectedAttention ?? .shared }
    private var oldExpanded: Bool { snapshotOptions?.oldExpanded ?? showOldStored }
    private var showArchived: Bool { snapshotOptions?.showArchived ?? showArchivedStored }
    private var layoutMode: HubLayoutMode { snapshotOptions?.layoutMode ?? (HubLayoutMode(rawValue: layoutRaw) ?? .list) }

    var body: some View {
        if isSnapshot || snapshotOptions != nil {
            board(now: snapshotOptions?.now ?? Date())
        } else {
            // Ages and the 3- and 7-day windows move on by themselves.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                board(now: context.date)
            }
        }
    }

    private func filtered(_ sections: [HubBoardSection]) -> [HubBoardSection] {
        guard filter != .all else { return sections }
        return sections.compactMap { section in
            let kept = section.items.filter { filter == .rooms ? $0.isRoom : !$0.isRoom }
            return kept.isEmpty ? nil : HubBoardSection(bucket: section.bucket, items: kept)
        }
    }

    private func board(now: Date) -> some View {
        let source = HubBoardSource(store: store, marks: attention.marks, rooms: rooms, showArchived: showArchived)
        let sections = filtered(source.sections(now: now))
        let allItems = sections.flatMap(\.items)
        let order = keyboardOrder(sections)
        let selected = snapshotOptions?.selection ?? selection
        let selectedItem = selected.flatMap { id in allItems.first(where: { $0.id == id }) }
        let peekItem = peekingID.flatMap { id in allItems.first(where: { $0.id == id }) }

        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    hubToolbar(sections: sections, onJumpBucket: { bucket in
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("section-" + bucket.rawValue, anchor: .top) }
                    })

                    if let peekItem {
                        HubPeekBanner(store: store, rooms: rooms, item: peekItem, onOpen: { open(peekItem) },
                                      onClose: { peekingID = nil })
                            .padding(.horizontal, theme.z(24))
                            .padding(.bottom, theme.z(10))
                    }

                    if layoutMode == .board {
                        kanbanBoard(sections: sections, now: now, selected: selected)
                    } else {
                        listBoard(sections: sections, now: now, selected: selected, proxy: proxy)
                    }
                }
                .focusable(!isSnapshot)
                .focused($boardFocused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { move(1, in: order, proxy: proxy) }
                .onKeyPress(.upArrow) { move(-1, in: order, proxy: proxy) }
                .onKeyPress(.return) {
                    guard window.hubReplySessionID == nil, let selectedItem else { return .ignored }
                    open(selectedItem)
                    return .handled
                }
                .onKeyPress(.escape) {
                    if peekingID != nil {
                        peekingID = nil
                        return .handled
                    }
                    guard window.hubReplySessionID != nil else { return .ignored }
                    window.closeHubReply()
                    return .handled
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "jkyreda ")) { press in
                    guard window.hubReplySessionID == nil, press.modifiers.isEmpty else { return .ignored }
                    switch press.characters.lowercased() {
                    case "j": return move(1, in: order, proxy: proxy)
                    case "k": return move(-1, in: order, proxy: proxy)
                    case " ":
                        guard let id = selection ?? order.first else { return .ignored }
                        selection = id
                        peekingID = peekingID == id ? nil : id
                        return .handled
                    case "y":
                        guard let selectedItem else { return .ignored }
                        return quickApprove(selectedItem) ? .handled : .ignored
                    case "r":
                        guard let selectedItem else { return .ignored }
                        return quickReject(selectedItem) ? .handled : .ignored
                    case "e":
                        guard let selectedItem, !selectedItem.isRoom else { return .ignored }
                        window.openHubReply(selectedItem.id)
                        return .handled
                    case "d":
                        guard let selectedItem else { return .ignored }
                        return quickComplete(selectedItem) ? .handled : .ignored
                    case "a":
                        guard let selectedItem, !selectedItem.isRoom else { return .ignored }
                        Task { await store.archive(selectedItem.id) }
                        return .handled
                    default:
                        return .ignored
                    }
                }
                .onAppear { if !isSnapshot { boardFocused = true } }
                .onChange(of: order) { _, ids in
                    if let current = selection, !ids.contains(current) { selection = nil }
                    if let currentPeek = peekingID, !ids.contains(currentPeek) { peekingID = nil }
                }
            }
            if !isSnapshot {
                HubKeyHintBar()
            }
        }
        .background(theme.background)
    }

    private func hubToolbar(sections: [HubBoardSection], onJumpBucket: @escaping (HubBucket) -> Void) -> some View {
        VStack(alignment: .leading, spacing: theme.z(14)) {
            HStack(spacing: theme.z(10)) {
                HStack(spacing: theme.z(4)) {
                    ForEach(HubKindFilter.allCases) { option in
                        Button {
                            filter = option
                        } label: {
                            Text(option.rawValue)
                                .font(theme.font(size: 12, weight: filter == option ? .semibold : .regular))
                                .foregroundStyle(filter == option ? theme.textPrimary : theme.textSecondary)
                                .padding(.horizontal, theme.z(10))
                                .frame(height: theme.z(24))
                                .background(Capsule().fill(filter == option ? theme.selection : .clear))
                                .overlay(Capsule().strokeBorder(filter == option ? theme.border : theme.border.opacity(0.45)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: theme.z(2)) {
                    ForEach(HubLayoutMode.allCases) { mode in
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) { layoutRaw = mode.rawValue }
                        } label: {
                            HStack(spacing: theme.z(5)) {
                                Image(systemName: mode.symbol).font(theme.font(size: 11))
                                Text(mode.label).font(theme.font(size: 12, weight: .medium))
                            }
                            .foregroundStyle(layoutMode == mode ? theme.textPrimary : theme.textSecondary)
                            .padding(.horizontal, theme.z(9))
                            .frame(height: theme.z(24))
                            .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                                .fill(layoutMode == mode ? theme.selection : .clear))
                        }
                        .buttonStyle(.plain)
                        .help("Show Session Hub as \(mode.label.lowercased())")
                    }
                }
                .padding(theme.z(2))
                .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.elevated))
                .overlay(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).strokeBorder(theme.border))
            }

            if layoutMode == .list {
                HubTotals(sections: sections, onSelect: onJumpBucket)
            }
        }
        .frame(maxWidth: layoutMode == .list ? theme.z(Self.columnWidth) : .infinity, alignment: .leading)
        .padding(.horizontal, theme.z(24))
        .padding(.top, theme.z(14))
        .padding(.bottom, theme.z(12))
        .frame(maxWidth: .infinity)
    }

    private func listBoard(sections: [HubBoardSection], now: Date, selected: String?, proxy: ScrollViewProxy) -> some View {
        AdaptiveScroll(.vertical) {
            VStack(alignment: .leading, spacing: theme.z(24)) {
                if !sections.contains(where: { $0.bucket == .needsYou }) {
                    HubEmptyNeedsYou(loaded: store.isLoaded)
                }
                ForEach(sections) { section in
                    sectionView(section.bucket, items: section.items, now: now, selected: selected)
                        .id("section-" + section.bucket.rawValue)
                }
            }
            .frame(maxWidth: theme.z(Self.columnWidth), alignment: .leading)
            .padding(.horizontal, theme.z(24))
            .padding(.top, theme.z(4))
            .padding(.bottom, theme.z(36))
            .frame(maxWidth: .infinity)
        }
    }

    /// Side-by-side Kanban Board: Needs you, Running, Finished columns with live counts.
    private func kanbanBoard(sections: [HubBoardSection], now: Date, selected: String?) -> some View {
        let columns: [(bucket: HubBucket, accent: Color)] = [
            (.needsYou, theme.accent),
            (.running, theme.contextBlue),
            (.finished, theme.success),
        ]
        return AdaptiveScroll(.horizontal, snapshotAlignment: .leading) {
            HStack(alignment: .top, spacing: theme.z(14)) {
                ForEach(columns, id: \.bucket) { col in
                    let items = sections.first(where: { $0.bucket == col.bucket })?.items ?? []
                    VStack(alignment: .leading, spacing: theme.z(10)) {
                        HStack(spacing: theme.z(7)) {
                            StatusDot(col.accent, size: 7.5)
                            Text(col.bucket.label)
                                .font(theme.font(size: 13, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text("\(items.count)")
                                .font(theme.font(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(col.bucket == .needsYou && !items.isEmpty ? col.accent : theme.textTertiary)
                                .padding(.horizontal, theme.z(6))
                                .frame(height: theme.z(18))
                                .background(Capsule().fill(col.bucket == .needsYou && !items.isEmpty ? col.accent.opacity(0.15) : theme.hover))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, theme.z(4))

                        AdaptiveScroll(.vertical) {
                            VStack(alignment: .leading, spacing: theme.z(10)) {
                                if items.isEmpty {
                                    Text(col.bucket == .needsYou ? "Nothing waiting on you" : "None")
                                        .font(theme.font(size: 12))
                                        .foregroundStyle(theme.textTertiary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(theme.z(12))
                                        .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                                            .strokeBorder(theme.border.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                                } else {
                                    ForEach(items) { item in
                                        card(item, now: now, selected: selected == item.id)
                                            .id(item.id)
                                    }
                                }
                            }
                            .padding(.bottom, theme.z(20))
                        }
                    }
                    .padding(theme.z(12))
                    .frame(width: theme.z(336), alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous).fill(theme.panel.opacity(theme.isDark ? 0.8 : 0.75)))
                    .overlay(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous).strokeBorder(theme.border.opacity(0.65)))
                }
            }
            .padding(.horizontal, theme.z(24))
            .padding(.bottom, theme.z(16))
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: Keyboard triage helpers

    private func quickApprove(_ item: HubCardItem) -> Bool {
        switch item.reason {
        case .permission(let request) where HubSorter.allowsQuickApproval(request):
            if item.isRoom, let rooms {
                Task { await rooms.reply(to: request, decision: .once) }
            } else {
                Task { await store.reply(to: request, decision: .once) }
            }
            return true
        case .plan(let request) where !item.isRoom:
            let mode = request.plan?.allowedProceedModes.first ?? .acceptEdits
            Task { await store.respondToPlan(request, decision: .proceed(mode)) }
            return true
        default:
            return false
        }
    }

    private func quickReject(_ item: HubCardItem) -> Bool {
        guard case .permission(let request) = item.reason, HubSorter.allowsQuickApproval(request) else { return false }
        if item.isRoom, let rooms {
            Task { await rooms.reply(to: request, decision: .reject) }
        } else {
            Task { await store.reply(to: request, decision: .reject) }
        }
        return true
    }

    private func quickComplete(_ item: HubCardItem) -> Bool {
        guard item.candidate.requests.isEmpty && !item.candidate.running && !item.candidate.completed else { return false }
        if let roomID = item.roomID {
            guard !item.candidate.roomNeedsUser else { return false }
            attention.marks.setCompleted(HubBoardSource.markID(room: roomID), true)
        } else {
            attention.setCompleted(item.id, true)
        }
        return true
    }

    // MARK: Sections

    @ViewBuilder
    private func sectionView(_ bucket: HubBucket, items: [HubCardItem], now: Date, selected: String?) -> some View {
        VStack(alignment: .leading, spacing: theme.z(10)) {
            if bucket == .old {
                oldHeader(count: items.count)
            } else {
                HubSectionHeader(title: bucket.label, count: items.count)
            }
            if bucket != .old || oldExpanded {
                VStack(alignment: .leading, spacing: theme.z(bucket == .old ? 2 : 10)) {
                    ForEach(items) { item in
                        card(item, now: now, selected: selected == item.id)
                            .id(item.id)
                    }
                }
            }
        }
    }

    private func oldHeader(count: Int) -> some View {
        HStack(spacing: theme.z(10)) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showOldStored.toggle() }
            } label: {
                HStack(spacing: theme.z(6)) {
                    Image(systemName: "chevron.right")
                        .font(theme.font(size: 9, weight: .bold))
                        .rotationEffect(.degrees(oldExpanded ? 90 : 0))
                        .frame(width: theme.z(10))
                    HubSectionHeader(title: HubBucket.old.label, count: count)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.textSecondary)
            .help(oldExpanded ? "Hide old sessions" : "Show old sessions")
            Spacer(minLength: theme.z(8))
            if oldExpanded {
                Toggle("Show archived", isOn: Binding(get: { showArchived }, set: { showArchivedStored = $0 }))
                    .toggleStyle(CompactSwitchStyle())
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    private func card(_ item: HubCardItem, now: Date, selected: Bool) -> some View {
        let select = {
            selection = item.id
            if !isSnapshot { boardFocused = true }
        }
        if item.isRoom {
            if let rooms, let roomID = item.roomID, let room = rooms.state(roomID) {
                if item.bucket == .old {
                    HubOldRow(item: item, title: room.spec.title, directory: room.spec.directory, date: item.candidate.lastActivity,
                              now: now, selected: selected, onOpen: { open(item) }, onSelect: select)
                } else {
                    HubRoomCard(rooms: rooms, room: room, item: item, now: now, selected: selected, attention: attention,
                                onOpen: { open(item) }, onSelect: select)
                }
            }
        } else if let session = store.session(item.id) {
            if item.bucket == .old {
                HubOldRow(item: item, title: session.title, directory: session.directory, date: session.info.updated, now: now,
                          selected: selected, onOpen: { open(item) }, onSelect: select,
                          onArchive: { archived in Task { await store.archive(session.id, archived: archived) } })
            } else {
                HubSessionCard(store: store, window: window, session: session, item: item, now: now, selected: selected,
                               attention: attention, onOpen: { open(item) }, onSelect: select)
            }
        }
    }

    // MARK: Keyboard

    /// Cards in the order Up and Down move through (Old only while it is shown).
    private func keyboardOrder(_ sections: [HubBoardSection]) -> [String] {
        sections.filter { $0.bucket != .old || oldExpanded }.flatMap { $0.items.map(\.id) }
    }

    private func move(_ step: Int, in order: [String], proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !order.isEmpty else { return .ignored }
        let next: String
        if let current = selection, let index = order.firstIndex(of: current) {
            next = order[min(max(index + step, 0), order.count - 1)]
        } else {
            next = step > 0 ? order[0] : order[order.count - 1]
        }
        selection = next
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(next) }
        return .handled
    }

    /// Opens a card: the session (Option: beside the one on screen) or the room.
    private func open(_ item: HubCardItem) {
        if let roomID = item.roomID, let rooms {
            window.openRoom(roomID, rooms: rooms)
        } else if NSEvent.modifierFlags.contains(.option), window.canOpenBeside(item.id, store: store) {
            window.openBeside(item.id, store: store)
        } else {
            window.open(item.id, store: store)
        }
    }
}

/// Fixed state for Session Hub snapshots: the time, the selected card, and whether Old and archived sessions show.
struct HubSnapshotOptions {
    var now: Date
    var selection: String?
    var oldExpanded = true
    var showArchived = true
    var layoutMode: HubLayoutMode? = nil
}

/// Space-bar Quick Peek preview panel for the selected Hub card.
private struct HubPeekBanner: View {
    let store: SessionStore
    var rooms: RoomsController?
    let item: HubCardItem
    let onOpen: () -> Void
    let onClose: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(8)) {
            HStack(spacing: theme.z(8)) {
                Image(systemName: "eye")
                    .font(theme.font(size: 11.5, weight: .semibold))
                    .foregroundStyle(theme.accent)
                Text("Quick peek")
                    .font(theme.font(size: 12, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text(title)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Open") { onOpen() }
                    .buttonStyle(SecondaryButtonStyle())
                IconButton("xmark", help: "Close peek (Space or Esc)", size: 22, action: onClose)
            }
            Text(previewText)
                .font(theme.font(size: 12.5, design: isCommand ? .monospaced : .default))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(theme.z(10))
                .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.codeBackground))
        }
        .padding(theme.z(12))
        .background(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous).strokeBorder(theme.accent.opacity(0.45)))
    }

    private var title: String {
        if let roomID = item.roomID { return rooms?.state(roomID)?.spec.title ?? "Room" }
        return store.session(item.id)?.title ?? "Session"
    }

    private var isCommand: Bool {
        if case .permission = item.reason { return true }
        return false
    }

    private var previewText: String {
        switch item.reason {
        case .permission(let req):
            let detail = req.detail.map { "\n" + PermissionDisplay.visible($0) } ?? ""
            return PermissionDisplay.visible(req.title) + detail
        case .plan(let req):
            return req.plan?.markdown ?? req.title
        case .question(let req):
            return req.questions?.map(\.text).joined(separator: "\n") ?? req.title
        default:
            if let roomID = item.roomID, let last = rooms?.state(roomID)?.board.last {
                return last.text
            }
            return store.lastAgentText(item.id) ?? "No messages yet."
        }
    }
}

/// Subtle bottom keyboard triage strip for Session Hub power users.
private struct HubKeyHintBar: View {
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(14)) {
            hint(["J", "K"], "Move")
            hint(["Space"], "Peek")
            hint(["Y"], "Allow")
            hint(["R"], "Reject")
            hint(["E"], "Reply")
            hint(["D"], "Done")
            hint(["\u{21A9}"], "Open")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.z(20))
        .frame(height: theme.z(30))
        .background(theme.panel.opacity(0.6))
        .overlay(alignment: .top) { HLine(color: theme.separator.opacity(0.7)) }
    }

    private func hint(_ caps: [String], _ label: String) -> some View {
        HStack(spacing: theme.z(5)) {
            KeyCaps(caps)
            Text(label)
                .font(theme.font(size: 11))
                .foregroundStyle(theme.textTertiary)
        }
    }
}

extension EnvironmentValues {
    @Entry var hubSnapshotOptions: HubSnapshotOptions? = nil
}

/// Section title with its count.
struct HubSectionHeader: View {
    let title: String
    let count: Int
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(7)) {
            Text(title)
                .font(theme.font(size: 13, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
            Text("\(count)")
                .font(theme.font(size: 12).monospacedDigit())
                .foregroundStyle(theme.textTertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The three counts at the top: Needs you, Running, Finished. Each scrolls to its section.
private struct HubTotals: View {
    let sections: [HubBoardSection]
    let onSelect: (HubBucket) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(10)) {
            ForEach([HubBucket.needsYou, .running, .finished], id: \.self) { bucket in
                let count = sections.first { $0.bucket == bucket }?.items.count ?? 0
                Button { onSelect(bucket) } label: {
                    VStack(alignment: .leading, spacing: theme.z(4)) {
                        Text(bucket.label)
                            .font(theme.font(size: 12))
                            .foregroundStyle(tint(bucket, count) ?? theme.textSecondary)
                        Text("\(count)")
                            .font(theme.font(size: 22, weight: .medium).monospacedDigit())
                            .foregroundStyle(tint(bucket, count) ?? theme.textPrimary)
                    }
                    .padding(.horizontal, theme.z(14))
                    .padding(.vertical, theme.z(11))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(fill(bucket, count)))
                    .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).strokeBorder(theme.border.opacity(0.7)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(count == 0)
                .help(count == 0 ? bucket.label : "Show \(bucket.label)")
                .accessibilityLabel("\(bucket.label): \(count)")
            }
        }
    }

    private func tint(_ bucket: HubBucket, _ count: Int) -> Color? {
        guard count > 0 else { return nil }
        switch bucket {
        case .needsYou: return theme.accent
        case .running, .finished, .old: return nil
        }
    }

    private func fill(_ bucket: HubBucket, _ count: Int) -> Color {
        bucket == .needsYou && count > 0 ? theme.accent.opacity(theme.isDark ? 0.12 : 0.08) : theme.elevated
    }
}

/// Shown in place of the Needs you section when nothing waits on the user.
private struct HubEmptyNeedsYou: View {
    let loaded: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(10)) {
            Image(systemName: loaded ? "checkmark.circle" : "hourglass")
                .font(theme.font(size: 14))
                .foregroundStyle(loaded ? theme.success : theme.textTertiary)
            Text(loaded ? "Nothing is waiting on you." : "Loading sessions")
                .font(theme.font(size: 13))
                .foregroundStyle(theme.textSecondary)
        }
        .padding(.horizontal, theme.z(2))
    }
}
