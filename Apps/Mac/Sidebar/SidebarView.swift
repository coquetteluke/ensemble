import SwiftUI
import AppKit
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

    /// The session whose row is a title field right now (Rename in the row's menu).
    @State private var renamingID: String?
    /// What is typed in that field so far (nil until it shows). Kept here, not in the row, so it survives the row
    /// moving to another group (grouping by state or date) while the field is open.
    @State private var renameDraft: String?
    /// The user's own folder order (`AttentionSettings.sidebarFolderOrder`), kept in step with UserDefaults.
    @State private var savedFolderOrder = AttentionSettings.sidebarFolderOrder
    /// The folder header being dragged, and the folder it would land next to.
    @State private var draggingFolder: String?
    @State private var folderDropTarget: String?
    /// Watches for the end of a folder drag (`beginFolderDrag`).
    @State private var folderDragWatch: Task<Void, Never>?

    private var attention: AttentionCenter { injectedAttention ?? .shared }
    private var grouping: SidebarGrouping { groupingOverride ?? SidebarGrouping(rawValue: groupingRaw) ?? .project }
    private var sort: SidebarSort { SidebarSort(rawValue: sortRaw) ?? .recent }
    /// Snapshots always show the automatic order.
    private var folderOrder: [String] { isSnapshot ? [] : savedFolderOrder }

    var body: some View {
        let snapshots = store.attentionSnapshots()
        let allEntries = AttentionCenter.listedEntries(store.sidebarEntries(snapshots: snapshots, marks: attention.marks),
                                                       store: store, rooms: rooms)
        let entries = allEntries.filter { $0.matches(window.searchText) }
        let arrangement = SidebarArrangement.arrange(entries, grouping: grouping, sort: sort, parents: store.sessionParents,
                                                     folderOrder: folderOrder)
        let prompts = Dictionary(snapshots.map { ($0.id, $0.prompts.count) }, uniquingKeysWith: { a, _ in a })
        // Folder moves work on every folder, also those a search hides.
        let folders = grouping != .project ? [] : window.searchText.isEmpty ? arrangement.groups.map(\.id)
            : SidebarArrangement.arrange(allEntries, grouping: .project, sort: sort, folderOrder: folderOrder).groups.map(\.id)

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

            InputField("Search sessions", text: $window.searchText, icon: "magnifyingglass", height: 28)
                .overlay(alignment: .trailing) {
                    if !window.searchText.isEmpty && !isSnapshot {
                        Button {
                            window.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(theme.font(size: 12))
                                .foregroundStyle(theme.textTertiary)
                                .padding(theme.z(4))
                                .background(Circle().fill(theme.sidebar))
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, theme.z(5))
                        .help("Clear search")
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, theme.z(10))
                .padding(.top, theme.z(10))
                .padding(.bottom, theme.z(4))

            AdaptiveScroll(.vertical) {
                VStack(alignment: .leading, spacing: theme.z(14)) {
                    if !arrangement.pinnedRows.isEmpty {
                        pinnedSection(arrangement.pinnedRows, prompts: prompts)
                    }
                    if let rooms, showsRooms(rooms) {
                        RoomsSidebarSection(controller: rooms, search: window.searchText, isShowingRoom: window.route == .room,
                                            onSelect: { window.openRoom($0, rooms: rooms) },
                                            onNewRoom: { rooms.beginNewRoom() },
                                            collapsed: isCollapsed("rooms"), onToggle: { toggle("rooms") },
                                            onDeleted: { id in
                                                window.openTabs.removeAll { $0 == .room(id) }
                                                window.closedTabs.removeAll { $0 == .room(id) }
                                            })
                    }
                    if !arrangement.groups.isEmpty || (store.isLoaded && !store.projects.isEmpty) {
                        sessionsSection(arrangement.groups, folders: folders, prompts: prompts)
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
        // The search overlay and the command palette dim the whole window: a secondary click on the dimmed sidebar
        // must not open the menu of the row underneath.
        .environment(\.rowMenusSuspended, search?.overlay != nil)
        .background {
            if !isSnapshot { AttentionWindowReader { attention.registerMainWindow($0) } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            let stored = AttentionSettings.sidebarFolderOrder
            if stored != savedFolderOrder { savedFolderOrder = stored }
        }
        .task(id: ObjectIdentifier(store)) {
            guard !isSnapshot else { return }
            attention.registerOpenWindow { openWindow(id: "main") }
            attention.attach(store: store, window: window)
        }
    }

    // MARK: Sections

    private func pinnedSection(_ rows: [SidebarTreeRow], prompts: [String: Int]) -> some View {
        let collapsed = isCollapsed(Self.pinnedKey)
        return VStack(alignment: .leading, spacing: theme.z(1)) {
            SidebarSectionHeader(title: "Pinned", collapsed: collapsed, onToggle: { toggle(Self.pinnedKey) }) {
                EmptyView()
            }
            if !collapsed {
                ForEach(SidebarTree.visible(rows, folded: foldedLinks)) { row in
                    sessionRow(row, prompts: prompts[row.id] ?? 0, showsFolder: true)
                }
            }
        }
    }

    private func sessionsSection(_ groups: [SidebarGroup], folders: [String], prompts: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: theme.z(4)) {
            SidebarSectionHeader(title: "Sessions", collapsed: nil, onToggle: {}) {
                GroupAndSortMenu(grouping: $groupingRaw, sort: $sortRaw,
                                 hasManualFolderOrder: !folderOrder.isEmpty,
                                 onClearFolderOrder: { saveFolderOrder([]) })
            }
            VStack(alignment: .leading, spacing: theme.z(14)) {
                ForEach(groups) { group in
                    groupSection(group, folders: folders, prompts: prompts)
                }
            }
        }
    }

    private func groupSection(_ group: SidebarGroup, folders: [String], prompts: [String: Int]) -> some View {
        let collapsed = isCollapsed(group.id)
        let movable = grouping == .project && !isSnapshot
        let section = VStack(alignment: .leading, spacing: theme.z(1)) {
            switch group.kind {
            case .project(let directory):
                SidebarGroupHeader(icon: .symbol("folder"), title: group.title, help: Format.abbreviatedPath(directory),
                                   collapsed: collapsed, onToggle: { toggle(group.id) },
                                   onNew: { window.beginNewSession(in: directory) },
                                   move: movable ? SidebarGroupHeader.Move(
                                       canMoveUp: SidebarFolderOrder.canMove(group.id, by: -1, shown: folders),
                                       canMoveDown: SidebarFolderOrder.canMove(group.id, by: 1, shown: folders),
                                       onMove: { step in moveFolder(group.id, by: step, folders: folders) },
                                       onDragStart: { beginFolderDrag(group.id) }) : nil)
            case .state(let state):
                SidebarGroupHeader(icon: stateIcon(state), title: group.title, help: nil,
                                   collapsed: collapsed, onToggle: { toggle(group.id) })
            case .date:
                SidebarGroupHeader(icon: .symbol("calendar"), title: group.title, help: nil,
                                   collapsed: collapsed, onToggle: { toggle(group.id) })
            }
            if !collapsed {
                ForEach(SidebarTree.visible(group.rows, folded: foldedLinks)) { row in
                    sessionRow(row, prompts: prompts[row.id] ?? 0, showsFolder: grouping != .project)
                }
            }
        }
        return section
            .overlay(alignment: dropsAfter(group.id, folders: folders) ? .bottom : .top) {
                if folderDropTarget == group.id, draggingFolder != nil, draggingFolder != group.id {
                    Capsule()
                        .fill(theme.accent)
                        .frame(height: theme.z(2))
                        .padding(.horizontal, theme.z(6))
                        .offset(y: theme.z(dropsAfter(group.id, folders: folders) ? 8 : -8))
                        .allowsHitTesting(false)
                }
            }
            .modifier(FolderDropModifier(enabled: movable, delegate: FolderDropDelegate(
                target: group.id, dragging: $draggingFolder, dropTarget: $folderDropTarget,
                onDrop: { dragged in
                    let after = dropsAfter(group.id, dragged: dragged, folders: folders)
                    saveFolderOrder(SidebarFolderOrder.moving(dragged, to: group.id, after: after, shown: folders, saved: folderOrder))
                })))
    }

    /// Remembers which folder is being dragged, and forgets it when the mouse button comes up. A drag that ends
    /// without a drop (released over the chat, or Escape) tells nobody, and a folder left "being dragged" would make
    /// the next unrelated drag of some text over the sidebar look like a folder move.
    private func beginFolderDrag(_ folder: String) {
        draggingFolder = folder
        folderDropTarget = nil
        folderDragWatch?.cancel()
        folderDragWatch = Task { @MainActor in
            // The press that started the drag is still down; give it a moment to be seen, then wait for the release.
            try? await Task.sleep(for: .milliseconds(150))
            while !Task.isCancelled, NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // A drop on a folder is handled first (`FolderDropDelegate.performDrop`); this clears what is left.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            draggingFolder = nil
            folderDropTarget = nil
        }
    }

    /// A folder dragged down lands after the folder it is dropped on; dragged up, before it.
    private func dropsAfter(_ target: String, dragged: String? = nil, folders: [String]) -> Bool {
        guard let dragged = dragged ?? draggingFolder, let from = folders.firstIndex(of: dragged),
              let to = folders.firstIndex(of: target) else { return false }
        return from < to
    }

    private func moveFolder(_ folder: String, by step: Int, folders: [String]) {
        saveFolderOrder(SidebarFolderOrder.moving(folder, by: step, shown: folders, saved: folderOrder))
    }

    private func saveFolderOrder(_ order: [String]) {
        guard !isSnapshot else { return }
        savedFolderOrder = order
        AttentionSettings.sidebarFolderOrder = order
    }

    /// Sessions whose linked sessions are folded away (ignored while searching, like folded groups).
    private var foldedLinks: Set<String> {
        guard window.searchText.isEmpty else { return [] }
        return Set(window.collapsedProjects.compactMap { key in
            key.hasPrefix(Self.linksKeyPrefix) ? String(key.dropFirst(Self.linksKeyPrefix.count)) : nil
        })
    }

    /// Fold keys for linked sessions share `collapsedProjects` with folder paths; folder paths start with "/". The kit
    /// owns the keys, so Command-1 to 9 (`SidebarArrangement.visibleOrder`) fold exactly what the sidebar folds.
    static let linksKeyPrefix = SidebarArrangement.linksFoldKeyPrefix
    /// The Pinned section's fold key.
    static let pinnedKey = SidebarArrangement.pinnedFoldKey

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

    /// Folds are ignored while searching, so a click on a header or chevron then changes nothing: it would otherwise
    /// flip, unseen, the fold that comes back (and that Command-1 to 9 follow) when the search is cleared.
    private func toggle(_ id: String) {
        guard window.searchText.isEmpty else { return }
        if window.collapsedProjects.contains(id) { window.collapsedProjects.remove(id) } else { window.collapsedProjects.insert(id) }
    }

    // MARK: Rows

    @ViewBuilder
    private func sessionRow(_ row: SidebarTreeRow, prompts: Int, showsFolder: Bool) -> some View {
        let entry = row.entry
        let foldKey = Self.linksKeyPrefix + entry.id
        if let session = store.session(entry.id), renamingID == session.id {
            SessionRenameRow(title: session.title, depth: row.depth, kept: $renameDraft,
                             onCommit: { text, returnKeyboard in
                                 renamingID = nil
                                 renameDraft = nil
                                 if let title = SessionMenu.cleanedTitle(text, current: session.title) {
                                     let id = session.id
                                     Task { await store.rename(id, to: title) }
                                 }
                                 // Return ends the rename, so typing goes on in the message box.
                                 if returnKeyboard { window.composerFocusToken &+= 1 }
                             },
                             onCancel: {
                                 renamingID = nil
                                 renameDraft = nil
                                 window.composerFocusToken &+= 1
                             })
        } else if let session = store.session(entry.id) {
            let selectedID = store.selected.map { $0.info.parentID ?? $0.id }
            let colors = (store.sessionAgentIDs[session.id] ?? []).compactMap { store.agents[$0] }.map { Color(hexString: $0.colorHex) }
            SessionRow(session: session,
                       selected: window.route == .session && selectedID == session.id,
                       status: entry.status,
                       needsYou: prompts,
                       folder: showsFolder ? Format.folderName(session.directory) : nil,
                       agentColors: colors,
                       depth: row.depth,
                       linksFolded: row.hasChildren ? isCollapsed(foldKey) : nil,
                       onToggleLinks: { toggle(foldKey) }) {
                // Option-click opens it beside the session on screen (split view).
                if NSEvent.modifierFlags.contains(.option), window.canOpenBeside(session.id, store: store) {
                    window.openBeside(session.id, store: store)
                } else {
                    window.open(session.id, store: store)
                }
            }
            .modifier(SessionRowMenu(store: store, window: window, session: session, pinned: entry.pinned,
                                     attention: attention,
                                     onRename: {
                                         let id = session.id
                                         // After the menu has closed, or its closing takes the keyboard back from the field.
                                         DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                             renameDraft = nil
                                             renamingID = id
                                         }
                                     }))
            // Drag onto the conversation to open it beside what is on screen (split view).
            .onDrag { SessionDrag.provider(for: session.id) }
        }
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
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.horizontal, theme.z(8))
                .frame(height: theme.z(28))
            }
            .buttonStyle(RowButtonStyle(cornerRadius: theme.z(7)))
            .fixedSize()
            .help("Settings (Command-,)")
            .layoutPriority(1)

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
                    .lineLimit(1)
                Spacer(minLength: theme.z(4))
                if badge > 0 {
                    CountBadge(badge)
                        .fixedSize()
                } else if let shortcut, hovering {
                    Text(shortcut)
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize()
                } else if let trailing {
                    Text(trailing)
                        .font(theme.font(size: 11.5).monospacedDigit())
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, theme.z(8))
            .frame(height: theme.z(30))
        }
        .buttonStyle(RowButtonStyle(selected: selected, cornerRadius: theme.z(7), accentBar: true))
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
    /// How many linked-session levels the row sits under (indented one step per level).
    var depth = 0
    /// nil when no sessions are nested under this one; otherwise whether they are folded away.
    var linksFolded: Bool?
    var onToggleLinks: () -> Void = {}
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    /// Indent per linked-session level; deeper levels stop indenting so titles keep room in a narrow sidebar.
    static let indentStep: CGFloat = 18
    static let maxIndentLevels = 6

    var body: some View {
        let dotRing = selected ? theme.selection : (hovering ? theme.hover : theme.sidebar)
        let indent = theme.z(35 + Self.indentStep * CGFloat(min(depth, Self.maxIndentLevels)))
        Button(action: action) {
            HStack(spacing: theme.z(8)) {
                if !agentColors.isEmpty {
                    HStack(spacing: theme.z(-2)) {
                        ForEach(Array(agentColors.prefix(4).enumerated()), id: \.offset) { _, color in
                            Circle()
                                .fill(color)
                                .frame(width: theme.z(7), height: theme.z(7))
                                .overlay(Circle().stroke(dotRing, lineWidth: theme.z(1.5)))
                        }
                    }
                    .fixedSize()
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
                if let linksFolded {
                    linksChevron(folded: linksFolded)
                        .padding(.leading, theme.z(-5))
                }
                Spacer(minLength: theme.z(6))
                trailing
                    .fixedSize()
            }
            .padding(.leading, indent)
            .padding(.trailing, theme.z(10))
            .frame(height: theme.z(30))
        }
        .buttonStyle(RowButtonStyle(selected: selected, cornerRadius: theme.z(7), accentBar: true))
        .onHover { hovering = $0 }
        .help(Format.abbreviatedPath(session.directory))
        .accessibilityLabel(accessibilityText)
        .modifier(LinksAccessibilityAction(folded: linksFolded, action: onToggleLinks))
    }

    /// The small chevron after the title of a session that has linked sessions: down when they show, right when folded.
    private func linksChevron(folded: Bool) -> some View {
        Button(action: onToggleLinks) {
            Image(systemName: folded ? "chevron.right" : "chevron.down")
                .font(theme.font(size: 9, weight: .bold))
                .foregroundStyle(theme.textTertiary)
                .frame(width: theme.z(16), height: theme.z(18))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(Self.linksLabel(folded: folded))
        .accessibilityLabel(Self.linksLabel(folded: folded))
    }

    static func linksLabel(folded: Bool) -> String {
        folded ? "Show linked sessions" : "Hide linked sessions"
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
                .lineLimit(1)
        }
    }

    /// A dot centred where the badge and spinner sit, so marks line up down the list.
    private func mark(_ color: Color) -> some View {
        StatusDot(color, size: 7)
            .frame(width: theme.z(17), height: theme.z(17))
    }

    private var accessibilityText: String {
        var parts = [session.title]
        if depth > 0 { parts.append("linked session") }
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

/// A session's row while it is renamed: the title is a field in place, like the title bar's. Return saves, Escape
/// cancels (and goes no further: a bare Escape is also Session > Stop), and a click anywhere else saves.
struct SessionRenameRow: View {
    let title: String
    var depth = 0
    /// Where the list keeps the text typed so far (nil until the field shows), so a row drawn again in another group
    /// picks up where it was. Without one the row keeps its own.
    var kept: Binding<String?>?
    /// The text, and whether the keyboard should go back to the message box (Return) or stay where a click put it.
    let onCommit: (_ text: String, _ returnKeyboard: Bool) -> Void
    let onCancel: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var draft = ""
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        let indent = theme.z(35 + SessionRow.indentStep * CGFloat(min(depth, SessionRow.maxIndentLevels)))
        Group {
            if isSnapshot {
                Text(title)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("", text: text, prompt: Text("Title").foregroundStyle(theme.textTertiary))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { finish(returnKeyboard: true) }
                    .accessibilityLabel("Session title")
            }
        }
        .font(theme.font(size: 13))
        .foregroundStyle(theme.textPrimary)
        .lineLimit(1)
        .padding(.horizontal, theme.z(6))
        .frame(height: theme.z(24))
        .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).strokeBorder(theme.accent.opacity(0.7), lineWidth: 1))
        // The field's text starts where the row's title was.
        .padding(.leading, indent - theme.z(6))
        .padding(.trailing, theme.z(6))
        .frame(height: theme.z(30))
        .onAppear {
            if let kept { kept.wrappedValue = kept.wrappedValue ?? title } else { draft = title }
            focused = true
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { finish(returnKeyboard: false) }
        }
        .background(EscapeKeyMonitor(isActive: !finished, onEscape: {
            guard !finished else { return }
            finished = true
            onCancel()
        }))
    }

    /// The field's text: in the list's keeping when it has a place for it, otherwise the row's own.
    private var text: Binding<String> {
        guard let kept else { return $draft }
        return Binding(get: { kept.wrappedValue ?? title }, set: { kept.wrappedValue = $0 })
    }

    private func finish(returnKeyboard: Bool) {
        guard !finished else { return }
        finished = true
        onCommit(text.wrappedValue, returnKeyboard)
    }
}

