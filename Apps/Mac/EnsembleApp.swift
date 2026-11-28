import SwiftUI
import EnsembleKit

/// Owns the engine for the whole app: the real OpenCode service (through `EngineManager`), or the
/// preview engine when launched with `--preview` (or `ENSEMBLE_PREVIEW=1`). The session store is
/// created once the engine is ready.
@MainActor
@Observable
final class AppEngine {
    /// Sample data instead of the real engine and files: `--preview`, `ENSEMBLE_PREVIEW=1`, or a snapshot render. The
    /// switches live in one place (`SavedFilesGuard`), which the kit's own saved-file stores read too.
    static var usePreview: Bool { SavedFilesGuard.usesSampleData() }

    let manager = EngineManager(defaultDirectory: NSHomeDirectory())
    private(set) var store: SessionStore?
    /// The iPhone remote, available once the store exists.
    private(set) var remote: RemoteControlController?
    /// Rooms (agents working together), available once the store exists. They use the store's engine, so a room can
    /// mix Claude, Gemini and OpenCode agents.
    private(set) var rooms: RoomsController?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var quitObserver: (any NSObjectProtocol)?
    /// Sends each session to OpenCode or to the Claude engine (Claude models on the user's own subscription).
    @ObservationIgnored private(set) var router: EngineRouter?
    /// Ensemble's own OpenCode server for folders the user has not trusted: started without project config, so new
    /// OpenCode sessions there never load the folder's opencode.json, plugins, MCP servers or AGENTS.md.
    let privateOpenCode = PrivateOpenCodeServer(configuration: .init(defaultDirectory: NSHomeDirectory()))

    var status: EngineStatus {
        if Self.usePreview, let url = URL(string: "preview://local") { return .running(version: "preview", url: url) }
        return manager.status
    }

