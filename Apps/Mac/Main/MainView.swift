import SwiftUI
import AppKit
import EnsembleKit

/// The main window: sidebar, centre (transcript and composer, two to four sessions side by side, a room, or Hub /
/// Scheduled), and the right-hand pane (context panel, file or review), which follows the focused split pane.
struct MainView: View {
    let store: SessionStore
    @Bindable var window: WindowState
    /// Rooms; nil before the app has made the controller.
    var rooms: RoomsController?
    /// Search, command palette, shortcut list and file links for this window (the app passes its own).
    var search = SearchCenter()
    /// Remote Control for the iPhone app; nil before the app has made the controller.
    var remote: RemoteControlController?
    /// Snapshots pass a fixed value; the app shows and changes the real switch.
    var remoteControlOverride: Bool?

    @AppStorage(Zoom.storageKey) private var zoom = 1.0
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    /// The screens the centre shows in place of sheets (Add agents to a room).
    @State private var pages = CenterPages()
    /// Widths the user dragged the sidebar and the right-hand pane to (before zoom); the pane's per kind of pane.
    @AppStorage("sidebarWidth") private var storedSidebarWidth = Double(MainView.sidebarWidth)
    @AppStorage("sidePaneWidths") private var storedPaneWidths = ""
    /// The setup screen shows over the window until it is finished or skipped (Help > Run Setup Again resets it).
    @AppStorage(SetupView.completedKey) private var setupCompleted = false
    @State private var sidebarDragStart: CGFloat?
    @State private var paneDragStart: CGFloat?
    private var isFullScreen: Bool { FullScreenState.shared.isOn }

    static let sidebarWidth: CGFloat = 260
    static let panelWidth: CGFloat = 303
    /// The narrowest the centre gets when a wide pane (file viewer, review) opens on the right.
    static let centreMinWidth: CGFloat = 400
    /// Room the window's six toolbar buttons (background, changes, browser, terminal, customizations, context panel)
    /// take at the top right at 100% zoom, when no pane is open. Callers scale it with `theme.z(...)`.
    static let toolbarButtonsWidth: CGFloat = 246

    /// Snapshots pass a fixed zoom; the app uses the stored View > Zoom setting.
    var zoomOverride: CGFloat?
    /// Snapshots pass the file viewer's content, since they cannot wait for it to load.
    var snapshotFileContent: FileViewerContent?
    /// Snapshots pass a ready review, since they cannot wait for git.
    var snapshotReview: ReviewModel?
    /// Snapshots open a screen in the centre (New room, Add agents, Import) without the app's state behind it.
    var snapshotPage: CenterPage?
    /// Snapshots draw the waiting-for-you strip, which they leave out otherwise.
    var snapshotShowsAttention = false

    var body: some View {
        content
            .ensembleTheme()
            .environment(\.zoom, zoomOverride ?? CGFloat(Zoom.clamped(zoom)))
            .onAppear {
                // File links open in this window's right-hand pane; the palette's New room uses the rooms.
                search.window = window
                search.rooms = rooms
                if !isSnapshot {
                    FullScreenClickForwarder.shared.start()
                    window.installZoomShortcut()
                    TerminalCenter.shared.mainViewCount += 1
                }
            }
            .onDisappear {
                if !isSnapshot { TerminalCenter.shared.mainViewCount = max(0, TerminalCenter.shared.mainViewCount - 1) }
            }
    }