/// Lets VoiceOver show or hide a row's linked sessions without finding the small chevron.
private struct LinksAccessibilityAction: ViewModifier {
    let folded: Bool?
    let action: () -> Void

    func body(content: Content) -> some View {
        if let folded {
            content.accessibilityAction(named: Text(SessionRow.linksLabel(folded: folded)), action)
        } else {
            content
        }
    }
}

/// Drops a dragged folder header onto another folder's group (grouping by project only).
/// A folder's group takes folder drops only when folders can move (grouping by project, not in snapshots, which cannot
/// draw drop targets).
private struct FolderDropModifier: ViewModifier {
    let enabled: Bool
    let delegate: FolderDropDelegate

    func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: [.text], delegate: delegate)
        } else {
            content
        }
    }
}

private struct FolderDropDelegate: DropDelegate {
    let target: String
    @Binding var dragging: String?
    @Binding var dropTarget: String?
    let onDrop: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        dragging != nil && info.hasItemsConforming(to: [.text])
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        dropTarget = target
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: dragging == target ? .cancel : .move)
    }

    func dropExited(info: DropInfo) {
        if dropTarget == target { dropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            dragging = nil
            dropTarget = nil
        }
        guard let dragged = dragging, dragged != target else { return false }
        withAnimation(.easeOut(duration: 0.15)) { onDrop(dragged) }
        return true
    }
}
