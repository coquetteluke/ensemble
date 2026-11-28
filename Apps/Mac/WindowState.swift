import SwiftUI
import EnsembleKit

/// What the centre of the window shows.
enum Route: Hashable {
    case session
    case hub
    case scheduled
    /// Usage across sessions, providers and agents (`UsageScreen`).
    case usage
    /// Starting a session: folder, worktree and first message (`NewSessionPage`).
    case newSession
    /// The room `RoomsController.selectedRoomID` names.
    case room
    /// Settings, as a page in the window (`SettingsPage`).
    case settings
}

/// What the right-hand pane shows while it is open.
enum SidePane: Hashable {
    /// The context panel for a session; a room shows its own panel (agents, pieces, rounds).
    case context
    /// A file, scrolled to a line when given, with the folder's tree beside it (`FilesPane`).
    case file(path: String, line: Int?)
    /// The Files tab with no file open yet: the folder's tree alone.
    case files
    /// The review pane (changes of the session or room).
    case review
    /// The browser (`BrowserPane`), with the session's dev servers.
    case browser
    /// Terminal tabs in the session's (or room's) folder (`TerminalPane`).
    case terminal

    /// Name under which a width the user dragged to is saved (all files share one width).
    var widthKey: String {
        switch self {
        case .context: "context"
        case .file: "file"
        case .files: "files"
        case .review: "review"
        case .browser: "browser"
        case .terminal: "terminal"
        }
    }

    /// Width before zoom.
    var width: CGFloat {
        switch self {
        case .context: 303
        case .file, .files: FilesPane.width
        case .review: 560
        case .browser: BrowserPane.width
        case .terminal: TerminalPane.width
        }
    }

    /// A pane's tab in the side panel. The context panel is not a tab: it is what shows when no tab is in front.
    enum Kind: String, Hashable, CaseIterable, Sendable {
        case review, file, browser, terminal

        var title: String {
            switch self {
            case .review: "Changes"
            case .file: "Files"
            case .browser: "Browser"
            case .terminal: "Terminal"
            }
        }

        var symbol: String {
            switch self {
            case .review: "plus.forwardslash.minus"
            case .file: "folder"
            case .browser: "globe"
            case .terminal: "terminal"
            }
        }
    }

    var kind: Kind? {
        switch self {
        case .context: nil
        case .file, .files: .file
        case .review: .review
        case .browser: .browser
        case .terminal: .terminal
        }
    }
}

/// Window-level UI state that is not engine data: panels, drafts, sheets, search, split panes.
///
/// In split view each pane gets its own `WindowState` (`paneState(_:)`) so its composer has its own focus, menus and
/// usage popover; everything else (route, panels, drafts, sheets) a pane state reads and writes on the window's state
/// (`host`). The window's state hands composer focus, menus and the usage popover on to the focused pane.
@Observable @MainActor
final class WindowState {
    /// On a split pane's own state: the window's state, which keeps everything but the pane's composer focus, menus and
    /// usage popover.
    @ObservationIgnored private(set) weak var host: WindowState?
    /// On a split pane's own state: which pane it is.
    @ObservationIgnored let paneID: UUID?

    init() {
        paneID = nil
    }

    private init(paneOf host: WindowState, paneID: UUID) {
        self.host = host
        self.paneID = paneID
    }

    private var routeValue: Route = .session
    var route: Route {
        get { host?.route ?? routeValue }
        set { if let host { host.route = newValue } else { routeValue = newValue } }
    }

    private var showSidebarValue = true
    var showSidebar: Bool {
        get { host?.showSidebar ?? showSidebarValue }
        set { if let host { host.showSidebar = newValue } else { showSidebarValue = newValue } }
    }

    /// Where the side pane's open state (`showContextPanel`) is saved. A snapshot run swaps in a store kept in memory
    /// before it makes any window, so rendering never reads or changes the real setting.
    static var panelDefaults: UserDefaults = .standard

    private var showContextPanelValue: Bool = WindowState.panelDefaults.object(forKey: "showContextPanel") as? Bool ?? true
    /// Whether the right-hand pane is open. Option-Command-I opens and closes it with the context panel in it.
    var showContextPanel: Bool {
        get { host?.showContextPanel ?? showContextPanelValue }
        set { if let host { host.showContextPanel = newValue } else { showContextPanelValue = newValue } }
    }

    private var sidePaneValue: SidePane = .context
    /// What the right-hand pane shows (`showContextPanel` says whether it is open). It follows the focused split pane.
    var sidePane: SidePane {
        get { host?.sidePane ?? sidePaneValue }
        set {
            if let host {
                host.sidePane = newValue
                return
            }
            sidePaneValue = newValue
            // Every pane shown becomes a tab of the side panel, whoever set it.
            if let kind = newValue.kind {
                paneTabsValue.open(kind)
                paneContents[kind] = newValue
            }
        }
    }

    private var paneTabsValue = PaneTabs<SidePane.Kind>()
    /// What each open tab shows (the file tab remembers its file and line).
    @ObservationIgnored private var paneContents: [SidePane.Kind: SidePane] = [:]
    /// The side panel's tabs: the panes opened in this window, in the order they were opened. They stay open while
    /// another tab, or the context panel, is in front.
    var paneTabs: PaneTabs<SidePane.Kind> { host?.paneTabs ?? paneTabsValue }