    func start() {
        guard store == nil, watchTask == nil else { return }
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopAgentProcesses() }
        }
        if Self.usePreview {
            open(SessionStore(engine: PreviewEngine()))
            return
        }
        manager.start()
        watchTask = Task { [weak self] in
            guard let self else { return }
            for await status in self.manager.statusUpdates() {
                guard case .running = status, let client = self.manager.client else { continue }
                if let router = self.router {
                    // OpenCode came back with a new address or password: swap the client in place.
                    if (router.registration(id: "opencode")?.engine as? OpenCodeClient) !== client {
                        router.register(client, providers: [], id: "opencode")
                        self.privateOpenCode.credentialSource = client
                    }
                    continue
                }
                guard self.store == nil else { continue }
                let router = EngineRouter.standard(openCode: client, claude: ClaudeCodeEngine())
                // Gemini through Google's official `agy acp`, on the user's own Google AI plan.
                let antigravity = ACPAgentRegistry.antigravity
                if ACPAgentRegistry.installation(antigravity).installed {
                    router.register(ACPEngine(agent: antigravity), providers: [antigravity.id], billing: .subscription,
                                    id: "antigravity", name: "Google Antigravity")
                }
                self.startPrivateOpenCode(router: router, sharedClient: client)
                self.router = router
                self.open(SessionStore(engine: router))
            }
        }
    }

    private func open(_ newStore: SessionStore) {
        let defaults = UserDefaults.standard
        newStore.defaultModel = defaults.string(forKey: "defaultModel").flatMap(ModelRef.init(string:))
        newStore.defaultPermissionMode = defaults.string(forKey: "defaultPermissionMode").flatMap(PermissionMode.init(rawValue:)) ?? .auto
        // Ollama, LM Studio, other runtimes on their usual ports and servers added in Settings: whether each answers,
        // its models' size, context and tool calling. OpenCode's config is only written from a button in Settings.
        // Sample data never asks this Mac's runtimes, never starts one and never writes a config.
        newStore.watchLocalModels(Self.usePreview ? LocalModelSamples.center() : LocalModelsCenter.forThisMac(isPreview: false))
        store = newStore
        // Ensemble's tools for agents (propose_session, the browser tools); never in previews.
        if !Self.usePreview { AgentToolsCenter.shared.start(store: newStore) }
        let remoteHost = MacRemoteHost(store: newStore)
        let remoteControl = RemoteControlController(
            host: remoteHost,
            tokenStore: Self.usePreview ? InMemoryRemoteTokenStore() : KeychainRemoteTokenStore(),
            identityStore: Self.usePreview ? InMemoryRelayIdentityStore() : KeychainRelayIdentityStore())
        remote = remoteControl
        // Sample data keeps its rooms in memory and never runs git, so it never touches saved rooms or real folders.
        let roomsController = RoomsController(api: newStore.engine,
                                              store: Self.usePreview ? InMemoryRoomStore() : FileRoomStore.standard,
                                              git: Self.usePreview ? nil : ProcessGitOps())
        rooms = roomsController
        // Rooms on the iPhone.
        remoteHost.rooms = roomsController
        // The Dock badge and the menu bar count rooms waiting on a decision (room agents' prompts count as sessions).
        AttentionCenter.shared.extraNeedsYou = { [weak roomsController] in roomsController?.decisionsWaiting ?? 0 }
        Task {
            await newStore.start()
            // One look at the local runtimes once the model list is in, so a model whose runtime is not running is
            // marked from the start. A refused connection returns at once; nothing waits for this.
            Task { await newStore.localModels?.refresh() }
            // Scheduled tasks and usage totals run inside Ensemble, for every engine.
            ScheduleCenter.shared.start(store: newStore, preview: Self.usePreview)
            UsageCenter.shared.start(store: newStore, preview: Self.usePreview)
            await roomsController.start()
            roomsController.syncAgents(into: newStore)
            // Preview builds (often ad-hoc signed) never touch the real pairing in the keychain.
            if !Self.usePreview { await remoteControl.restore() }
        }
    }

    func retry() {
        Task { await manager.checkNow() }
    }

    /// Restarts the OpenCode service so it runs the copy that is on disk now (after an update), then checks again.
    func restartService() {
        Task { await manager.restartService() }
    }

    /// Untrusted folders get their own OpenCode server. Until it answers, its slot in the router refuses new sessions
    /// (never falling back to the shared service); each time it (re)starts its client takes the slot and the session
    /// list is reloaded so its sessions appear.
    private func startPrivateOpenCode(router: EngineRouter, sharedClient: OpenCodeClient) {
        router.registerForUntrustedFolders(OpenCodeStandIn(reason: "starting"))
        privateOpenCode.credentialSource = sharedClient
        // Browser sign-ins are not copied to the private server; the router refuses those models in untrusted folders.
        privateOpenCode.onSignInOnlyProvidersChanged = { providers in
            router.setProvidersNeedingTrustedFolders(providers)
        }
        privateOpenCode.onReady = { [weak self] client in
            router.registerForUntrustedFolders(client)
            Task { await self?.store?.reloadSessions() }
        }
        if let executable = manager.executableURL {
            privateOpenCode.start(executable: executable)
        }
    }

    /// Stops the `claude` and `agy` processes Ensemble started, waiting at most two seconds so quitting
    /// never hangs, and the private OpenCode server. (They also exit by themselves once their input closes.)
    private func stopAgentProcesses() {
        privateOpenCode.stop(wait: 0)
        guard let router else { return }
        let claude = router.registration(id: "claude")?.engine as? ClaudeCodeEngine
        let antigravity = router.registration(id: "antigravity")?.engine as? ACPEngine
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await claude?.shutdown()
            await antigravity?.shutdown()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }
}

@main
struct EnsembleApp: App {
    /// Asks before quitting with programs running in terminal tabs, and ends the terminal shells on quit.
    @NSApplicationDelegateAdaptor(EnsembleAppDelegate.self) private var appDelegate
    @State private var app = AppEngine()
    @State private var window = WindowState()
    @State private var search = SearchCenter()
    @State private var power = PowerController.makeForMac()
    @AppStorage("appearance") private var appearance = AppearanceSetting.dark.rawValue
    @AppStorage(Zoom.storageKey) private var zoom = 1.0

    init() {
        // `--render-snapshots <dir>` writes PNGs of key views and quits before any window opens.
        if let directory = SnapshotRenderer.requestedDirectory() {
            SnapshotRenderer.run(outputDirectory: directory)
            exit(0)
        }
        // A notification clicked while Ensemble was closed opens its session once sessions load.
        AttentionCenter.shared.installNotificationHandler()
    }

    private var colorScheme: ColorScheme? {
        (AppearanceSetting(rawValue: appearance) ?? .dark).colorScheme
    }

