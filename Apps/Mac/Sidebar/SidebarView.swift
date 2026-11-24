import SwiftUI
import EnsembleKit

/// Left sidebar: New session, Session Hub, Scheduled, search, pinned sessions, rooms, the session list (grouped by
/// project, state or date), Settings. Rows show a needs-you badge, a working spinner, or a failed, unread or
/// completed mark. Option-click or Open in Split shows a session beside the one on screen.
struct SidebarView: View {
    let store: SessionStore
    @Bindable var window: WindowState
    /// Rooms; nil before the app has made the controller.
    var rooms: RoomsController?
    /// Search / palette / shortcuts controller for quick buttons in the sidebar.
    var search: SearchCenter?
    /// Snapshots pass a fixed grouping; the app uses the saved choice.
    var groupingOverride: SidebarGrouping?
    @Environment(\.theme) private var theme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.isSnapshot) private var isSnapshot
    /// Snapshots inject their own; the app uses `AttentionCenter.shared`.
    @Environment(AttentionCenter.self) private var injectedAttention: AttentionCenter?

    @AppStorage(AttentionSettings.Key.sidebarGrouping) private var groupingRaw = SidebarGrouping.project.rawValue
    @AppStorage(AttentionSettings.Key.sidebarSort) private var sortRaw = SidebarSort.recent.rawValue

    @State private var renaming: SessionModel?
    @State private var renameText = ""
    @State private var deleting: SessionModel?

    private var attention: AttentionCenter { injectedAttention ?? .shared }
    private var grouping: SidebarGrouping { groupingOverride ?? SidebarGrouping(rawValue: groupingRaw) ?? .project }
    private var sort: SidebarSort { SidebarSort(rawValue: sortRaw) ?? .recent }

    var body: some View {
        let snapshots = store.attentionSnapshots()
        let entries = store.sidebarEntries(snapshots: snapshots, marks: attention.marks).filter { $0.matches(window.searchText) }
        let arrangement = SidebarArrangement.arrange(entries, grouping: grouping, sort: sort)
        let prompts = Dictionary(snapshots.map { ($0.id, $0.prompts.count) }, uniquingKeysWith: { a, _ in a })

        VStack(alignment: .leading, spacing: 0) {
            // Title bar area: traffic lights and the sidebar toolbar button live here.
            Color.clear.frame(height: 46)

            // Ensemble brand bar with Constellation emblem, Notification Inbox bell, and command palette trigger.
            HStack(spacing: theme.z(8)) {
                ConstellationMark(size: 20, badge: true)
                Text("Ensemble")
                    .font(theme.font(size: 14, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: theme.z(4))
                NotificationBellButton(store: store, window: window, rooms: rooms)
                if let search {
                    IconButton("command", help: "Command palette (Shift-Command-P)", size: 24) {
                        search.show(.palette)
                    }
                }
            }
            .padding(.horizontal, theme.z(14))
            .padding(.bottom, theme.z(10))

            // Dual Quick-Launch: start a solo session or gather a multi-agent room in one click.
            HStack(spacing: theme.z(6)) {
                SidebarQuickAction(symbol: "plus", title: "Session", tint: theme.accent, filled: true, help: "New session (Command-N)") {
                    window.beginNewSession()
                }
                if let rooms {
                    SidebarQuickAction(symbol: "person.3", title: "Room", tint: theme.accentSecondary, filled: false, help: "New room (Shift-Command-N)") {
                        rooms.beginNewRoom()
                    }
                }
            }
            .padding(.horizontal, theme.z(10))
            .padding(.bottom, theme.z(10))

            VStack(spacing: theme.z(1)) {
                // The Hub's Needs you count: open prompts, plans and questions, failed turns and closing questions,
                // and rooms waiting on a decision (room agents' sessions count inside their room).
                SidebarNavRow(symbol: "square.grid.2x2", title: "Session Hub", selected: window.route == .hub,
                              badge: HubBoardSource(store: store, marks: attention.marks, rooms: rooms).needsYouCount()) {
                    window.route = .hub
                }
                SidebarNavRow(symbol: "clock", title: "Scheduled", selected: window.route == .scheduled,
                              trailing: (ScheduleCenter.shared.scheduler?.activeTaskCount).flatMap { $0 > 0 ? "\($0)" : nil }) {
                    window.route = .scheduled
                }
                SidebarNavRow(symbol: "chart.bar", title: "Usage", selected: window.route == .usage) {
                    window.route = .usage
                }
            }
            .padding(.horizontal, theme.z(8))

            InputField("Search sessions", text: $window.searchText, icon: "magnifyingglass", height: theme.z(28))
                .padding(.horizontal, theme.z(10))
                .padding(.top, theme.z(10))
                .padding(.bottom, theme.z(4))

            AdaptiveScroll(.vertical) {
                VStack(alignment: .leading, spacing: theme.z(14)) {
                    if !arrangement.pinned.isEmpty {
                        pinnedSection(arrangement.pinned, prompts: prompts)
                    }
                    if let rooms, showsRooms(rooms) {
                        RoomsSidebarSection(controller: rooms, search: window.searchText, isShowingRoom: window.route == .room,
                                            onSelect: { window.openRoom($0, rooms: rooms) },
                                            onNewRoom: { rooms.beginNewRoom() },
                                            collapsed: isCollapsed("rooms"), onToggle: { toggle("rooms") })
                    }
                    if !arrangement.groups.isEmpty || (store.isLoaded && !store.projects.isEmpty) {
                        sessionsSection(arrangement.groups, prompts: prompts)
                    }
                    if arrangement.isEmpty && store.isLoaded {
                        Text(window.searchText.isEmpty ? "No sessions yet" : "No matches")
                            .font(theme.font(size: 12.5))
                            .foregroundStyle(theme.textTertiary)
                            .padding(.horizontal, theme.z(10))
                            .padding(.top, theme.z(8))
                    }
                }
                .padding(.horizontal, theme.z(8))
                .padding(.top, theme.z(10))
                .padding(.bottom, theme.z(16))
            }
            .frame(maxHeight: .infinity, alignment: .top)

            HLine(color: theme.separator.opacity(0.6))
                .padding(.horizontal, theme.z(10))
            footer
        }
        .background(theme.canvas)
        .background {
            if !isSnapshot { AttentionWindowReader { attention.registerMainWindow($0) } }
        }
        .task(id: ObjectIdentifier(store)) {
            guard !isSnapshot else { return }
            attention.registerOpenWindow { openWindow(id: "main") }
            attention.attach(store: store, window: window)
        }
        .alert("Rename session", isPresented: renameShown) {
            TextField("Title", text: $renameText)
            Button("Rename") {
                if let session = renaming { Task { await store.rename(session.id, to: renameText) } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Delete this session?", isPresented: deleteShown, presenting: deleting) { session in
            Button("Delete \"\(session.title)\"", role: .destructive) {
                let id = session.id
                Task {
                    await store.delete(id)
                    if store.session(id) == nil { attention.forget(id) }
                }
                deleting = nil
            }
        } message: { _ in
            Text("The transcript is removed from the engine. This cannot be undone.")
        }
    }

    // MARK: Sections

    private func pinnedSection(_ entries: [SidebarEntry], prompts: [String: Int]) -> some View {
        let collapsed = isCollapsed("pinned")
        return VStack(alignment: .leading, spacing: theme.z(1)) {
            SidebarSectionHeader(title: "Pinned", collapsed: collapsed, onToggle: { toggle("pinned") }) {
                EmptyView()
            }
            if !collapsed {
                ForEach(entries) { entry in
                    sessionRow(entry, prompts: prompts[entry.id] ?? 0, showsFolder: true)
                }
            }
        }
    }

    private func sessionsSection(_ groups: [SidebarGroup], prompts: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: theme.z(4)) {
            SidebarSectionHeader(title: "Sessions", collapsed: nil, onToggle: {}) {
                GroupAndSortMenu(grouping: $groupingRaw, sort: $sortRaw)
            }
            VStack(alignment: .leading, spacing: theme.z(14)) {
                ForEach(groups) { group in
                    groupSection(group, prompts: prompts)
                }
            }
        }
    }

    private func groupSection(_ group: SidebarGroup, prompts: [String: Int]) -> some View {
        let collapsed = isCollapsed(group.id)
        return VStack(alignment: .leading, spacing: theme.z(1)) {
            switch group.kind {
            case .project(let directory):
                SidebarGroupHeader(icon: .symbol("folder"), title: group.title, help: Format.abbreviatedPath(directory),
                                   collapsed: collapsed, onToggle: { toggle(group.id) },
                                   onNew: { window.beginNewSession(in: directory) })
            case .state(let state):
                SidebarGroupHeader(icon: stateIcon(state), title: group.title, help: nil,
                                   collapsed: collapsed, onToggle: { toggle(group.id) })
            case .date:
                SidebarGroupHeader(icon: .symbol("calendar"), title: group.title, help: nil,
                                   collapsed: collapsed, onToggle: { toggle(group.id) })
            }
            if !collapsed {
                ForEach(group.entries) { entry in
                    sessionRow(entry, prompts: prompts[entry.id] ?? 0, showsFolder: grouping != .project)
                }
            }
        }
    }

    /// The Rooms section shows once rooms have loaded; while searching, only when a room matches.
    private func showsRooms(_ rooms: RoomsController) -> Bool {
        rooms.isLoaded && (window.searchText.isEmpty || !RoomsSidebarSection.matching(rooms.rooms, window.searchText).isEmpty)
    }

    private func stateIcon(_ state: SidebarStateGroup) -> SidebarGroupHeader.Icon {
        switch state {
        case .needsYou: .dot(theme.accent)
        case .running: .symbol("circle.dotted")
        case .unread: .dot(theme.contextBlue)
        case .idle: .dot(theme.textTertiary.opacity(0.6))
        case .completed: .symbol("checkmark")
        }
    }

    private func isCollapsed(_ id: String) -> Bool {
        window.collapsedProjects.contains(id) && window.searchText.isEmpty
    }

    private func toggle(_ id: String) {
        if window.collapsedProjects.contains(id) { window.collapsedProjects.remove(id) } else { window.collapsedProjects.insert(id) }
    }

    // MARK: Rows

    @ViewBuilder
    private func sessionRow(_ entry: SidebarEntry, prompts: Int, showsFolder: Bool) -> some View {
        if let session = store.session(entry.id) {
            let selectedID = store.selected.map { $0.info.parentID ?? $0.id }
            let colors = (store.sessionAgentIDs[session.id] ?? []).compactMap { store.agents[$0] }.map { Color(hexString: $0.colorHex) }
            SessionRow(session: session,
                       selected: window.route == .session && !window.showNewSession && selectedID == session.id,
                       status: entry.status,
                       needsYou: prompts,
                       folder: showsFolder ? Format.folderName(session.directory) : nil,
                       agentColors: colors) {
                // Option-click opens it beside the session on screen (split view).
                if NSEvent.modifierFlags.contains(.option), window.canOpenBeside(session.id, store: store) {
                    window.openBeside(session.id, store: store)
                } else {
                    window.open(session.id, store: store)
                }
            }
            .contextMenu { rowMenu(session, entry: entry) }
            // Drag onto the conversation to open it beside what is on screen (split view).
            .onDrag { SessionDrag.provider(for: session.id) }
        }
    }

    @ViewBuilder
    private func rowMenu(_ session: SessionModel, entry: SidebarEntry) -> some View {
        let id = session.id
        Button(window.split.contains(sessionID: id) ? "Show in Split" : "Open in Split") { window.openBeside(id, store: store) }
            .disabled(!window.canOpenBeside(id, store: store))
        Divider()
        Button(entry.pinned ? "Unpin" : "Pin") { attention.setPinned(id, !entry.pinned) }
        Button("Rename") {
            renameText = session.title
            renaming = session
        }
        Divider()
        if attention.marks.isUnread(id) {
            Button("Mark as read") { attention.setUnread(id, false) }
        } else {
            Button("Mark as unread") { attention.setUnread(id, true) }
        }
        if attention.marks.isCompleted(id) {
            Button("Mark as not completed") { attention.setCompleted(id, false) }
        } else {
            Button("Mark as completed") { attention.setCompleted(id, true) }
        }
        Divider()
        Button("Reveal in Finder") {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.directory)
        }
        Divider()
        Button("Archive") { Task { await store.archive(id) } }
        Button("Delete", role: .destructive) { deleting = session }
        Divider()
        PowerMenuItems(holder: .session(id))
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: theme.z(4)) {
            Button {
                if window.route == .settings { window.closeSettings() } else { window.openSettings() }
            } label: {
                HStack(spacing: theme.z(7)) {
                    Image(systemName: "gearshape")
                        .font(theme.font(size: 13))
                        .foregroundStyle(theme.textSecondary)
                    Text("Settings")
                        .font(theme.font(size: 12.5))
                        .foregroundStyle(theme.textSidebar)
                }
                .padding(.horizontal, theme.z(8))
                .frame(height: theme.z(28))
            }
            .buttonStyle(RowButtonStyle())
            .fixedSize()
            .help("Settings (Command-,)")

            if let search {
                IconButton("keyboard", help: "Keyboard shortcuts (Command-/)", size: 26) {
                    search.show(.shortcuts)
                }
            }

            Spacer(minLength: theme.z(4))

            // Settings never gets cut; the engine pill drops its words before it would be.
            ViewThatFits(in: .horizontal) {
                enginePill(showsLabel: true)
                enginePill(showsLabel: false)
            }
            .help(store.isPreview ? "Using built-in sample data. No engine is connected." : "OpenCode engine")
        }
        .padding(.horizontal, theme.z(8))
        .padding(.vertical, theme.z(8))
    }

    private func enginePill(showsLabel: Bool) -> some View {
        HStack(spacing: theme.z(5)) {
            StatusDot(engineColor, size: 6)
            if showsLabel {
                Text(engineLabel)
                    .font(theme.font(size: 11, weight: .medium))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, theme.z(showsLabel ? 8 : 7))
        .frame(height: theme.z(22))
        .background(Capsule().fill(theme.elevated.opacity(theme.isDark ? 0.85 : 0.9)))
        .overlay(Capsule().strokeBorder(theme.border.opacity(0.6)))
    }

    private var engineLabel: String {
        if store.isPreview { return "Preview data" }
        if let version = store.engineVersion { return "Engine \(version)" }
        return "Engine offline"
    }

    private var engineColor: Color {
        if store.isPreview { return theme.warning }
        return store.engineVersion == nil ? theme.danger : theme.success
    }

    private var renameShown: Binding<Bool> {
        Binding(get: { renaming != nil && !isSnapshot }, set: { if !$0 { renaming = nil } })
    }

    private var deleteShown: Binding<Bool> {
        Binding(get: { deleting != nil && !isSnapshot }, set: { if !$0 { deleting = nil } })
    }
}