    private var content: some View {
        let inset = theme.z(6)
        let corner = theme.z(12)
        return GeometryReader { proxy in
            HStack(spacing: inset) {
                if window.showSidebar {
                    SidebarView(store: store, window: window, rooms: rooms, search: search)
                        .frame(width: theme.z(currentSidebarWidth))
                        .transition(.move(edge: .leading))
                }
                // A side panel that fills the window covers the conversation until it is put back.
                if !sidePaneFillsWindow {
                    CenterColumn(store: store, window: window, rooms: rooms, search: search, remote: remote, openPage: centerPage, pages: pages,
                                 showsAttention: !isSnapshot || snapshotShowsAttention)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(theme.background)
                        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: corner, style: .continuous)
                                .strokeBorder(theme.border.opacity(theme.isDark ? 0.65 : 0.85), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(theme.isDark ? 0.30 : 0.05), radius: theme.z(10), y: theme.z(2))
                        .overlay(alignment: .leading) {
                            if window.showSidebar && !isSnapshot { sidebarHandle(inset: inset) }
                        }
                        .overlay(alignment: .trailing) {
                            if showsSidePane && !isSnapshot { sidePaneHandle(inset: inset, windowWidth: proxy.size.width) }
                        }
                        .padding(.vertical, inset)
                        .padding(.leading, window.showSidebar ? 0 : inset)
                        .padding(.trailing, showsSidePane ? 0 : inset)
                }
                if showsSidePane {
                    let width = sidePaneFillsWindow
                        ? proxy.size.width - (window.showSidebar ? theme.z(currentSidebarWidth) + inset * 2 : inset * 2)
                        : sidePaneWidth(windowWidth: proxy.size.width)
                    sidePane
                        .frame(width: width)
                        .frame(maxHeight: max(0, proxy.size.height - inset * 2), alignment: .top)
                        .background(theme.panel)
                        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                        .overlay(alignment: .topLeading) {
                            if window.sidePane != .context {
                                // The band above the pane: tabs on the left, the window's buttons on the right.
                                SidePaneTabStrip(window: window)
                                    .padding(.leading, sidePaneFillsWindow && !window.showSidebar ? (isFullScreen ? 36 : 110) : 0)
                                    .frame(width: max(0, width - theme.z(Self.toolbarButtonsWidth)), alignment: .leading)
                            }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: corner, style: .continuous)
                                .strokeBorder(theme.border.opacity(theme.isDark ? 0.65 : 0.85), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(theme.isDark ? 0.28 : 0.05), radius: theme.z(10), y: theme.z(2))
                        .padding(.vertical, inset)
                        .padding(.leading, sidePaneFillsWindow && !window.showSidebar ? inset : 0)
                        .padding(.trailing, inset)
                        .transition(.move(edge: .trailing))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .background(theme.canvas)
        .overlay(alignment: .topLeading) { if isSnapshot { SnapshotWindowChrome(window: window) } }
        .ignoresSafeArea()
        .environment(\.transcriptActions, actions)
        .environment(\.visualPresenter, VisualPresenter { source, kind in pages.visual = (source, kind) })
        // Row menus (sidebar rows, terminal tabs) stay quiet while the search overlay or the command palette is open.
        .environment(\.rowMenusSuspended, search.overlay != nil)
        .searchLayer(search, store: store, window: window)
        .powerSessionSync(store: store)
        // Snapshots of each session's folder as its turns start, for the review pane's per-turn filter.
        .task(id: ObjectIdentifier(store)) { if !isSnapshot { ReviewCenter.shared.follow(store) } }
        .modifier(RoomsWindowSync(store: store, window: window, rooms: rooms))
        .modifier(SplitWindowSync(store: store, window: window))
        .modifier(BrowserWindowSync(store: store))
        .modifier(AgentToolsWindowSync(store: store, window: window))
        .onChange(of: store.selectedSessionID, initial: true) { _, id in
            if let id, window.route == .session { window.registerTab(.session(id)) }
        }
        .navigationTitle(windowTitle)
        // The centre column shows questions and what went wrong. A side panel that fills the window covers it, so
        // the same cards are drawn over the panel, under the title row.
        .overlay(alignment: .top) {
            if sidePaneFillsWindow {
                WindowNotices(store: store, window: window, rooms: rooms, showsAttention: !isSnapshot || snapshotShowsAttention)
                    .frame(maxWidth: theme.z(720))
                    .padding(.top, 46)
            }
        }
        .overlay(alignment: .top) {
            if !isSnapshot {
                WindowTopBar(store: store, window: window, rooms: rooms, isFullScreen: isFullScreen) {
                    CustomizationsFocus.shared.show(folder: currentFolder)
                    window.openSettings()
                }
                .ignoresSafeArea()
            }
        }
        // An empty toolbar keeps the traffic lights centred in the top row of a normal window. In full screen the
        // system draws a toolbar as its own thick strip, so there it is hidden and the row above does the work.
        .toolbar {
            ToolbarItem(placement: .navigation) { Color.clear.frame(width: 1, height: 1) }
                .sharedBackgroundVisibility(.hidden)
        }
        .toolbar(isFullScreen ? .hidden : .visible, for: .windowToolbar)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // A screen in the centre belongs to where it was opened: going to another page or session closes it, unless
        // it is busy (an import running, a room being made).
        .onChange(of: window.route) { pages.closeIdle(rooms: rooms) }
        .onChange(of: store.selectedSessionID) { pages.closeIdle(rooms: rooms) }
        // Session > Send never sends from a message box such a screen covers (`WindowState.composerCovered`).
        .onChange(of: centerPage, initial: true) { _, page in window.centerPageOpen = page != nil }
        // A composer menu asked for while the message box is out of view (Switch model over a screen or a side panel
        // that fills the window) is dropped: kept, it would block the next ask for the same menu.
        .onChange(of: window.requestedMenu) { _, menu in
            if menu != nil, window.composerCovered { window.requestedMenu = nil }
        }
        .background { if !isSnapshot { commandShortcuts } }
        .onReceive(NotificationCenter.default.publisher(for: .ensemblePromoteToRoom)) { _ in
            openPromoteSheet()
        }
        .onReceive(NotificationCenter.default.publisher(for: .ensembleCopyTranscriptMarkdown)) { _ in
            copyTranscriptMarkdown()
        }
        .onReceive(NotificationCenter.default.publisher(for: .ensembleFindInCurrentView)) { _ in
            window.findRequestToken &+= 1
        }
        .onChange(of: RemotePairingRequest.shared.asked, initial: true) { _, asked in
            guard asked else { return }
            RemotePairingRequest.shared.asked = false
            // Pair iPhone is Settings > Remote with the code shown, inside this window.
            RemotePairingRequest.shared.pending = true
            UserDefaults.standard.set(SettingsSection.remote.rawValue, forKey: CustomizationsFocus.tabKey)
            if window.route != .settings { window.openSettings() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .ensembleShowReview)) { _ in
            if !window.reviewOpen { window.openSidePane(.review) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .ensembleJumpToMessage)) { note in
            guard let sessionID = note.userInfo?["sessionID"] as? String, let itemID = note.userInfo?["itemID"] as? String,
                  sessionID == store.selectedSessionID else { return }
            search.jump(to: itemID, in: sessionID)
        }
        .claudeImport(store: store)
        .overlay {
            if !isSnapshot && !setupCompleted {
                SetupView(store: store, window: window) {
                    withAnimation(.easeOut(duration: 0.3)) { setupCompleted = true }
                }
                .transition(.opacity)
            }
        }
    }

    private var activeRooms: RoomsController? {
        rooms ?? RoomsController.live ?? AgentToolsCenter.shared.rooms
    }

    private var commandShortcuts: some View {
        ZStack {
            Button("Switch model") {
                if window.route == .session, store.selected != nil { window.requestedMenu = .model }
            }
            .appShortcut(.switchModel)
            Button("Open Session Hub") {
                window.route = .hub
            }
            .appShortcut(.openHub)
            Button("Focus composer") {
                if window.route == .session, store.selected != nil { window.composerFocusToken &+= 1 }
            }
            .appShortcut(.focusComposer)
            // Control-Tab steps through sessions like tabs in a browser; the menu items carry the bracket keys.
            Button("Next session") { window.openNeighbourSession(1, store: store) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Previous session") { window.openNeighbourSession(-1, store: store) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// Session > Add Agents and the title row's Add agent: the Add agents screen for the session on screen.
    private func openPromoteSheet() {
        guard window.route == .session, let session = store.selected,
              !session.isSubagent, store.sessionAgentIDs[session.id] == nil,
              store.models.filter(\.available).count >= 2,
              activeRooms != nil, !pages.promoting else { return }
        pages.promotingSessionID = session.id
    }

    /// The screen the centre shows in place of its page, if any.
    private var centerPage: CenterPage? {
        if isSnapshot { return snapshotPage }
        return CenterPage.open(importing: ClaudeImportCenter.shared.model != nil, newRoom: rooms?.showNewRoom == true,
                               promoting: pages.promotingSessionID, visual: pages.visual)
    }

    private func copyTranscriptMarkdown() {
        let markdown: String
        if window.route == .room, let engine = activeRooms?.selectedEngine {
            let agentsByID = Dictionary(engine.agents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let items: [TranscriptItem] = engine.state.board.map { message in
                switch message.from {
                case .user:
                    .user(id: message.id.uuidString, text: message.text, date: message.date)
                case .agent(let agentID):
                    if message.to.isEmpty {
                        .agentText(id: message.id.uuidString, text: message.text, agentID: agentID, streaming: false)
                    } else {
                        .board(id: message.id.uuidString, fromAgentID: agentID, toAgentIDs: message.to, text: message.text, date: message.date)
                    }
                case .room:
                    .notice(id: message.id.uuidString, text: message.text)
                }
            }
            markdown = TranscriptExport.markdown(
                title: engine.state.spec.title,
                directory: engine.state.spec.directory,
                modelName: nil,
                items: items,
                agents: agentsByID
            )
        } else if window.route == .session, let session = store.selected {
            markdown = TranscriptExport.markdown(
                title: session.title,
                directory: session.directory,
                modelName: store.modelName(session.info.model),
                items: session.items,
                agents: store.agents,
                attachments: session.attachments
            )
        } else {
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
    }

    static func trustTitle(_ pending: PendingFolderTrust) -> String {
        pending.onlyThisFolder ? "Trust your home folder?" : "Trust this folder?"
    }

    static func trustMessage(_ pending: PendingFolderTrust) -> String {
        let folder = Format.abbreviatedPath(pending.folder)
        let reason = "\(pending.modelName) loads a folder's own settings, hooks and MCP servers, so it only starts in folders you trust."
        if pending.onlyThisFolder {
            return reason + " Only \(folder) itself is trusted, not the folders inside it. You can remove it in Settings, General."
        }
        return reason + " Trusting \(folder) also trusts the folders inside it. You can remove it in Settings, General."
    }

    /// True while a side panel tab (not the context panel) fills the window.
    private var sidePaneFillsWindow: Bool {
        window.sidePaneMaximized && showsSidePane && window.sidePane != .context
    }

    /// The right-hand pane: always for a session; elsewhere only a file or review pane (a room shows its own panel
    /// in place of the context panel).
    private var showsSidePane: Bool {
        guard window.showContextPanel else { return false }
        // A screen in the centre (New room, Import) is not about the session, so its context panel steps aside.
        if centerPage != nil { return window.sidePane != .context }
        return window.route == .session || window.sidePane != .context
    }

    /// The one place the right-hand pane is drawn. The file viewer and review pane plug in here.
    @ViewBuilder private var sidePane: some View {
        switch window.sidePane {
        case .context:
            ContextPanelView(store: store, session: store.selected, remoteControl: remoteControlBinding, topInset: 46,
                             openSettings: { window.openSettings() })
        case .file(let path, let line):
            FilesPane(link: search.filePreview ?? FileLink(path: path, line: line), base: paneBaseDirectory,
                      onOpen: { search.openFile(FileLink(path: $0)) }, onClose: { window.closeSidePane() },
                      snapshotContent: snapshotFileContent, onAttach: AttachToMessage.action(store: store, window: window))
        case .files:
            FilesPane(link: nil, base: paneBaseDirectory, onOpen: { search.openFile(FileLink(path: $0)) },
                      onClose: { window.closeSidePane() })
        case .review:
            if let snapshotReview {
                ReviewPane(model: snapshotReview, topInset: 46, onClose: { window.closeSidePane() })
            } else if window.route == .room, let room = rooms?.selectedEngine {
                ReviewPane(store: store, room: room, topInset: 46, onClose: { window.closeSidePane() })
                    .id(room.state.id)
            } else if let session = store.selected {
                ReviewPane(store: store, session: session, topInset: 46, onClose: { window.closeSidePane() })
                    .id(session.id)
            } else {
                SidePanePlaceholder(symbol: "plus.forwardslash.minus", title: "Changes", detail: "No session selected") {
                    window.closeSidePane()
                }
            }
        case .browser:
            if window.route != .room, let session = store.selected {
                BrowserPane(page: BrowserCenter.shared.page(for: session), store: store, session: session,
                            onClose: { window.closeSidePane() })
                    .id(session.id)
            } else {
                SidePanePlaceholder(symbol: "globe", title: "Browser",
                                    detail: window.route == .room ? "The browser works in a session, not in a room" : "No session selected") {
                    window.closeSidePane()
                }
            }
        case .terminal:
            TerminalPane(store: store, rooms: rooms, route: window.route, onClose: {
                window.closeSidePane()
                window.composerFocusToken &+= 1
            })
        }
    }

    /// The folder on screen, for Customizations: the room's in a room, else the selected (focused) session's.
    private var currentFolder: String? {
        if window.route == .room, let room = rooms?.selectedEngine { return room.state.spec.directory }
        return store.selected?.directory
    }

    /// The folder file paths in the pane are shown relative to: the room's folder in a room, else the session's.
    private var paneBaseDirectory: String {
        if window.route == .room, let room = rooms?.selectedEngine { return room.state.spec.directory }
        return store.selected?.directory ?? ""
    }

    /// The pane's own width, narrowed (down to the context panel's width) so the centre keeps
    /// `centreMinWidth` when the window is small or zoomed in.
    private func sidePaneWidth(windowWidth: CGFloat) -> CGFloat {
        let wanted = theme.z(savedPaneWidth(window.sidePane) ?? window.sidePane.width)
        let sidebar = window.showSidebar ? theme.z(currentSidebarWidth) : 0
        let chromeMargins = theme.z(18)
        let room = windowWidth - sidebar - chromeMargins - theme.z(Self.centreMinWidth)
        return max(theme.z(Self.sidePaneMinWidth), min(wanted, room))
    }

    // MARK: Resizing the sidebar and the right-hand pane

    static let sidebarWidthRange: ClosedRange<CGFloat> = 200...440
    static let sidePaneMinWidth: CGFloat = 260

    private var currentSidebarWidth: CGFloat {
        if isSnapshot { return Self.sidebarWidth }
        return min(max(CGFloat(storedSidebarWidth), Self.sidebarWidthRange.lowerBound), Self.sidebarWidthRange.upperBound)
    }

    private func savedPaneWidth(_ pane: SidePane) -> CGFloat? {
        guard !isSnapshot else { return nil }
        let pairs = storedPaneWidths.split(separator: ";").map { $0.split(separator: "=") }
        guard let pair = pairs.first(where: { $0.count == 2 && $0[0] == pane.widthKey }), let value = Double(pair[1]) else { return nil }
        return CGFloat(value)
    }

    private func savePaneWidth(_ width: CGFloat, for pane: SidePane) {
        var pairs = storedPaneWidths.split(separator: ";").map(String.init).filter { !$0.hasPrefix(pane.widthKey + "=") }
        pairs.append("\(pane.widthKey)=\(Int(width.rounded()))")
        storedPaneWidths = pairs.joined(separator: ";")
    }

    /// The gap between the sidebar and the centre: drag to resize the sidebar, double-click for its usual width.
    private func sidebarHandle(inset: CGFloat) -> some View {
        ResizeHandle(width: theme.z(10))
            .offset(x: -(inset / 2) - theme.z(5))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = sidebarDragStart ?? currentSidebarWidth
                        if sidebarDragStart == nil { sidebarDragStart = start }
                        let wanted = start + value.translation.width / max(theme.scale, 0.1)
                        storedSidebarWidth = Double(min(max(wanted, Self.sidebarWidthRange.lowerBound), Self.sidebarWidthRange.upperBound))
                    }
                    .onEnded { _ in sidebarDragStart = nil }
            )
            .onTapGesture(count: 2) { storedSidebarWidth = Double(Self.sidebarWidth) }
            .help("Drag to resize the sidebar. Double-click for its usual width.")
    }

    /// The gap between the centre and the right-hand pane: drag to resize the pane, double-click for its usual width.
    private func sidePaneHandle(inset: CGFloat, windowWidth: CGFloat) -> some View {
        ResizeHandle(width: theme.z(10))
            .offset(x: (inset / 2) + theme.z(5))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let pane = window.sidePane
                        let start = paneDragStart ?? (sidePaneWidth(windowWidth: windowWidth) / max(theme.scale, 0.1))
                        if paneDragStart == nil { paneDragStart = start }
                        let wanted = start - value.translation.width / max(theme.scale, 0.1)
                        savePaneWidth(max(wanted, Self.sidePaneMinWidth), for: pane)
                    }
                    .onEnded { _ in
                        // Keep what the window could actually show, so the next drag starts from the edge on screen.
                        savePaneWidth(sidePaneWidth(windowWidth: windowWidth) / max(theme.scale, 0.1), for: window.sidePane)
                        paneDragStart = nil
                    }
            )
            .onTapGesture(count: 2) { savePaneWidth(window.sidePane.width, for: window.sidePane) }
            .help("Drag to resize this pane. Double-click for its usual width.")
    }

    private var windowTitle: String {
        if window.route == .room, let room = rooms?.selectedEngine { return room.state.spec.title }
        return store.selected?.title ?? "Ensemble"
    }

    /// The panel's Remote Control switch is the same switch as the one in Settings: it reads whether the Mac is
    /// accepting the iPhone app right now and turns that on or off.
    private var remoteControlBinding: Binding<Bool> {
        if let remoteControlOverride { return .constant(remoteControlOverride) }
        guard let remote else { return .constant(false) }
        return Binding(get: { remote.isOn }, set: { on in Task { await remote.setEnabled(on) } })
    }

    private var actions: TranscriptActions {
        guard let session = store.selected else { return TranscriptActions(openSession: { [window, store] id in window.open(id, store: store) },
                                                                          historySupported: store.supportsHistory) }
        return Self.transcriptActions(store: store, session: session, window: window, paneWindow: window, ownsShortcuts: true)
    }

    /// What a transcript's buttons do for `session`. `paneWindow` is the state of the composer showing it (a split
    /// pane's own state, else the window's); subagent links open in that pane. Only the session that `ownsShortcuts`
    /// answers Command-Y, Option-Command-Y and Command-period, so two panes never share a prompt's keys.
    static func transcriptActions(store: SessionStore, session: SessionModel, window: WindowState, paneWindow: WindowState,
                                  ownsShortcuts: Bool) -> TranscriptActions {
        let sessionID = session.id
        return TranscriptActions(
            openSession: { id in paneWindow.open(id, store: store) },
            replyPermission: { request, decision in Task { await store.reply(to: request, decision: decision) } },
            fork: { messageID in
                Task {
                    if await store.fork(sessionID, atMessageID: messageID) != nil { window.composerFocusToken &+= 1 }
                }
            },
            rewind: { messageID in
                store.beginRewind(sessionID, messageID: messageID)
            },
            edit: { messageID in
                // The message's pictures and files go back into the message box with its text.
                let files = MessageAttachments.files(store.session(sessionID)?.attachments[messageID] ?? [])
                Task {
                    if let text = await store.editMessage(sessionID, messageID: messageID) {
                        paneWindow.drafts[sessionID] = text
                        if !files.isEmpty { paneWindow.attachments[sessionID, default: []].append(contentsOf: files) }
                        paneWindow.composerFocusToken &+= 1
                    }
                }
            },
            historySupported: store.supportsHistory,
            workingAgentName: session.isWorking ? agentName(for: session, store: store) : nil,
            shortcutPermissionID: ownsShortcuts ? session.pendingPermissions.last?.id : nil
        )
    }

    /// The working agent's name: the room agent, or the model.
    private static func agentName(for session: SessionModel, store: SessionStore) -> String {
        if let id = session.agentID, let agent = store.agents[id] { return agent.name }
        return store.modelName(session.info.model)
    }
}

/// Centre column: header, then the conversation, a room, or a placeholder screen.
struct CenterColumn: View {
    let store: SessionStore
    @Bindable var window: WindowState
    var rooms: RoomsController?
    var search: SearchCenter? = nil
    /// For the Settings page's Remote section.
    var remote: RemoteControlController?
    /// A screen shown in place of the page (it replaced a sheet), with its own title row.
    var openPage: CenterPage? = nil
    var pages: CenterPages? = nil
    /// The waiting-for-you strip (snapshots leave it out unless asked).
    var showsAttention = true
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        VStack(spacing: 0) {
            SessionTabsBar(
                store: store,
                window: window,
                rooms: rooms,
                leadingInset: window.showSidebar ? 0 : 110,
                // A screen in the centre moves the context panel aside, so the centre reaches the window's buttons.
                trailingInset: (window.route == .room || !window.showContextPanel || (openPage != nil && window.sidePane == .context))
                    ? MainView.toolbarButtonsWidth : 0
            )
            // A room draws its own header (title, mode, phase, Pause, Stop, Take over); split panes draw one each.
            if !pageDrawsTitleRow {
                CenterHeader(store: store, window: window, rooms: rooms)
            }
            // Waiting for you, questions and what went wrong, in the window instead of in alerts: under the title row,
            // above the page.
            if !pageDrawsTitleRow {
                WindowNotices(store: store, window: window, rooms: rooms, showsAttention: showsAttention)
            }
            Group {
                if let openPage {
                    CenterPageView(page: openPage, store: store, window: window, rooms: rooms, pages: pages)
                } else {
                    page
                }
            }
                .overlay(alignment: .top) {
                    // A page that draws the title row itself has it at its very top, in the strip the window's
                    // buttons and the traffic lights share. A card placed above the page would land in that strip,
                    // its buttons under those buttons, so here it is drawn over the page, under the row.
                    if pageDrawsTitleRow {
                        WindowNotices(store: store, window: window, rooms: rooms, showsAttention: showsAttention)
                            .frame(maxWidth: theme.z(720))
                            .padding(.top, window.route == .room && openPage == nil ? 52 : 46)
                    }
                }
        }
        .background(theme.background)
    }

    /// A room, Settings, split panes and the screens that replaced sheets draw their own title row at the top of the
    /// page, so no `CenterHeader`.
    private var pageDrawsTitleRow: Bool { openPage != nil || window.route == .room || window.route == .settings || showsSplit }

    @ViewBuilder private var page: some View {
        switch window.route {
        case .session:
            if showsSplit {
                SplitSessionsView(store: store, window: window, search: search)
                    .modifier(SessionDropTarget(store: store, window: window))
            } else if let session = store.selected {
                ConversationView(store: store, session: session, window: window)
                    .modifier(SessionDropTarget(store: store, window: window, onFiles: { urls in
                        window.attachments[session.id] = ComposerAttachments.adding(urls, to: window.attachments[session.id] ?? [])
                        window.composerFocusToken &+= 1
                    }))
            } else {
                EmptySessionView(store: store, window: window, rooms: rooms)
                    .modifier(SessionDropTarget(store: store, window: window))
            }
        case .hub:
            HubView(store: store, window: window, rooms: rooms)
        case .scheduled:
            ScheduledView(store: store, window: window)
        case .usage:
            UsageScreen(store: store)
        case .newSession:
            NewSessionPage(store: store, window: window)
        case .settings:
            SettingsPage(store: store, remote: remote, onClose: { window.closeSettings() },
                         leadingInset: window.showSidebar ? 0 : 110)
        case .room:
            if let rooms, let engine = rooms.selectedEngine {
                RoomView(controller: rooms, engine: engine,
                         leadingInset: window.showSidebar ? 0 : 110,
                         trailingInset: window.showContextPanel ? 0 : MainView.toolbarButtonsWidth,
                         showsSidePanel: window.contextPanelVisible,
                         openSession: { id in window.open(id, store: store) },
                         openSettings: { window.openSettings() },
                         openSidePanel: { if !window.contextPanelVisible { window.toggleContextPanel() } })
                    .environment(\.interactionStore, store)
                    .id(engine.state.id)
            } else {
                NoRoomView(rooms: rooms)
            }
        }
    }

    private var showsSplit: Bool { window.route == .session && window.split.isActive }
}

/// The cards the window shows over its pages, in place of system alerts: what waits for you elsewhere
/// (`AttentionStripView`, with Allow once and Reject), a question about the whole window (trust a folder before an
/// agent starts there), then what went wrong (`WindowErrorBanners`). Draws nothing when there is none. On a page that
/// draws its own title row they sit under that row, so their buttons never land under the window's own buttons.
struct WindowNotices: View {
    let store: SessionStore
    let window: WindowState
    var rooms: RoomsController?
    var showsAttention = true
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            if showsAttention {
                AttentionStripView(store: store, window: window, rooms: rooms)
            }
            if let pending = store.pendingFolderTrust {
                WindowQuestionBanner(question: Self.trustQuestion(pending, store: store, window: window), symbol: "lock.shield")
                    // A new question gets a card of its own, which takes the keyboard again. The retry is part of it:
                    // the card's Return and Escape keep the question the card was made with.
                    .id("\(pending.folder)|\(pending.modelName)|\(pending.retry)")
                    .padding(.horizontal, theme.z(16))
                    .padding(.top, theme.z(8))
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let quit = TerminalCenter.shared.quitQuestion {
                WindowQuestionBanner(question: quit, symbol: "terminal")
                    .padding(.horizontal, theme.z(16))
                    .padding(.top, theme.z(8))
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            WindowErrorBanners(store: store, rooms: rooms)
        }
    }

    /// "Trust this folder?": what trusting loads, what it covers, Cancel and Trust and start.
    static func trustQuestion(_ pending: PendingFolderTrust, store: SessionStore, window: WindowState) -> AppQuestion {
        AppQuestion(title: MainView.trustTitle(pending), message: MainView.trustMessage(pending), confirmTitle: "Trust and start",
                    onConfirm: { Task { await ModelSwitcher.trustAndRetry(pending, store: store, window: window) } },
                    onCancel: { store.pendingFolderTrust = nil })
    }
}

/// Shown for the room route when no room is open (it was deleted, or rooms are still loading).
struct NoRoomView: View {
    let rooms: RoomsController?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.z(14)) {
            Color.clear.frame(height: 46)
            Spacer()
            ConstellationMark(size: 34, badge: true)
            Text("No room selected")
                .font(theme.font(size: 15, weight: .medium))
                .foregroundStyle(theme.textPrimary)
            if let rooms {
                Button("New room") { rooms.beginNewRoom() }
                    .buttonStyle(PrimaryButtonStyle())
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Right-hand pane for a file or review view that is not built yet: what it is for and a close button.
struct SidePanePlaceholder: View {
    let symbol: String
    let title: String
    let detail: String?
    let onClose: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(0)) {
            // The window's toolbar button sits in this strip.
            Color.clear.frame(height: 46)
            HStack(spacing: theme.z(8)) {
                Image(systemName: symbol)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
                Text(title)
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: theme.z(4))
                IconButton("xmark", help: "Close", size: 24, action: onClose)
            }
            .padding(.horizontal, theme.z(14))
            if let detail {
                Text(detail)
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .padding(.horizontal, theme.z(14))
                    .padding(.top, theme.z(4))
            }
            Spacer()
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.panel)
    }
}

/// Split view upkeep: restores the window's saved layout once sessions load, keeps the focused pane on the selected
/// session, and drops panes whose sessions were deleted or archived.
private struct SplitWindowSync: ViewModifier {
    let store: SessionStore
    @Bindable var window: WindowState
    @Environment(\.isSnapshot) private var isSnapshot