    /// The running engine's version for the About window; nil while it is starting or missing.
    private var engineVersionText: String? {
        if case .running(let version, _) = app.status, version != "preview" { return version }
        return nil
    }

    var body: some Scene {
        Window("Ensemble", id: "main") {
            Group {
                if let store = app.store {
                    MainView(store: store, window: window, rooms: app.rooms, search: search, remote: app.remote)
                } else {
                    EngineStatusView(status: app.status, installedVersion: app.manager.installedVersion,
                                     retry: app.retry, restart: app.restartService,
                                     checkAgain: { _ = await app.manager.checkNow() })
                }
            }
            .frame(minWidth: 980, minHeight: 620)
            // In full screen the toolbar would be its own empty strip over the title row; MainView draws the buttons.
            .windowToolbarFullScreenVisibility(.onHover)
            .ensembleTheme()
            .preferredColorScheme(colorScheme)
            .environment(power)
            .task { app.start() }
            .task { await power.start() }
            .task { ScheduleCenter.shared.power = power }
            .task { MenuShortcuts.install() }
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            EnsembleCommands(app: app, window: window)
            FindingCommands(search: search, hasStore: app.store != nil)
            UpdateCommands()
        }

        Window("About Ensemble", id: "about") {
            AboutView(engineVersion: engineVersionText)
                .ensembleTheme()
                .environment(\.zoom, 1)
                .preferredColorScheme(colorScheme)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Pair iPhone", id: "pair-iphone") {
            Group {
                if let remote = app.remote {
                    ScrollView {
                        RemoteControlSettingsView(controller: remote)
                            .padding(24)
                    }
                } else {
                    EngineStatusView(status: app.status, installedVersion: app.manager.installedVersion,
                                     retry: app.retry, restart: app.restartService,
                                     checkAgain: { _ = await app.manager.checkNow() })
                }
            }
            .frame(minWidth: 520, minHeight: 580)
            .ensembleTheme()
            .environment(\.zoom, CGFloat(Zoom.clamped(zoom)))
            .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 520, height: 600)
    }
}

/// Menu bar commands and keyboard shortcuts.
struct EnsembleCommands: Commands {
    let app: AppEngine
    let window: WindowState

    /// A session or a room is on screen, so there are changes to review.
    private var reviewAvailable: Bool {
        window.route == .room ? app.rooms?.selectedEngine != nil : app.store?.selected != nil
    }