    private var sidePaneMaximizedValue = false
    /// The side panel fills the window, covering the conversation, until it is restored or its last tab closes.
    var sidePaneMaximized: Bool {
        get { host?.sidePaneMaximized ?? sidePaneMaximizedValue }
        set { if let host { host.sidePaneMaximized = newValue } else { sidePaneMaximizedValue = newValue } }
    }

    /// Whether the context panel was open before a file or review pane replaced it.
    @ObservationIgnored private var contextWasOpen = true

    private var newSessionTokenValue = 0
    /// Bumped each time New session is chosen, so an open new-session page starts over with the new folder.
    var newSessionToken: Int {
        get { host?.newSessionToken ?? newSessionTokenValue }
        set { if let host { host.newSessionToken = newValue } else { newSessionTokenValue = newValue } }
    }

    private var newSessionDirectoryValue: String?
    /// Folder to preselect in the new session sheet.
    var newSessionDirectory: String? {
        get { host == nil ? newSessionDirectoryValue : host?.newSessionDirectory }
        set { if let host { host.newSessionDirectory = newValue } else { newSessionDirectoryValue = newValue } }
    }

    private var draftsValue: [String: String] = [:]
    /// Unsent text per session (the composer's and the Session Hub's reply box share it).
    var drafts: [String: String] {
        get { host?.drafts ?? draftsValue }
        set { if let host { host.drafts = newValue } else { draftsValue = newValue } }
    }

    private var attachmentsValue: [String: [URL]] = [:]
    var attachments: [String: [URL]] {
        get { host?.attachments ?? attachmentsValue }
        set { if let host { host.attachments = newValue } else { attachmentsValue = newValue } }
    }

    private var searchTextValue = ""
    var searchText: String {
        get { host?.searchText ?? searchTextValue }
        set { if let host { host.searchText = newValue } else { searchTextValue = newValue } }
    }

    private var collapsedProjectsValue: Set<String> = []
    var collapsedProjects: Set<String> {
        get { host?.collapsedProjects ?? collapsedProjectsValue }
        set { if let host { host.collapsedProjects = newValue } else { collapsedProjectsValue = newValue } }
    }

    private var focusTokenValue = 0
    /// Bumped to move keyboard focus into the composer (the focused pane's, in split view).
    var composerFocusToken: Int {
        get { activePane?.composerFocusToken ?? focusTokenValue }
        set { if let pane = activePane { pane.composerFocusToken = newValue } else { focusTokenValue = newValue } }
    }

    private var findRequestTokenValue = 0
    /// Bumped to open or focus Find in the current view (the focused pane's, in split view).
    var findRequestToken: Int {
        get { activePane?.findRequestToken ?? findRequestTokenValue }
        set { if let pane = activePane { pane.findRequestToken = newValue } else { findRequestTokenValue = newValue } }
    }

    private var renameRequestTokenValue = 0
    /// Bumped to start renaming the session on screen in the title row (the palette's Rename session).
    var renameRequestToken: Int {
        get { host?.renameRequestToken ?? renameRequestTokenValue }
        set { if let host { host.renameRequestToken = newValue } else { renameRequestTokenValue = newValue } }
    }

    private var outlineRequestTokenValue = 0
    /// Bumped to open the title row's outline (the palette's Jump to a message).
    var outlineRequestToken: Int {
        get { host?.outlineRequestToken ?? outlineRequestTokenValue }
        set { if let host { host.outlineRequestToken = newValue } else { outlineRequestTokenValue = newValue } }
    }

    private var requestedMenuValue: ComposerMenu?
    /// A composer menu a slash command asked to open (the composer opens it and clears this).
    var requestedMenu: ComposerMenu? {
        get { activePane.map(\.requestedMenu) ?? requestedMenuValue }
        set { if let pane = activePane { pane.requestedMenu = newValue } else { requestedMenuValue = newValue } }
    }

    private var showUsageValue = false
    /// Set by /usage; the status line opens its usage popover.
    var showUsage: Bool {
        get { activePane?.showUsage ?? showUsageValue }
        set { if let pane = activePane { pane.showUsage = newValue } else { showUsageValue = newValue } }
    }

    /// The Session Hub card whose reply box is open (Command-Return sends its draft).
    private var hubReplyValue: String?
    var hubReplySessionID: String? {
        get { host == nil ? hubReplyValue : host?.hubReplySessionID }
        set { if let host { host.hubReplySessionID = newValue } else { hubReplyValue = newValue } }
    }

    // MARK: Workspace tabs and Zen focus mode

    private var openTabsValue: [WorkspaceTab] = []
    /// Open session and room tabs in the centre stage tab strip.
    var openTabs: [WorkspaceTab] {
        get { host?.openTabs ?? openTabsValue }
        set { if let host { host.openTabs = newValue } else { openTabsValue = newValue } }
    }

    private var closedTabsValue: [WorkspaceTab] = []
    /// Stack of recently closed tabs for Shift-Command-T reopen.
    var closedTabs: [WorkspaceTab] {
        get { host?.closedTabs ?? closedTabsValue }
        set { if let host { host.closedTabs = newValue } else { closedTabsValue = newValue } }
    }

    private var zenModeValue = false
    /// Distraction-free Zen mode: hides both the sidebar and right inspector and restores them on exit.
    var isZenMode: Bool {
        get { host?.isZenMode ?? zenModeValue }
        set { if let host { host.isZenMode = newValue } else { zenModeValue = newValue } }
    }

    @ObservationIgnored private var preZenSidebar = true
    @ObservationIgnored private var preZenContextPanel = true