    func body(content: Content) -> some View {
        content
            .onChange(of: store.isLoaded, initial: true) { _, loaded in
                // Sample data keeps its own layout, so its sessions never land in the real one.
                if loaded && !isSnapshot { window.restoreSplit(store: store, key: AppEngine.usePreview ? "preview" : "main") }
            }
            .onChange(of: store.selectedSessionID) { _, id in window.followSelection(id) }
            .onChange(of: paneSessionsValid) { _, _ in window.pruneSplit(store: store) }
    }

    /// One flag per pane: its session still exists and is not archived.
    private var paneSessionsValid: [Bool] {
        window.split.panes.map { pane in store.session(pane.sessionID).map { !$0.info.archived } ?? false }
    }
}

/// Room upkeep for the main window: room agents' names and colours in the session list, the room route when its room
/// goes away, and Keep awake for running rooms. (New room is a screen drawn by `CenterPageView`; room errors are drawn
/// by `WindowErrorBanners`.)
private struct RoomsWindowSync: ViewModifier {
    let store: SessionStore
    @Bindable var window: WindowState
    let rooms: RoomsController?

    func body(content: Content) -> some View {
        if let rooms {
            content
                .onChange(of: rooms.roomSessionIDs, initial: true) { rooms.syncAgents(into: store) }
                .onChange(of: rooms.selectedRoomID) { _, id in
                    if id == nil, window.route == .room { window.route = .session }
                }
                .powerRoomSync(working: Set(rooms.rooms.map(\.id).filter { rooms.isRunning($0) }),
                               existing: rooms.isLoaded ? Set(rooms.rooms.map(\.id)) : nil)
        } else {
            content
        }
    }
}

/// Title row in the window's title bar area.
struct CenterHeader: View {
    let store: SessionStore
    @Bindable var window: WindowState
    var rooms: RoomsController? = nil
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var hoveringZenExit = false