    var body: some Commands {
        // Nothing to print; this also frees Shift-Command-P (Page Setup) for the command palette.
        CommandGroup(replacing: .printItem) {}

        // Settings is a page in the main window, not a separate window.
        CommandGroup(replacing: .appSettings) {
            Button("Settings...") { window.openSettings() }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(app.store == nil)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Session") { window.beginNewSession() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(app.store == nil)
            Button("New Room") { app.rooms?.beginNewRoom() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(app.rooms == nil)
            Button("New Compete Room") { app.rooms?.beginNewRoom(template: .compete) }
                .disabled(app.rooms == nil)
            Button("New Blind Debate") { app.rooms?.beginNewRoom(template: .blindDebate) }
                .disabled(app.rooms == nil)
            Divider()
            Button("Import Claude Sessions...") { if let store = app.store { ClaudeImportCenter.shared.show(store: store) } }
                .disabled(!ClaudeImportCenter.canImport(app.store))
        }

        CommandMenu("Session") {
            Button("Send") { if let store = app.store { window.sendDraft(store: store) } }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(app.store == nil)
            // Command-period, the macOS cancel shortcut. Escape stops the agent from the message box only (`StopKeys`):
            // as this item's shortcut, the menu bar would take it before any popover, field or page saw it.
            Button("Stop") { if let store = app.store { Task { await store.stop() } } }
                .keyboardShortcut(StopKeys.menuKey, modifiers: StopKeys.menuModifiers)
                .disabled(window.route != .session || !(app.store?.selected?.isWorking ?? false))
            Button("Prompt Library") { window.showPromptLibrary.toggle() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(window.route != .session || app.store?.selected == nil)
            Divider()
            Button("Jump to Next Waiting Agent") {
                if let store = app.store { window.jumpToNextNeedsYou(store: store, rooms: app.rooms) }
            }
            .keyboardShortcut("j", modifiers: .option)
            .disabled(app.store == nil)
            Button("Session Hub") { window.route = .hub }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(app.store == nil)
            Button("Usage & Scoreboard") { window.route = .usage }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(app.store == nil)
            Divider()
            Button("Next Tab") {
                if let store = app.store { window.selectAdjacentTab(1, store: store, rooms: app.rooms) }
            }
            .disabled(window.openTabs.count < 2)
            Button("Previous Tab") {
                if let store = app.store { window.selectAdjacentTab(-1, store: store, rooms: app.rooms) }
            }
            .disabled(window.openTabs.count < 2)
            Button("Close Tab") {
                if let store = app.store { window.closeCurrentTab(store: store, rooms: app.rooms) }
            }
            .keyboardShortcut("w", modifiers: [.command, .option])
            .disabled(window.openTabs.isEmpty)
            Button("Reopen Closed Tab") {
                if let store = app.store { window.reopenLastClosedTab(store: store, rooms: app.rooms) }
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(window.closedTabs.isEmpty)
            Divider()
            Button("Next Session") { if let store = app.store { window.openNeighbourSession(1, store: store) } }
                .appShortcut(.nextSession)
                .disabled((app.store?.sessions.count ?? 0) < 2)
            Button("Previous Session") { if let store = app.store { window.openNeighbourSession(-1, store: store) } }
                .appShortcut(.previousSession)
                .disabled((app.store?.sessions.count ?? 0) < 2)
            Divider()

            let order = app.store.map { AttentionCenter.shared.sidebarOrder(store: $0) } ?? []
            ForEach(1...9, id: \.self) { number in
                Button(number <= order.count ? order[number - 1].title : "Session \(number)") {
                    if let store = app.store { window.openSession(number: number, store: store) }
                }
                .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
                .disabled(number > order.count)
            }
        }

        CommandGroup(after: .windowArrangement) {
            PairIPhoneButton()
        }

        CommandGroup(after: .sidebar) {
            Button(window.showSidebar ? "Hide Sidebar" : "Show Sidebar") { window.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Button(window.contextPanelVisible ? "Hide Context Panel" : "Show Context Panel") { window.toggleContextPanel() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button(window.isZenMode ? "Exit Zen Focus Mode" : "Enter Zen Focus Mode") { window.toggleZenMode() }
                .keyboardShortcut("z", modifiers: [.command, .option])
            ReviewMenuCommand(isOpen: window.reviewOpen, isAvailable: reviewAvailable) { window.toggleReview() }
            BrowserMenuCommand(isOpen: window.browserOpen) { window.toggleBrowser() }
            TerminalMenuCommand(isOpen: window.terminalOpen, isAvailable: app.store != nil) { window.toggleTerminal() }
            Button("Close Side Pane Tab") { window.closeSidePane() }
                .appShortcut(.closeSidePaneTab)
                .disabled(!(window.showContextPanel && window.sidePane != .context))
            Button(window.sidePaneMaximized ? "Put Side Pane Back" : "Fill Window with Side Pane") { window.toggleSidePaneMaximized() }
                .disabled(!(window.showContextPanel && window.sidePane != .context))
            Divider()
            // Command-= also zooms in (handled by WindowState.installZoomShortcut).
            Button("Zoom In") { window.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { window.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { window.resetZoom() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
        }
    }
}

/// Menu bar key equivalents SwiftUI does not let the app change.
@MainActor
enum MenuShortcuts {
    private static var observer: (any NSObjectProtocol)?

    /// Command-semicolon asks a side question (the composer), but AppKit's Edit > Spelling and Grammar > Check
    /// Document Now has the same key equivalent, and the menu bar would take it while the composer's text view has
    /// focus. That item loses its key equivalent (it stays in the menu); done again whenever a menu gains items,
    /// because SwiftUI rebuilds menus.
    static func install() {
        freeSideQuestionKey()
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { freeSideQuestionKey() }
        }
    }

    static func freeSideQuestionKey() {
        guard let menu = NSApp.mainMenu else { return }
        clear(in: menu)
    }

    private static func clear(in menu: NSMenu) {
        for item in menu.items {
            if item.action == #selector(NSText.checkSpelling(_:)), item.keyEquivalent == ";",
               item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == .command {
                item.keyEquivalent = ""
            }
            if let submenu = item.submenu { clear(in: submenu) }
        }
    }
}