    private var showPromptLibraryValue = false
    /// Opens the reusable Prompt Library popover or sheet (Shift-Command-L), on the focused pane's composer in split view.
    var showPromptLibrary: Bool {
        get { activePane?.showPromptLibrary ?? showPromptLibraryValue }
        set { if let pane = activePane { pane.showPromptLibrary = newValue } else { showPromptLibraryValue = newValue } }
    }

    private var dismissedAttentionKeysValue: Set<String> = []
    /// Waiting-for-you banners hidden with their X (`AttentionStripView`). Kept here so every copy of the strip (under
    /// the title row, over a page, over a side panel that fills the window) hides the same ones.
    var dismissedAttentionKeys: Set<String> {
        get { host?.dismissedAttentionKeys ?? dismissedAttentionKeysValue }
        set { if let host { host.dismissedAttentionKeys = newValue } else { dismissedAttentionKeysValue = newValue } }
    }

    private var centerPageOpenValue = false
    /// A screen the centre shows in place of its page (New room, Import, Add agents) is open. MainView keeps it set.
    var centerPageOpen: Bool {
        get { host?.centerPageOpen ?? centerPageOpenValue }
        set { if let host { host.centerPageOpen = newValue } else { centerPageOpenValue = newValue } }
    }

    /// The centre's message box is out of view: a screen in the centre or a side panel that fills the window covers it.
    var composerCovered: Bool {
        centerPageOpen || (sidePaneMaximized && showContextPanel && sidePane != .context)
    }

    private var newSessionSubmitTokenValue = 0
    /// Bumped by Session > Send (Command-Return) on the new-session page, which starts the session as Return does.
    var newSessionSubmitToken: Int {
        get { host?.newSessionSubmitToken ?? newSessionSubmitTokenValue }
        set { if let host { host.newSessionSubmitToken = newValue } else { newSessionSubmitTokenValue = newValue } }
    }

    private var scheduleEditorValue: ScheduleEditorRequest?
    /// Open scheduled-task editor and its draft, kept here so switching routes or filling the window with a side pane
    /// does not lose unsaved edits.
    var scheduleEditor: ScheduleEditorRequest? {
        get { host == nil ? scheduleEditorValue : host?.scheduleEditor }
        set { if let host { host.scheduleEditor = newValue } else { scheduleEditorValue = newValue } }
    }

    // MARK: Split view (kept on the window's state)

    /// Sessions side by side; inactive (no panes) when the window shows one session.
    private(set) var split = SplitLayout()
    /// Each pane's own state, made when first needed.
    @ObservationIgnored private var paneStates: [UUID: WindowState] = [:]
    /// Where the layout is saved; nil for windows that never save (snapshots).
    @ObservationIgnored private var splitStorageKey: String?

    @ObservationIgnored private var zoomKeyMonitor: Any?

    // MARK: Zoom (stored in UserDefaults under `Zoom.storageKey`; views read it with @AppStorage)

    static var zoom: Double {
        get { Zoom.clamped(UserDefaults.standard.object(forKey: Zoom.storageKey) as? Double ?? 1) }
        set { UserDefaults.standard.set(Zoom.clamped(newValue), forKey: Zoom.storageKey) }
    }

    func zoomIn() { Self.zoom = Zoom.zoomIn(from: Self.zoom) }
    func zoomOut() { Self.zoom = Zoom.zoomOut(from: Self.zoom) }
    func resetZoom() { Self.zoom = 1 }