    private var activeRooms: RoomsController? {
        rooms ?? RoomsController.live ?? AgentToolsCenter.shared.rooms
    }

    private func addAgentDisabled(for session: SessionModel) -> Bool {
        store.models.filter(\.available).count < 2 || activeRooms == nil
    }

    var body: some View {
        HStack(spacing: theme.z(8)) {
            if !window.showSidebar {
                // Room for the traffic lights and the sidebar button, or only the button in full screen.
                Color.clear.frame(width: FullScreenState.shared.isOn ? 36 : 110, height: 1)
            }
            switch window.route {
            case .session:
                if let session = store.selected {
                    if let parentID = session.info.parentID, let parent = store.session(parentID) {
                        Button {
                            window.open(parent.id, store: store)
                        } label: {
                            HStack(spacing: theme.z(4)) {
                                Image(systemName: "chevron.left").font(theme.font(size: 10, weight: .semibold))
                                Text(parent.title).lineLimit(1)
                            }
                            .font(theme.font(size: 13))
                            .foregroundStyle(theme.textSecondary)
                            .padding(.horizontal, theme.z(6))
                            .frame(height: theme.z(24))
                        }
                        // The hover fill reaches a little past the text; the text stays where it was.
                        .buttonStyle(RowButtonStyle(cornerRadius: theme.z(6)))
                        .padding(.horizontal, -theme.z(6))
                        .help("Back to \(parent.title)")
                        .accessibilityLabel("Back to \(parent.title)")
                        Text("/").foregroundStyle(theme.textTertiary)
                        Image(systemName: "person.2.fill")
                            .font(theme.font(size: 10))
                            .foregroundStyle(theme.accent)
                    }
                    SessionTitleControl(store: store, session: session, window: window)
                    Text(Format.abbreviatedPath(session.directory))
                        .font(theme.font(size: 12))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    SessionGoalPill(store: store, sessionID: session.id)
                }
            case .hub:
                HStack(spacing: theme.z(7)) {
                    Image(systemName: "square.grid.2x2")
                        .font(theme.font(size: 12, weight: .medium))
                        .foregroundStyle(theme.accent)
                    Text("Session Hub").font(theme.font(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                }
            case .scheduled:
                HStack(spacing: theme.z(7)) {
                    Image(systemName: "clock")
                        .font(theme.font(size: 12, weight: .medium))
                        .foregroundStyle(theme.accent)
                    Text("Scheduled").font(theme.font(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                }
            case .usage:
                Text("Usage").font(theme.font(size: 13, weight: .semibold)).foregroundStyle(theme.textPrimary)
            case .newSession:
                Text("New session").font(theme.font(size: 13, weight: .semibold)).foregroundStyle(theme.textPrimary)
            case .room, .settings:
                EmptyView()
            }
            Spacer(minLength: theme.z(12))
            if window.route == .session, let session = store.selected {
                if !session.isSubagent, store.sessionAgentIDs[session.id] == nil, !isSnapshot {
                    let disabled = addAgentDisabled(for: session)
                    Button {
                        // Opens the Add agents screen in the centre, the same as Session > Add Agents.
                        NotificationCenter.default.post(name: .ensemblePromoteToRoom, object: nil)
                    } label: {
                        HStack(spacing: theme.z(5)) {
                            Image(systemName: "person.badge.plus")
                                .font(theme.font(size: 11, weight: .medium))
                            Text("Add agent")
                                .font(theme.font(size: 12, weight: .medium))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(disabled)
                    .help(disabled ? "Needs at least 2 available models" : "Add agents and continue in a room")
                }
                SessionOutlineButton(store: store, session: session, window: window)
            if window.isZenMode {
                Button {
                    window.toggleZenMode()
                } label: {
                    HStack(spacing: theme.z(4)) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(theme.font(size: 10, weight: .semibold))
                        Text("Exit Zen")
                            .font(theme.font(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, theme.z(8))
                    .frame(height: theme.z(22))
                    .background(Capsule().fill(theme.accent.opacity(hoveringZenExit ? 0.24 : 0.14)))
                    .overlay(Capsule().strokeBorder(theme.accent.opacity(hoveringZenExit ? 0.55 : 0.35)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hoveringZenExit = $0 }
                .help("Exit Zen focus mode (Option-Command-Z)")
            }
                // Room for the window's toolbar button when no pane is open on the right.
                TranscriptViewModeMenu()
                    .padding(.trailing, window.showContextPanel ? theme.z(14) : theme.z(MainView.toolbarButtonsWidth))
            }
        }
        .padding(.leading, theme.z(18))
        .frame(height: 46)
        .background(theme.background)
        .overlay(alignment: .bottom) { HLine(color: theme.separator.opacity(0.7)) }
        .zIndex(1)
    }
}

/// Ensemble Launchpad shown when no session is selected: Constellation mark, quick-launch actions, and recent folders.
struct EmptySessionView: View {
    let store: SessionStore
    @Bindable var window: WindowState
    var rooms: RoomsController?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.z(22)) {
            VStack(spacing: theme.z(12)) {
                ZStack {
                    Circle()
                        .fill(theme.accent.opacity(theme.isDark ? 0.14 : 0.10))
                        .frame(width: theme.z(74), height: theme.z(74))
                        .blur(radius: theme.z(14))
                    ConstellationMark(size: 46, badge: true)
                }
                Text(store.isLoaded ? "Ensemble" : "Loading sessions")
                    .font(theme.font(size: 20, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                if store.isLoaded {
                    Text("Code with one model, run a parallel team, or pit models head to head.")
                        .font(theme.font(size: 13))
                        .foregroundStyle(theme.textSecondary)
                }
            }

            if store.isLoaded {
                let columns = [GridItem(.fixed(theme.z(220)), spacing: theme.z(10)), GridItem(.fixed(theme.z(220)), spacing: theme.z(10))]
                LazyVGrid(columns: columns, spacing: theme.z(10)) {
                    LaunchpadCard(symbol: "square.and.pencil", tint: theme.accent, title: "Solo session",
                                  detail: "Start a chat in a folder", shortcut: "\u{2318}N") {
                        window.beginNewSession()
                    }
                    LaunchpadCard(symbol: "person.3", tint: theme.accentSecondary, title: "Team room",
                                  detail: "Parallel builders and peer review", shortcut: "\u{2318}\u{21E7}N") {
                        rooms?.beginNewRoom(template: .buildAndReview)
                    }
                    LaunchpadCard(symbol: "trophy", tint: theme.warning, title: "Compete head to head",
                                  detail: "Same task across models, keep the best", shortcut: nil) {
                        rooms?.beginNewRoom(template: .compete)
                    }
                    LaunchpadCard(symbol: "eye.slash", tint: theme.contextBlue, title: "Blind debate",
                                  detail: "Compare answers with models hidden", shortcut: nil) {
                        rooms?.beginNewRoom(template: .blindDebate)
                    }
                }

                if !store.projects.isEmpty {
                    VStack(spacing: theme.z(8)) {
                        Text("Recent folders")
                            .font(theme.font(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.textTertiary)
                        HStack(spacing: theme.z(6)) {
                            ForEach(store.projects.prefix(5), id: \.directory) { project in
                                Button {
                                    window.beginNewSession(in: project.directory)
                                } label: {
                                    HStack(spacing: theme.z(5)) {
                                        Image(systemName: "folder")
                                            .font(theme.font(size: 10.5))
                                            .foregroundStyle(theme.textTertiary)
                                        Text(Format.folderName(project.directory))
                                            .font(theme.font(size: 12))
                                            .foregroundStyle(theme.textSecondary)
                                    }
                                }
                                // The quiet bordered button: the same fill and border as before, plus its hover.
                                .buttonStyle(SecondaryButtonStyle())
                                .help("New session in \(Format.abbreviatedPath(project.directory))")
                                .accessibilityLabel("New session in \(Format.folderName(project.directory))")
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LaunchpadCard: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    let shortcut: String?
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: theme.z(6)) {
                HStack {
                    Image(systemName: symbol)
                        .font(theme.font(size: 13, weight: .medium))
                        .foregroundStyle(tint)
                        .frame(width: theme.z(26), height: theme.z(26))
                        .background(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).fill(tint.opacity(0.14)))
                    Spacer(minLength: 0)
                    if let shortcut {
                        Text(shortcut)
                            .font(theme.font(size: 11, weight: .medium))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
                Text(title)
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text(detail)
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
            .padding(theme.z(12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous).fill(hovering ? theme.elevatedHover : theme.elevated))
            .overlay(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous).strokeBorder(hovering ? tint.opacity(0.55) : theme.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Traffic lights and toolbar buttons drawn into snapshots (real windows draw their own).
struct SnapshotWindowChrome: View {
    let window: WindowState
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Color(hex: 0xFF5F57)).frame(width: 12, height: 12)
            Circle().fill(Color(hex: 0xFEBC2E)).frame(width: 12, height: 12)
            Circle().fill(Color(hex: 0x28C840)).frame(width: 12, height: 12)
            Image(systemName: "sidebar.left")
                .font(.system(size: 14))
                .foregroundStyle(theme.textSecondary)
                .padding(.leading, 22)
        }
        .padding(.leading, 20)
        .frame(height: 52)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
            HStack(spacing: 22) {
                Image(systemName: "plus.forwardslash.minus")
                    .font(.system(size: 14))
                    .foregroundStyle(window.reviewOpen ? theme.textPrimary : theme.textSecondary)
                Image(systemName: "globe")
                    .font(.system(size: 14))
                    .foregroundStyle(window.browserOpen ? theme.textPrimary : theme.textSecondary)
                Image(systemName: "terminal")
                    .font(.system(size: 14))
                    .foregroundStyle(window.terminalOpen ? theme.textPrimary : theme.textSecondary)
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.textSecondary)
                Image(systemName: "sidebar.right")
                    .font(.system(size: 14))
                    .foregroundStyle(window.contextPanelVisible ? theme.textPrimary : theme.textSecondary)
            }
            .padding(.trailing, 20)
        }
        .allowsHitTesting(false)
    }
}

/// An invisible strip with the column-resize pointer; the caller adds the drag.
struct ResizeHandle: View {
    let width: CGFloat

    var body: some View {
        Color.clear
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
    }
}