/// Compact split quick-launch button at the top of the sidebar (Session / Room).
struct SidebarQuickAction: View {
    let symbol: String
    let title: String
    let tint: Color
    var filled: Bool
    let help: String
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.z(5)) {
                Image(systemName: symbol)
                    .font(theme.font(size: 11, weight: .semibold))
                Text(title)
                    .font(theme.font(size: 12.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(filled ? theme.onAccent : theme.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: theme.z(30))
            .background(
                RoundedRectangle(cornerRadius: theme.z(8), style: .continuous)
                    .fill(filled ? tint.opacity(hovering ? 0.92 : 1) : (hovering ? theme.elevatedHover : theme.elevated))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.z(8), style: .continuous)
                    .strokeBorder(filled ? Color.white.opacity(theme.isDark ? 0.16 : 0.2) : tint.opacity(hovering ? 0.55 : 0.35), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// New session, Session Hub, Scheduled and Usage rows.
struct SidebarNavRow: View {
    let symbol: String
    let title: String
    var selected = false
    var accentIcon = false
    var badge = 0
    var trailing: String?
    var shortcut: String?
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.z(9)) {
                if accentIcon {
                    Image(systemName: symbol)
                        .font(theme.font(size: 10, weight: .bold))
                        .foregroundStyle(theme.onAccent)
                        .frame(width: theme.z(18), height: theme.z(18))
                        .background(Circle().fill(theme.accent))
                } else {
                    Image(systemName: symbol)
                        .font(theme.font(size: 13))
                        .foregroundStyle(selected ? theme.textPrimary : theme.textSecondary)
                        .frame(width: theme.z(18))
                }
                Text(title)
                    .font(theme.font(size: 13, weight: accentIcon ? .medium : .regular))
                    .foregroundStyle(selected ? theme.textPrimary : theme.textSidebar)
                Spacer(minLength: theme.z(4))
                if badge > 0 {
                    CountBadge(badge)
                } else if let shortcut, hovering {
                    Text(shortcut)
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                } else if let trailing {
                    Text(trailing)
                        .font(theme.font(size: 11.5).monospacedDigit())
                        .foregroundStyle(theme.textTertiary)
                }
            }
            .padding(.horizontal, theme.z(8))
            .frame(height: theme.z(30))
        }
        .buttonStyle(RowButtonStyle(selected: selected, accentBar: true))
        .onHover { hovering = $0 }
    }
}

/// One session in the sidebar: agent dots, title (and its folder when the list is not grouped by project),
/// then one mark: a needs-you badge, the working spinner, a red failed dot, a blue unread dot, a completed
/// check, or the age.
struct SessionRow: View {
    let session: SessionModel
    let selected: Bool
    let status: SidebarRowStatus
    let needsYou: Int
    var folder: String?
    let agentColors: [Color]
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.z(8)) {
                if !agentColors.isEmpty {
                    HStack(spacing: theme.z(-2)) {
                        ForEach(Array(agentColors.prefix(4).enumerated()), id: \.offset) { _, color in
                            Circle()
                                .fill(color)
                                .frame(width: theme.z(7), height: theme.z(7))
                                .overlay(Circle().stroke(selected ? theme.selection : theme.sidebar, lineWidth: 1.5))
                        }
                    }
                }
                // The folder shows only when it fits whole next to the whole title; otherwise the title alone.
                ViewThatFits(in: .horizontal) {
                    if let folder {
                        HStack(spacing: theme.z(6)) {
                            title
                            Text(folder)
                                .font(theme.font(size: 11.5))
                                .foregroundStyle(theme.textTertiary)
                                .lineLimit(1)
                        }
                        .fixedSize()
                    }
                    title
                }
                Spacer(minLength: theme.z(6))
                trailing
            }
            .padding(.leading, theme.z(30))
            .padding(.trailing, theme.z(10))
            .frame(height: theme.z(30))
        }
        .buttonStyle(RowButtonStyle(selected: selected, accentBar: true))
        .help(Format.abbreviatedPath(session.directory))
        .accessibilityLabel(accessibilityText)
    }

    private var title: some View {
        Text(session.title)
            .font(theme.font(size: 13))
            .foregroundStyle(titleColor)
            .lineLimit(1)
    }

    private var titleColor: Color {
        if selected { return theme.textPrimary }
        return status == .completed ? theme.textTertiary : theme.textSidebar
    }

    @ViewBuilder private var trailing: some View {
        switch status {
        case .needsYou:
            CountBadge(max(needsYou, 1))
        case .running:
            Spinner(size: 11)
                .frame(width: theme.z(17))
        case .failed:
            mark(theme.danger)
        case .unread:
            mark(theme.contextBlue)
        case .completed:
            Image(systemName: "checkmark")
                .font(theme.font(size: 10, weight: .semibold))
                .foregroundStyle(theme.textTertiary)
                .frame(width: theme.z(17))
        case .idle:
            Text(Format.relative(session.info.updated))
                .font(theme.font(size: 11.5).monospacedDigit())
                .foregroundStyle(theme.textTertiary)
        }
    }

    /// A dot centred where the badge and spinner sit, so marks line up down the list.
    private func mark(_ color: Color) -> some View {
        StatusDot(color, size: 7)
            .frame(width: theme.z(17), height: theme.z(17))
    }

    private var accessibilityText: String {
        var parts = [session.title]
        if let folder { parts.append(folder) }
        switch status {
        case .needsYou: parts.append(needsYou == 1 ? "1 waiting for you" : "\(needsYou) waiting for you")
        case .running: parts.append("running")
        case .failed: parts.append("failed")
        case .unread: parts.append("unread")
        case .completed: parts.append("completed")
        case .idle: break
        }
        return parts.joined(separator: ", ")
    }
}