    /// The menu shows Command-+; this also accepts Command-= (the same key without Shift), like browsers.
    func installZoomShortcut() {
        guard zoomKeyMonitor == nil else { return }
        zoomKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifiers == .command, event.charactersIgnoringModifiers == "=" else { return event }
            MainActor.assumeIsolated { self?.zoomIn() }
            return nil
        }
    }

    /// True while the pane shows the context panel (or a room's own panel).
    var contextPanelVisible: Bool { showContextPanel && sidePane == .context }

    /// Shows or hides the context panel. With a file or review pane open, switches the pane to the context panel.
    func toggleContextPanel() {
        if let host { return host.toggleContextPanel() }
        withAnimation(.easeOut(duration: 0.18)) {
            sidePaneMaximized = false
            if showContextPanel && sidePane != .context {
                sidePane = .context
            } else {
                showContextPanel.toggle()
                sidePane = .context
            }
        }
        Self.panelDefaults.set(showContextPanel, forKey: "showContextPanel")
    }

    /// Opens a file or review pane on the right, in place of the context panel.
    func openSidePane(_ pane: SidePane) {
        if let host { return host.openSidePane(pane) }
        if sidePane == .context { contextWasOpen = showContextPanel }
        withAnimation(.easeOut(duration: 0.18)) {
            sidePane = pane
            showContextPanel = true
        }
    }

    /// True while the pane shows the review (changes of the session or room on screen).
    var reviewOpen: Bool { showContextPanel && sidePane == .review }

    /// Opens or closes the review pane (Option-Command-R).
    func toggleReview() {
        if reviewOpen { closeSidePane() } else { openSidePane(.review) }
    }

    /// True while the pane shows the browser.
    var browserOpen: Bool { showContextPanel && sidePane == .browser }

    /// Opens or closes the browser pane (Option-Command-B).
    func toggleBrowser() {
        if browserOpen { closeSidePane() } else { openSidePane(.browser) }
    }

    /// True while the pane shows the terminal.
    var terminalOpen: Bool { showContextPanel && sidePane == .terminal }

    /// Shows or hides the terminal pane (Control-backquote). Hiding it puts focus back in the composer; the shells
    /// keep running.
    func toggleTerminal() {
        if terminalOpen {
            closeSidePane()
            composerFocusToken &+= 1
        } else {
            openSidePane(.terminal)
        }
    }

    /// Closes the tab in front of the side panel. Another open tab comes forward; after the last one the context
    /// panel comes back if it was open before.
    func closeSidePane() {
        if let host { return host.closeSidePane() }
        guard sidePane != .context else { return }
        if let kind = sidePane.kind {
            paneContents[kind] = nil
            if let next = paneTabsValue.close(kind), let pane = paneContents[next] {
                withAnimation(.easeOut(duration: 0.18)) { sidePane = pane }
                return
            }
        }
        withAnimation(.easeOut(duration: 0.18)) {
            sidePaneMaximized = false
            sidePane = .context
            showContextPanel = contextWasOpen
        }
    }

    /// Brings an open tab of the side panel forward.
    func selectPaneTab(_ kind: SidePane.Kind) {
        if let host { return host.selectPaneTab(kind) }
        guard paneTabsValue.contains(kind), let pane = paneContents[kind] else { return }
        openSidePane(pane)
    }

    /// Closes one tab of the side panel, in front or not.
    func closePaneTab(_ kind: SidePane.Kind) {
        if let host { return host.closePaneTab(kind) }
        if showContextPanel, sidePane.kind == kind {
            closeSidePane()
            return
        }
        paneTabsValue.close(kind)
        paneContents[kind] = nil
    }

    /// Lets the side panel fill the window, or puts it back beside the conversation.
    func toggleSidePaneMaximized() {
        guard showContextPanel, sidePane != .context else { return }
        withAnimation(.easeOut(duration: 0.18)) { sidePaneMaximized.toggle() }
    }

    func toggleSidebar() {
        if let host { return host.toggleSidebar() }
        withAnimation(.easeOut(duration: 0.18)) {
            showSidebar.toggle()
            if showSidebar { isZenMode = false }
        }
    }

    /// Toggles distraction-free Zen focus mode (Option-Command-Z), remembering the previous panel state.
    func toggleZenMode() {
        if let host { return host.toggleZenMode() }
        withAnimation(.easeOut(duration: 0.18)) {
            if isZenMode {
                isZenMode = false
                showSidebar = preZenSidebar
                showContextPanel = preZenContextPanel
            } else {
                preZenSidebar = showSidebar
                preZenContextPanel = showContextPanel
                isZenMode = true
                showSidebar = false
                showContextPanel = false
            }
        }
    }

    /// Where Settings' Back returns to.
    @ObservationIgnored private var routeBeforeSettings: Route = .session

    /// Shows Settings in the centre of the window.
    func openSettings() {
        if let host { return host.openSettings() }
        if route != .settings { routeBeforeSettings = route }
        route = .settings
    }

    /// Leaves Settings for the screen it was opened from.
    func closeSettings() {
        if let host { return host.closeSettings() }
        guard route == .settings else { return }
        route = routeBeforeSettings == .settings ? .session : routeBeforeSettings
    }

    /// Opens the new session page in the centre of the window (not a sheet), with `directory` preselected.
    func beginNewSession(in directory: String? = nil) {
        if let host { return host.beginNewSession(in: directory) }
        newSessionDirectory = directory
        newSessionToken &+= 1
        route = .newSession
    }

    /// Ensures a tab is registered in the workspace tab strip (keeping at most 14 tabs).
    func registerTab(_ tab: WorkspaceTab) {
        if let host { return host.registerTab(tab) }
        if !openTabs.contains(tab) {
            openTabs.append(tab)
            if openTabs.count > 14 { openTabs.removeFirst() }
        }
        closedTabs.removeAll { $0 == tab }
    }

    /// Open tabs whose session still exists (and is not archived) or whose room still exists, matching `SessionTabsBar`.
    func liveTabs(store: SessionStore, rooms: RoomsController?) -> [WorkspaceTab] {
        openTabs.filter { isLiveTab($0, store: store, rooms: rooms) }
    }

    private func isLiveTab(_ tab: WorkspaceTab, store: SessionStore, rooms: RoomsController?) -> Bool {
        switch tab {
        case .session(let id): store.session(id).map { !$0.info.archived } == true
        case .room(let id): rooms?.state(id) != nil
        }
    }

    /// Closes a tab and activates a live neighbour tab if it was the active one.
    func closeTab(_ tab: WorkspaceTab, store: SessionStore, rooms: RoomsController?) {
        if let host { return host.closeTab(tab, store: store, rooms: rooms) }
        guard let index = openTabs.firstIndex(of: tab) else { return }
        let wasActive: Bool = switch (route, tab) {
        case (.session, .session(let id)): store.selectedSessionID == id
        case (.room, .room(let id)): rooms?.selectedRoomID == id
        default: false
        }
        openTabs.remove(at: index)
        closedTabs.append(tab)
        if closedTabs.count > 20 { closedTabs.removeFirst() }
        guard wasActive else { return }
        let liveIndices = openTabs.indices.filter { isLiveTab(openTabs[$0], store: store, rooms: rooms) }
        if let nextIndex = liveIndices.first(where: { $0 >= index }) ?? liveIndices.last {
            activateTab(openTabs[nextIndex], store: store, rooms: rooms)
        } else {
            store.select(nil)
            route = .session
        }
    }

    /// Closes whichever session or room tab is currently active (Command-W).
    func closeCurrentTab(store: SessionStore, rooms: RoomsController?) {
        if let host { return host.closeCurrentTab(store: store, rooms: rooms) }
        switch route {
        case .session:
            if let id = store.selectedSessionID { closeTab(.session(id), store: store, rooms: rooms) }
        case .room:
            if let id = rooms?.selectedRoomID { closeTab(.room(id), store: store, rooms: rooms) }
        default: break
        }
    }

    /// Reopens the most recently closed tab (Shift-Command-T).
    func reopenLastClosedTab(store: SessionStore, rooms: RoomsController?) {
        if let host { return host.reopenLastClosedTab(store: store, rooms: rooms) }
        while let last = closedTabs.popLast() {
            switch last {
            case .session(let id) where store.session(id).map({ !$0.info.archived }) == true:
                open(id, store: store)
                return
            case .room(let id) where rooms?.state(id) != nil:
                if let rooms { openRoom(id, rooms: rooms) }
                return
            default: continue
            }
        }
    }

    /// Moves forward (+1) or backward (-1) across live open workspace tabs.
    func selectAdjacentTab(_ step: Int, store: SessionStore, rooms: RoomsController?) {
        if let host { return host.selectAdjacentTab(step, store: store, rooms: rooms) }
        let live = liveTabs(store: store, rooms: rooms)
        guard live.count >= 2 else { return }
        let current: WorkspaceTab? = switch route {
        case .session: store.selectedSessionID.map { .session($0) }
        case .room: rooms?.selectedRoomID.map { .room($0) }
        default: nil
        }
        let idx = current.flatMap { live.firstIndex(of: $0) } ?? 0
        let next = live[((idx + step) % live.count + live.count) % live.count]
        activateTab(next, store: store, rooms: rooms)
    }

    private func activateTab(_ tab: WorkspaceTab, store: SessionStore, rooms: RoomsController?) {
        switch tab {
        case .session(let id): open(id, store: store)
        case .room(let id): if let rooms { openRoom(id, rooms: rooms) }
        }
    }

    /// Jumps to the next session or room that needs the user's attention (Option-J / Control-Tab).
    @discardableResult
    func jumpToNextNeedsYou(store: SessionStore, rooms: RoomsController?, marks: SessionAttentionMarks = AttentionCenter.shared.marks) -> Bool {
        if let host { return host.jumpToNextNeedsYou(store: store, rooms: rooms, marks: marks) }
        let source = HubBoardSource(store: store, marks: marks, rooms: rooms)
        let waiting = source.sections(now: Date()).first(where: { $0.bucket == .needsYou })?.items ?? []
        guard !waiting.isEmpty else { return false }
        let currentID: String? = switch route {
        case .session: store.selectedSessionID
        case .room: rooms?.selectedRoomID?.uuidString
        default: nil
        }
        let target: HubCardItem
        if let currentID, let idx = waiting.firstIndex(where: { $0.id == currentID }) {
            target = waiting[(idx + 1) % waiting.count]
        } else {
            target = waiting[0]
        }
        if let roomID = target.roomID, let rooms {
            openRoom(roomID, rooms: rooms)
        } else {
            open(target.id, store: store)
        }
        return true
    }

    /// Shows a session. In split view it opens in the focused pane (or focuses the pane already showing it); from a
    /// pane's own state, in that pane.
    func open(_ sessionID: String, store: SessionStore) {
        if let host, let paneID {
            host.show(sessionID, inPane: paneID, store: store)
            return
        }
        route = .session
        followSelection(sessionID)
        store.select(sessionID)
        registerTab(.session(sessionID))
        composerFocusToken &+= 1
    }

    /// Shows a room in the centre of the window.
    func openRoom(_ roomID: UUID, rooms: RoomsController) {
        rooms.select(roomID)
        route = .room
        registerTab(.room(roomID))
    }

    /// Opens the Nth session in sidebar order (Cmd-1 to Cmd-9), in the focused pane in split view.
    func openSession(number: Int, store: SessionStore) {
        let order = AttentionCenter.shared.sidebarOrder(store: store)
        guard number >= 1, number <= order.count else { return }
        open(order[number - 1].id, store: store)
    }

    /// Opens the session after (step 1) or before (step -1) the selected one in sidebar order, wrapping at the ends
    /// (Shift-Command-] and Shift-Command-[, Control-Tab and Control-Shift-Tab). It steps through the sidebar's rows;
    /// when they offer no other session (every folder folded, or a search that shows only the open session) it steps
    /// through every session, so the menu items never do nothing while they are enabled. In split view it shows in
    /// the focused pane, like Command-1 to 9.
    func openNeighbourSession(_ step: Int, store: SessionStore) {
        let center = AttentionCenter.shared
        // This window's own sidebar: its folds and its search.
        let visible = center.sidebarOrder(store: store, window: self).map(\.id)
        let all = center.sessionOrder(store: store).map(\.id)
        guard let next = SessionCycling.neighbour(of: store.selectedSessionID, visible: visible, all: all, step: step) else { return }
        open(next, store: store)
    }

    func draft(for sessionID: String) -> String { drafts[sessionID] ?? "" }

    /// Sends the draft and attachments of the session this composer belongs to: the pane's own session for a split
    /// pane's state, else the selected session (the focused pane's in split view). On the Session Hub it sends the
    /// open reply box instead (Command-Return), and on the new-session page it starts the session. Nothing is sent
    /// while the message box is out of view.
    func sendDraft(store: SessionStore) {
        guard !composerCovered else { return }
        if route == .newSession {
            newSessionSubmitToken &+= 1
            return
        }
        if host == nil, route == .hub {
            if let id = hubReplySessionID { sendHubReply(to: id, store: store) }
            return
        }
        guard route == .session, let session = composerSession(store: store) else { return }
        let text = draft(for: session.id).trimmingCharacters(in: .whitespacesAndNewlines)
        let files = attachments[session.id] ?? []
        guard !text.isEmpty || !files.isEmpty else { return }
        if files.isEmpty, let command = SlashCommands.parse(text),
           runSlashCommand(command.name, arguments: command.arguments, store: store, session: session) {
            if command.name.lowercased() != "btw" || store.sideQuestionUnavailableReason(session.id) == nil {
                drafts[session.id] = ""
            }
            return
        }
        drafts[session.id] = ""
        attachments[session.id] = []
        Task { await store.send(text, files: files, to: session.id) }
    }

    /// Steers the running agent immediately with the current draft (Option-Return).
    func steerDraft(store: SessionStore) {
        guard route == .session, let session = composerSession(store: store) else { return }
        let text = draft(for: session.id).trimmingCharacters(in: .whitespacesAndNewlines)
        let files = attachments[session.id] ?? []
        guard !text.isEmpty || !files.isEmpty else { return }
        drafts[session.id] = ""
        attachments[session.id] = []
        Task { await store.steerNow(text, files: files, in: session.id) }
    }

    /// The session whose composer this state serves.
    private func composerSession(store: SessionStore) -> SessionModel? {
        if let host, let paneID {
            return host.split.pane(paneID).flatMap { store.session($0.sessionID) }
        }
        return store.selected
    }

    // MARK: Session Hub reply box

    /// Opens the Session Hub's reply box on one card (one at a time).
    func openHubReply(_ sessionID: String) { hubReplySessionID = sessionID }

    func closeHubReply() { hubReplySessionID = nil }

    /// Sends a Hub reply box's draft as a message to that session (queued while its agent works) and closes the box.
    /// Slash commands are not run from the Hub; the text goes as it is, with the files attached to it in the composer.
    func sendHubReply(to sessionID: String, store: SessionStore) {
        let text = draft(for: sessionID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, store.session(sessionID) != nil else { return }
        let files = attachments[sessionID] ?? []
        drafts[sessionID] = ""
        attachments[sessionID] = []
        if hubReplySessionID == sessionID { hubReplySessionID = nil }
        Task { await store.send(text, files: files, to: sessionID) }
    }

    // MARK: Split view

    /// A split pane's own state, for its composer, transcript and status line.
    func paneState(_ paneID: UUID) -> WindowState {
        if let host { return host.paneState(paneID) }
        if let state = paneStates[paneID] { return state }
        let state = WindowState(paneOf: self, paneID: paneID)
        paneStates[paneID] = state
        return state
    }

    /// The focused pane's own state while the window is split (on the window's state only).
    private var activePane: WindowState? {
        guard host == nil, split.isActive, let id = split.focusedID else { return nil }
        return paneState(id)
    }

    /// True when another session can open beside the ones on screen.
    func canOpenBeside(_ sessionID: String, store: SessionStore) -> Bool {
        let layout = host?.split ?? split
        if layout.contains(sessionID: sessionID) { return layout.isActive }
        if layout.isActive { return !layout.isFull }
        guard let selected = store.selected else { return false }
        return selected.id != sessionID && store.session(sessionID) != nil
    }

    /// Opens a session beside the one on screen (Option-click, Open in Split): starts a split with the selected session,
    /// or adds a pane right of the focused one. A session already in a pane gets focus; with four panes open it shows
    /// in the focused pane.
    func openBeside(_ sessionID: String, store: SessionStore) {
        if let host { return host.openBeside(sessionID, store: store) }
        guard store.session(sessionID) != nil else { return }
        route = .session
        if let pane = split.pane(showing: sessionID) {
            focusPane(pane.id, store: store)
            return
        }
        if split.isActive {
            if split.isFull {
                open(sessionID, store: store)
                return
            }
            updateSplit { $0.insert(sessionID, after: $0.focusedID) }
        } else {
            guard let current = store.selected, current.id != sessionID else {
                open(sessionID, store: store)
                return
            }
            updateSplit { $0.start(current.id, beside: sessionID) }
        }
        store.select(sessionID)
        composerFocusToken &+= 1
    }

    /// A session dragged from the sidebar onto the centre, over pane `paneIndex` (0 when there is no split), on its
    /// right half when `after`. Starts or grows the split (up to four panes); with four open it replaces that pane.
    func dropSession(_ sessionID: String, paneIndex: Int, after: Bool, store: SessionStore) {
        if let host { return host.dropSession(sessionID, paneIndex: paneIndex, after: after, store: store) }
        guard store.session(sessionID) != nil else { return }
        route = .session
        if split.isActive {
            let index = min(max(paneIndex, 0), split.panes.count - 1)
            if let pane = split.pane(showing: sessionID) {
                let target = after ? index + 1 : index
                updateSplit { $0.move(pane.id, to: target) }
                store.select(sessionID)
                composerFocusToken &+= 1
                return
            }
            if split.isFull {
                show(sessionID, inPane: split.panes[index].id, store: store)
                registerTab(.session(sessionID))
                return
            }
            updateSplit { $0.insert(sessionID, at: after ? index + 1 : index) }
        } else {
            guard let current = store.selected, current.id != sessionID else {
                open(sessionID, store: store)
                return
            }
            updateSplit { layout in
                if after {
                    layout.start(current.id, beside: sessionID)
                } else {
                    layout.start(sessionID, beside: current.id)
                    if let pane = layout.pane(showing: sessionID) { layout.focus(pane.id) }
                }
            }
        }
        store.select(sessionID)
        registerTab(.session(sessionID))
        composerFocusToken &+= 1
    }

    /// Opens the most recent session that is not on screen beside the others (the palette's Open in Split).
    func openNextBeside(store: SessionStore) {
        let shown = Set(split.panes.map(\.sessionID) + [store.selectedSessionID].compactMap { $0 })
        // From every session, not only the sidebar's rows: a folded folder or a sidebar search must not leave the
        // command with nothing to open.
        guard let next = AttentionCenter.shared.sessionOrder(store: store).first(where: { !shown.contains($0.id) }) else { return }
        openBeside(next.id, store: store)
    }

    /// Makes a pane the focused one: its session becomes the window's selected session.
    func focusPane(_ paneID: UUID, store: SessionStore) {
        if let host { return host.focusPane(paneID, store: store) }
        guard let pane = split.pane(paneID) else { return }
        if split.focusedID != paneID { updateSplit { $0.focus(paneID) } }
        if store.selectedSessionID != pane.sessionID { store.select(pane.sessionID) }
    }

    /// Shows another session in a pane and focuses it. A session already in another pane gets focus there instead.
    func show(_ sessionID: String, inPane paneID: UUID, store: SessionStore) {
        if let host { return host.show(sessionID, inPane: paneID, store: store) }
        route = .session
        if let existing = split.pane(showing: sessionID) {
            focusPane(existing.id, store: store)
        } else {
            updateSplit {
                $0.show(sessionID, in: paneID)
                $0.focus(paneID)
            }
            store.select(sessionID)
        }
        paneState(paneID).composerFocusToken &+= 1
    }

    /// Closes a pane (Control-Command-W closes the focused one). With one pane left the window shows that session alone.
    func closePane(_ paneID: UUID, store: SessionStore) {
        if let host { return host.closePane(paneID, store: store) }
        let remaining = updateSplit { $0.remove(paneID) }
        paneStates[paneID] = nil
        if let remaining {
            paneStates = [:]
            store.select(remaining)
        } else if let focused = split.focused, store.selectedSessionID != focused.sessionID {
            store.select(focused.sessionID)
        }
        composerFocusToken &+= 1
    }

    /// Back to one session: the focused pane's.
    func closeSplit(store: SessionStore) {
        if let host { return host.closeSplit(store: store) }
        guard split.isActive else { return }
        let keep = split.focused?.sessionID
        updateSplit { $0.clear() }
        paneStates = [:]
        if let keep, store.selectedSessionID != keep { store.select(keep) }
    }

    /// Moves to the next or previous pane.
    func focusNeighbourPane(_ step: Int, store: SessionStore) {
        if let host { return host.focusNeighbourPane(step, store: store) }
        guard split.isActive, let index = split.panes.firstIndex(where: { $0.id == split.focusedID }) else { return }
        let count = split.panes.count
        focusPane(split.panes[((index + step) % count + count) % count].id, store: store)
        composerFocusToken &+= 1
    }

    /// Drags the divider right of pane `index`; `save` once the drag ends.
    func resizeSplit(divider index: Int, from start: [Double], by delta: Double, minFraction: Double, save: Bool) {
        updateSplit(save: save) { $0.resize(divider: index, from: start, by: delta, minFraction: minFraction) }
    }

    func equalizePanes() {
        updateSplit { $0.equalize() }
    }

    /// Keeps the focused pane on the selected session when something else selects one (a new session, a fork, a
    /// subagent link): a session already in a pane gets focus there, any other replaces the focused pane's session.
    func followSelection(_ sessionID: String?) {
        guard host == nil, split.isActive, let sessionID, split.focused?.sessionID != sessionID else { return }
        if let pane = split.pane(showing: sessionID) {
            updateSplit { $0.focus(pane.id) }
        } else if let focused = split.focusedID {
            updateSplit { $0.show(sessionID, in: focused) }
        }
    }

    /// Drops panes whose sessions were deleted or archived.
    func pruneSplit(store: SessionStore) {
        guard host == nil, split.isActive else { return }
        let remaining = updateSplit { layout in
            layout.keepPanes { id in store.session(id).map { !$0.info.archived } ?? false }
        }
        paneStates = paneStates.filter { split.pane($0.key) != nil }
        if let remaining {
            store.select(remaining)
        } else if let focused = split.focused, store.selectedSessionID != focused.sessionID {
            store.select(focused.sessionID)
        }
    }

    /// Restores this window's saved layout once sessions have loaded, and saves every later change under `key`.
    func restoreSplit(store: SessionStore, key: String = "main") {
        guard host == nil, splitStorageKey == nil else { return }
        splitStorageKey = "splitLayout." + key
        guard let data = UserDefaults.standard.data(forKey: "splitLayout." + key),
              var saved = try? JSONDecoder().decode(SplitLayout.self, from: data), saved.isWellFormed else { return }
        saved.keepPanes { id in store.session(id).map { !$0.info.archived } ?? false }
        guard saved.isWellFormed else { return }
        split = saved
        if let focused = saved.focused { store.select(focused.sessionID) }
    }

    /// Snapshots: shows these sessions side by side, the one at `focused` selected.
    func showSplitForSnapshot(_ sessionIDs: [String], focused: Int, store: SessionStore) {
        var layout = SplitLayout()
        guard sessionIDs.count >= 2 else { return }
        layout.start(sessionIDs[0], beside: sessionIDs[1])
        for id in sessionIDs.dropFirst(2) { layout.insert(id, after: layout.panes.last?.id) }
        if layout.panes.indices.contains(focused) { layout.focus(layout.panes[focused].id) }
        layout.equalize()
        split = layout
        paneStates = [:]
        route = .session
        if let pane = layout.focused { store.select(pane.sessionID) }
    }

    @discardableResult
    private func updateSplit<T>(save: Bool = true, _ change: (inout SplitLayout) -> T) -> T {
        var layout = split
        let result = change(&layout)
        if layout != split { split = layout }
        if save { saveSplit() }
        return result
    }

    private func saveSplit() {
        guard let splitStorageKey else { return }
        if split.isActive, let data = try? JSONEncoder().encode(split) {
            UserDefaults.standard.set(data, forKey: splitStorageKey)
        } else {
            UserDefaults.standard.removeObject(forKey: splitStorageKey)
        }
    }

    // MARK: Slash commands

    /// Runs Ensemble's own command, or the engine's. Returns false when the name is neither, so the text
    /// is sent as a normal message.
    @discardableResult
    func runSlashCommand(_ name: String, arguments: String, store: SessionStore, session: SessionModel) -> Bool {
        let args = arguments.trimmingCharacters(in: .whitespaces)
        switch name.lowercased() {
        case "new":
            beginNewSession(in: session.directory)
        case "goal":
            store.runGoalCommand(args, in: session.id)
        case "model":
            let query = args.lowercased()
            if !query.isEmpty, let model = store.models.first(where: {
                $0.available && ($0.name.lowercased().contains(query) || $0.ref.description.lowercased().contains(query))
            }) {
                Task { await ModelSwitcher.pick(model.ref, session: session, store: store, window: self) }
            } else {
                requestedMenu = .model
            }
        case "effort":
            guard let options = store.options(for: session.info.model), !options.effortLevels.isEmpty else {
                store.addNotice("This model has no effort setting", to: session.id)
                return true
            }
            let query = args.lowercased().replacingOccurrences(of: " ", with: "")
            if let level = options.effortLevels.first(where: { $0.rawValue == query || $0.label.lowercased().replacingOccurrences(of: " ", with: "") == query }) {
                Task { await store.setEffort(level, for: session.id) }
            } else {
                requestedMenu = .effort
            }
        case "fast":
            guard store.options(for: session.info.model)?.supportsFastMode == true else {
                store.addNotice("Fast mode is not available for this model", to: session.id)
                return true
            }
            let on = args.lowercased() == "on" ? true : (args.lowercased() == "off" ? false : !session.fastMode)
            Task { await store.setFastMode(on, for: session.id) }
        case "mode":
            let query = args.lowercased()
            let mode: PermissionMode? = switch query {
            case "ask", "ask permissions": .ask
            case "edits", "accept", "acceptedits", "accept edits": .acceptEdits
            case "auto", "auto mode": .auto
            case "bypass", "bypass permissions": .bypass
            default: nil
            }
            if let mode { Task { await store.setPermissionMode(mode, for: session.id) } } else { requestedMenu = .mode }
        case "compact":
            if store.engineHasCommand("compact", sessionID: session.id) {
                Task { await store.runCommand("compact", arguments: args, in: session.id) }
            } else {
                store.addNotice("This engine cannot compact the conversation", to: session.id)
            }
        case "fork":
            guard store.supportsHistory else {
                store.addNotice("This engine does not support forking", to: session.id)
                return true
            }
            Task { if await store.fork(session.id, atMessageID: nil) != nil { composerFocusToken &+= 1 } }
        case "rewind":
            guard store.supportsHistory else {
                store.addNotice("This engine does not support rewinding", to: session.id)
                return true
            }
            guard !session.isWorking else {
                store.addNotice("Rewind is unavailable while the agent is working", to: session.id)
                return true
            }
            if !store.beginRewindOfLastMessage(session.id) {
                store.addNotice("Nothing to rewind yet", to: session.id)
            }
        case "clear":
            Task {
                try? await store.newSession(directory: session.directory, model: session.info.model, permissionMode: session.permissionMode)
                composerFocusToken &+= 1
            }
        case "hub":
            route = .hub
        case "usage":
            route = .usage
        case "prompts":
            showPromptLibrary = true
        case "zen":
            toggleZenMode()
        case "btw":
            if let reason = store.sideQuestionUnavailableReason(session.id) {
                store.addNotice(reason, to: session.id)
            } else if args.isEmpty {
                store.openSideQuestion(for: session.id)
            } else {
                Task { await store.askSideQuestion(args, about: session.id) }
            }
        case "help":
            store.addNotice("Return sends, Shift-Return adds a line, Shift-Tab switches the permission mode, "
                            + "Esc or Command-period stops the agent, Command-semicolon asks a side question, "
                            + "Command-1 to 9 switch sessions, Option-Command-I shows the context panel. Type / for commands.", to: session.id)
        default:
            guard store.commandsControl != nil, store.engineHasCommand(name, sessionID: session.id) else { return false }
            Task { await store.runCommand(name, arguments: args, in: session.id) }
        }
        return true
    }
}

/// Composer menus a command can open.
enum ComposerMenu: Hashable {
    case model, mode, effort
}

/// App appearance setting. Dark is the default.
enum AppearanceSetting: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dark: "Dark"
        case .light: "Light"
        case .system: "Match system"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}
