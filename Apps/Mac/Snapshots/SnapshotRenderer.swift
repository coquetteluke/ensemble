import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// `Ensemble --render-snapshots <dir>` renders key views with sample data to PNG files (2x) and quits.
/// Lets the look be checked without screen recording permission and without opening windows.
@MainActor
enum SnapshotRenderer {
    /// `--zoom <percent>` (for example 80, 100, 150); defaults to 100.
    static var requestedZoom: CGFloat {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--zoom"), index + 1 < arguments.count,
              let percent = Double(arguments[index + 1]) else { return 1 }
        return CGFloat(percent / 100)
    }

    static func requestedDirectory() -> URL? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--render-snapshots") else { return nil }
        let path = index + 1 < arguments.count ? arguments[index + 1] : "test-output/snapshots"
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// `--only <prefix>`: render only the snapshots whose file name starts with `prefix`, for example `settings`,
    /// `settings-page-models` or `model-picker`. Nil renders everything. `parity` is the one value that is not a file
    /// name: it renders the screens in `ParitySnapshots`.
    static var requestedPrefix: String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--only"), index + 1 < arguments.count, !arguments[index + 1].isEmpty else { return nil }
        return arguments[index + 1]
    }

    /// A power controller that is never started, so the Keep awake button draws in its off state.
    static let power = PowerController(backend: MacPowerBackend(), defaults: UserDefaults(suiteName: "ensemble-snapshots") ?? .standard)

    static func run(outputDirectory: URL) {
        let zoom = requestedZoom
        _ = NSApplication.shared
        // Windows made from here on keep the side pane's open state in memory: a snapshot run never reads or changes
        // the real `showContextPanel` setting.
        WindowState.panelDefaults = InMemoryDefaults()
        // Snapshots draw the default fonts, whatever is chosen on this Mac, and never read added fonts.
        // `--chat-font <id>` and `--interface-font <id>` draw every snapshot in another built-in font.
        FontStore.shared = .temporary()
        for role in FontRole.allCases {
            let arguments = CommandLine.arguments
            guard let index = arguments.firstIndex(of: "--\(role.rawValue)-font"), index + 1 < arguments.count,
                  let font = FontStore.shared.choices.first(where: { $0.id == arguments[index + 1] }) else { continue }
            FontStore.shared.select(font, for: role)
        }
        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        } catch {
            print("Could not create \(outputDirectory.path): \(error.localizedDescription)")
            return
        }

        // `--only parity` renders just the screens in `ParitySnapshots`, for a quick look while working on them.
        let only = requestedPrefix
        if only == "parity" {
            ParitySnapshots.render(to: outputDirectory, zoom: zoom)
            return
        }

        let store = SessionStore(engine: PreviewEngine())
        store.seed(PreviewData.seed())
        let window = WindowState()
        window.showSidebar = true
        window.showContextPanel = true
        guard let main = store.selected else {
            print("No sample session to render")
            return
        }
        // Effort, fast mode and the engine's slash commands come from the preview engine asynchronously.
        Task { @MainActor in
            await store.loadModelOptions(for: main.info.model)
            await store.loadCommands(directory: main.directory)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        var written: [String] = []
        func save<V: View>(_ name: String, width baseWidth: CGFloat, height baseHeight: CGFloat?, scheme: ColorScheme = .dark,
                           @ViewBuilder _ view: () -> V) {
            // With `--only`, a snapshot with another name is not built at all.
            if let only, !name.hasPrefix(only) { return }
            // Whole windows keep their size and zoom their content; single views grow with the zoom.
            let isWindow = baseWidth == 1440
            let width = isWindow ? baseWidth : baseWidth * zoom
            let height = isWindow ? baseHeight : baseHeight.map { $0 * zoom }
            let content = SnapshotCanvas(width: width, height: height) { view() }
                .ensembleTheme()
                .environment(\.colorScheme, scheme)
                .environment(\.isSnapshot, true)
                .environment(\.zoom, zoom)
                .environment(power)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            renderer.proposedSize = ProposedViewSize(width: width, height: height)
            guard let image = renderer.cgImage else {
                print("Failed to render \(name)")
                return
            }
            let url = outputDirectory.appendingPathComponent(name + ".png")
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                print("Failed to write \(name)")
                return
            }
            CGImageDestinationAddImage(destination, image, nil)
            if CGImageDestinationFinalize(destination) { written.append(url.path) }
        }

        // Full window, dark and light.
        save("main-window-dark", width: 1440, height: 900) {
            MainView(store: store, window: window, remoteControlOverride: true, zoomOverride: zoom)
        }
        save("main-window-light", width: 1440, height: 900, scheme: .light) {
            MainView(store: store, window: window, remoteControlOverride: true, zoomOverride: zoom)
        }

        // Context panel alone, collapsed and with connectors open.
        save("context-panel", width: MainView.panelWidth, height: 1000) {
            ContextPanelView(store: store, session: main, remoteControl: .constant(true), topInset: 15)
        }
        save("context-panel-connectors", width: MainView.panelWidth, height: 1180) {
            ContextPanelView(store: store, session: main, remoteControl: .constant(true), topInset: 15, connectorsInitiallyExpanded: true)
        }

        // Composer with the permission mode menu open above it, and the model menu.
        save("composer-mode-menu", width: 820, height: nil) {
            ComposerMenuSnapshot(store: store, session: main, window: window)
        }

        // Settings, the Accounts section's column as the Settings page draws it: its title over the accounts list.
        save("settings-accounts", width: 640, height: 780) {
            SettingsAccountsColumn(store: store)
        }

        // First launch without the engine: ready to install (with and without Homebrew), downloading, and a failure.
        let noHomebrew = EngineSetup(homebrewInstalled: false, openCodeInstalled: false)
        let withHomebrew = EngineSetup(homebrewInstalled: true, openCodeInstalled: false)
        let setups: [(String, EngineSetup, EngineSetupView.Install)] = [
            ("engine-setup", noHomebrew, .idle),
            ("engine-setup-homebrew", withHomebrew, .idle),
            ("engine-setup-downloading", noHomebrew, .working(.downloading(fraction: 0.43))),
            ("engine-setup-failed", noHomebrew, .failed(EngineInstaller.InstallError.wrongChecksum.localizedDescription)),
        ]
        for (name, setup, install) in setups {
            for scheme in [ColorScheme.dark, .light] {
                save("\(name)-\(scheme == .dark ? "dark" : "light")", width: 980, height: 620, scheme: scheme) {
                    EngineSetupView(retry: {}, fixedSetup: setup, install: install)
                }
            }
        }

        // Single cards.
        let permission = main.pendingPermissions.first
            ?? PermissionRequest(id: "p", sessionID: main.id, kind: "bash", title: "swift test --parallel")
        save("permission-card", width: 760, height: nil) {
            PermissionCardView(request: permission)
                .padding(24)
        }
        let editTool = main.items.compactMap { item -> ToolCallInfo? in
            if case .tool(let tool) = item, tool.diff != nil { return tool }
            return nil
        }.first
        if let editTool {
            save("tool-card-diff", width: 760, height: nil) {
                VStack(alignment: .leading, spacing: 8) {
                    ToolCardView(tool: editTool, expanded: true)
                    ForEach(main.items.compactMap { item -> ToolCallInfo? in
                        if case .tool(let tool) = item, tool.diff == nil { return tool }
                        return nil
                    }) { tool in
                        if tool.name == "task" {
                            SubagentCardView(tool: tool)
                        } else {
                            ToolCardView(tool: tool, expanded: tool.name == "bash")
                        }
                    }
                }
                .environment(\.sessionDirectory, main.directory)
                .padding(24)
            }
        }

        // Room transcript with agent names and a board message.
        if let room = store.session("ses_db_debate") {
            save("room-transcript", width: 800, height: nil) {
                TranscriptList(items: room.items, resolutions: room.resolutions, agents: store.agents)
                    .padding(28)
            }
        }

        // Activity groups, inline visuals, an SVG image, the task list and the working row.
        save("transcript-polish", width: 800, height: nil) {
            PolishSnapshot(main: main)
                .environment(\.sessionDirectory, main.directory)
                .padding(28)
        }

        // Hover actions under your messages: idle, while the agent works, and on an engine without history.
        save("message-actions", width: 800, height: nil) {
            MessageActionsSnapshot()
                .padding(28)
        }

        // The / menu above the composer (Ensemble's commands, the engine's commands and skills), and the effort menu.
        save("composer-slash-menu", width: 820, height: nil) {
            ComposerSlashSnapshot(store: store, session: main, window: window, draft: "/")
        }
        save("composer-slash-filtered", width: 820, height: nil) {
            ComposerSlashSnapshot(store: store, session: main, window: window, draft: "/re")
        }
        if let options = store.options(for: main.info.model) {
            save("composer-effort-menu", width: 820, height: nil) {
                ComposerEffortSnapshot(store: store, session: main, window: window, options: options)
            }
        }

        // A subagent's own transcript, opened from its card.
        store.select(PreviewData.childSessionID)
        save("subagent-session", width: 1440, height: 900) {
            MainView(store: store, window: window, remoteControlOverride: true, zoomOverride: zoom)
        }
        store.select(PreviewData.mainSessionID)

        // The live view hierarchy (real scroll views and text view) in windows that are never shown.
        // Rooms in the window: the Rooms section in the sidebar, then a room open, dark and light.
        let roomSeed = RoomSeed()
        let roomWindow = WindowState()
        roomWindow.showSidebar = true
        roomWindow.showContextPanel = true
        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            roomWindow.route = .session
            save("main-window-rooms-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: roomWindow, rooms: roomSeed.controller, remoteControlOverride: true, zoomOverride: zoom)
            }
            roomWindow.openRoom(roomSeed.team.state.id, rooms: roomSeed.controller)
            save("main-window-room-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: roomWindow, rooms: roomSeed.controller, remoteControlOverride: true, zoomOverride: zoom)
            }
        }
        // A room without the sidebar and its panel (the header leaves room for the window's buttons).
        roomWindow.showSidebar = false
        roomWindow.showContextPanel = false
        save("main-window-room-bare", width: 1440, height: 900) {
            MainView(store: store, window: roomWindow, rooms: roomSeed.controller, remoteControlOverride: true, zoomOverride: zoom)
        }

        // The file viewer in the window's right-hand pane, for a session and in a room.
        let fileWindow = WindowState()
        fileWindow.showSidebar = true
        fileWindow.showContextPanel = true
        fileWindow.openSidePane(.file(path: main.directory + "/Apps/Mac/ContextPanel/ContextBar.swift", line: 14))
        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            var fileTheme = scheme == .dark ? Theme.dark : Theme.light
            fileTheme.scale = zoom
            let content = FileViewerContent.make(SearchSnapshots.sampleFile, language: "swift", theme: fileTheme)
            fileWindow.route = .session
            save("main-window-file-pane-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: fileWindow, rooms: roomSeed.controller, remoteControlOverride: true,
                         zoomOverride: zoom, snapshotFileContent: content)
            }
            if scheme == .dark {
                fileWindow.openRoom(roomSeed.team.state.id, rooms: roomSeed.controller)
                save("main-window-room-file-pane-dark", width: 1440, height: 900, scheme: scheme) {
                    MainView(store: store, window: fileWindow, rooms: roomSeed.controller, remoteControlOverride: true,
                             zoomOverride: zoom, snapshotFileContent: content)
                }
            }
        }

        // The command palette opened through the window's own search center (`searchLayer` in MainView).
        let paletteSearch = SearchCenter()
        paletteSearch.rooms = roomSeed.controller
        paletteSearch.show(.palette)
        save("main-window-palette-dark", width: 1440, height: 900) {
            MainView(store: store, window: WindowState(), rooms: roomSeed.controller, search: paletteSearch,
                     remoteControlOverride: true, zoomOverride: zoom)
        }
        checkSidePane()

        // The new session page in the centre of the window (it replaced the sheet).
        let newSessionWindow = WindowState()
        newSessionWindow.showSidebar = true
        newSessionWindow.showContextPanel = true
        newSessionWindow.beginNewSession()
        for scheme in [ColorScheme.dark, .light] {
            save("main-window-new-session-\(scheme == .dark ? "dark" : "light")", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: newSessionWindow, rooms: roomSeed.controller, remoteControlOverride: true,
                         zoomOverride: zoom)
            }
        }

        // Settings as a page in the window.
        let settingsWindow = WindowState()
        settingsWindow.showSidebar = true
        settingsWindow.showContextPanel = true
        settingsWindow.openSettings()
        save("main-window-settings-dark", width: 1440, height: 900) {
            MainView(store: store, window: settingsWindow, rooms: roomSeed.controller, remoteControlOverride: true,
                     zoomOverride: zoom)
        }

        // The review pane in the window's right-hand pane, for a session and for a room.
        let reviewWindow = WindowState()
        reviewWindow.showSidebar = true
        reviewWindow.showContextPanel = true
        reviewWindow.openSidePane(.review)
        let sessionReview = ReviewSnapshots.sessionModel()
        let roomReview = ReviewSnapshots.roomModel()
        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            reviewWindow.route = .session
            save("main-window-review-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: reviewWindow, rooms: roomSeed.controller, remoteControlOverride: true,
                         zoomOverride: zoom, snapshotReview: sessionReview)
            }
            reviewWindow.openRoom(roomSeed.team.state.id, rooms: roomSeed.controller)
            save("main-window-room-review-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: reviewWindow, rooms: roomSeed.controller, remoteControlOverride: true,
                         zoomOverride: zoom, snapshotReview: roomReview)
            }
        }

        // Every other snapshot file, in the order they have always run. Each entry lists what that file's names start
        // with, which is how `--only` finds it: a new snapshot whose name starts differently needs its name added here.
        let groups: [SnapshotGroup] = [
            SnapshotGroup(["main-window-live"]) { directory, _ in renderLiveWindows(outputDirectory: directory, seededStore: store) },
            SnapshotGroup(["sidebar-attention", "main-window-attention", "menu-bar-icon", "settings-alerts"]) {
                AttentionSnapshots.render(to: $0, zoom: $1)
            },
            SnapshotGroup(["composer-queue", "composer-side-question", "composer-dictation"]) {
                ComposerQueueSnapshots.render(to: $0, zoom: $1)
                return []
            },
            SnapshotGroup(["composer-file-mention", "file-viewer-attach", "file-viewer-missing"]) {
                ComposerMentionSnapshots.render(to: $0, zoom: $1)
            },
            SnapshotGroup(["plan-card", "question-", "iphone-question", "mode-menu-plan"]) {
                PlanQuestionSnapshots.render(to: $0, zoom: $1)
                return []
            },
            SnapshotGroup(["github-", "settings-github"]) { GitHubSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["search-overlay", "command-palette", "shortcut-overlay", "file-viewer", "main-window-file-viewer", "file-link",
                           "transcript-thinking", "transcript-verbose", "conversation-scrolled-to-match"]) {
                SearchSnapshots.render(to: $0, zoom: $1)
            },
            SnapshotGroup(["new-room-sheet", "new-room-cost-lines", "room-", "rooms-sidebar-section"]) { RoomSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["review-"]) { ReviewSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["import-"]) { ImportSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["trust-"]) { TrustSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["setup-"]) { SetupSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["background-popover", "background-context-panel", "plan-ring", "limit-card"]) {
                BackgroundSnapshots.render(to: $0, zoom: $1)
            },
            SnapshotGroup(["rewind-", "worktree-", "usage-popover-show-all"]) { RewindSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["scheduled-window", "scheduled-history", "schedule-editor", "usage-window", "background-scheduled", "usage-full"]) {
                ScheduleSnapshots.render(to: $0, zoom: $1)
            },
            SnapshotGroup(["customizations-"]) { CustomizationsSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["hub-", "split-"]) { HubSplitSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["browser-", "main-window-browser"]) { BrowserSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["terminal-", "main-window-terminal"]) { TerminalSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["settings-alerts-ntfy"]) { PhoneAlertsSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["narrow-"]) { NarrowPaneSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["safety-check", "settings-safety-check"]) { SafetyCheckSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["swarm-"]) { SwarmSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["agent-"]) { AgentToolsSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["model-picker", "model-change-offer"]) { ModelPickerSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["constellation-"]) { ConstellationSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["usage-popover-gemini", "usage-popover-claude", "status-line-plans", "usage-screen-plans", "plan-pace-hint"]) {
                PlanUsageSnapshots.render(to: $0, zoom: $1)
            },
            SnapshotGroup(["relay-"]) { RelaySnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["engine-status", "error-banner", "main-window-error"]) { StatusScreenSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["next-step", "scheduled-templates", "side-tabs", "schedule-monthly", "about", "files-tab", "outline", "search-start",
                           "background-finished", "context-compact", "title-menu"]) {
                ParitySnapshots.render(to: $0, zoom: $1)
            },
            SnapshotGroup(["settings-chat-font", "settings-interface-font", "chat-font-", "main-window-interface"]) {
                FontSnapshots.render(to: $0, zoom: $1)
            },
            SnapshotGroup(["sidebar-linked-sessions"]) { LinkedSessionsSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["task-list-running", "message-pictures", "composer-pictures"]) { TranscriptParitySnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["settings-page"]) { SettingsSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["menu-", "accounts-google-ai", "accounts-form-menus", "accounts-official-apps"]) { MenuSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["model-fit"]) { ModelFitSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["in-window-"]) { InWindowSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["refine-"]) { UIRefinementSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["local-models"]) { LocalModelsSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["task-routing-"]) { TaskRoutingSnapshots.render(to: $0, zoom: $1) },
            SnapshotGroup(["stop-keys"]) { StopKeysCheck.render(to: $0, zoom: $1) },
        ]
        // Files a group wrote under a name its list above does not cover: `--only` would not find them.
        var unlisted: [String] = []
        for group in groups {
            guard let only else {
                let paths = group.render(outputDirectory, zoom)
                unlisted += paths.map { ($0 as NSString).lastPathComponent }.filter { !group.lists($0) }
                written += paths
                continue
            }
            guard group.mayWrite(only) else { continue }
            written += renderFiltered(group, only: only, to: outputDirectory, zoom: zoom, unlisted: &unlisted)
        }

        if only == nil || !unlisted.isEmpty {
            print("Snapshot names check: every file starts with a name its group lists \(unlisted.isEmpty)"
                  + (unlisted.isEmpty ? "" : ", not listed: " + unlisted.joined(separator: ", ")))
        }
        if let only, written.isEmpty {
            print("No snapshot file name starts with \"\(only)\". A new name must be in its group's list in SnapshotRenderer.run.")
        }
        print("Rendered \(written.count) snapshots:")
        for path in written { print(path) }
    }

    /// `--only`: runs one group into a scratch folder and moves the files whose names start with `only` into
    /// `directory`. A snapshot file renders all of its snapshots or none, so this is what keeps the others out.
    private static func renderFiltered(_ group: SnapshotGroup, only: String, to directory: URL, zoom: CGFloat,
                                       unlisted: inout [String]) -> [String] {
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent("ensemble-snapshots-\(UUID().uuidString)", isDirectory: true)
        do {
            try files.createDirectory(at: scratch, withIntermediateDirectories: true)
        } catch {
            print("Could not create \(scratch.path): \(error.localizedDescription)")
            return []
        }
        defer { try? files.removeItem(at: scratch) }
        _ = group.render(scratch, zoom)
        var kept: [String] = []
        for name in ((try? files.contentsOfDirectory(atPath: scratch.path)) ?? []).sorted() {
            if !group.lists(name) { unlisted.append(name) }
            guard name.hasPrefix(only) else { continue }
            let target = directory.appendingPathComponent(name)
            try? files.removeItem(at: target)
            do {
                try files.moveItem(at: scratch.appendingPathComponent(name), to: target)
                kept.append(target.path)
            } catch {
                print("Failed to write \(name)")
            }
        }
        return kept
    }

    /// Live captures: the seeded window, then a started store streaming a real turn through
    /// `PreviewEngine.events()` (mid-stream and after the permission prompt is answered).
    private static func renderLiveWindows(outputDirectory: URL, seededStore: SessionStore) -> [String] {
        var paths: [String] = []
        let live = LiveWindow(store: seededStore)
        if let path = live.capture(to: outputDirectory.appendingPathComponent("main-window-live.png")) { paths.append(path) }
        // The real / menu (scroll view and all) above the real composer.
        if let sessionID = seededStore.selectedSessionID {
            live.window.drafts[sessionID] = "/"
            live.spin(0.5)
            if let path = live.capture(to: outputDirectory.appendingPathComponent("main-window-live-slash.png")) { paths.append(path) }
            live.window.drafts[sessionID] = ""
        }
        live.close()

        let engine = PreviewEngine(delayScale: 0.5)
        let store = SessionStore(engine: engine)
        let streaming = LiveWindow(store: store)
        Task { @MainActor in
            await store.start()
            store.select(PreviewData.mainSessionID)
            await store.loadSession(PreviewData.mainSessionID)
            streaming.window.drafts[PreviewData.mainSessionID] = "Look for TODOs and fix the easy ones"
            streaming.window.sendDraft(store: store)
        }
        streaming.spin(2.2)
        if let path = streaming.capture(to: outputDirectory.appendingPathComponent("main-window-live-streaming.png")) { paths.append(path) }
        if let session = store.session(PreviewData.mainSessionID) {
            if let request = session.pendingPermissions.last {
                Task { @MainActor in await store.reply(to: request, decision: .once) }
            }
            streaming.spin(6)
            if let request = session.pendingPermissions.last {
                Task { @MainActor in await store.reply(to: request, decision: .once) }
                streaming.spin(6)
            }
        }
        if let path = streaming.capture(to: outputDirectory.appendingPathComponent("main-window-live-finished.png")) { paths.append(path) }
        checkComposer(streaming, store: store)
        streaming.close()
        store.stopListening()
        return paths
    }
}

/// The snapshots one file renders, for `--only`.
@MainActor
private struct SnapshotGroup {
    /// What the file names start with. `--only <prefix>` runs the group only when one of these could match.
    let names: [String]
    /// Renders into a folder at a zoom and returns the paths it wrote.
    let render: (URL, CGFloat) -> [String]

    init(_ names: [String], _ render: @escaping (URL, CGFloat) -> [String]) {
        self.names = names
        self.render = render
    }

    func mayWrite(_ prefix: String) -> Bool { names.contains { $0.hasPrefix(prefix) || prefix.hasPrefix($0) } }
    func lists(_ fileName: String) -> Bool { names.contains { fileName.hasPrefix($0) } }
}

/// The context panel and the side panel's tabs (files, changes, browser, terminal) share the window's one side pane. A
/// tab opened later comes in front and the earlier one stays open behind it; closing the tab in front brings the
/// next open tab forward; closing the last tab brings the context panel back only if it was open before.
@MainActor
private func checkSidePane() {
    // Option-Command-I saves the panel's state. `run` gave windows a store kept in memory (`WindowState.panelDefaults`),
    // so the user's saved choice is never touched.
    let window = WindowState()
    window.showContextPanel = true
    let search = SearchCenter()
    search.window = window
    let link = FileLink(path: "/tmp/a.swift", line: 3, column: 2)
    search.openFile(link)
    let fileOpens = window.sidePane == .file(path: "/tmp/a.swift", line: 3) && window.showContextPanel && search.filePreview == link
        && window.paneTabs.tabs == [.file]
    window.toggleReview()
    let reviewInFront = window.reviewOpen && search.filePreview == nil && window.paneTabs.tabs == [.file, .review]
    window.toggleReview()
    let fileComesBack = window.sidePane == .file(path: "/tmp/a.swift", line: 3) && search.filePreview == link
        && window.paneTabs.tabs == [.file]
    search.closeFile()
    let contextBack = window.contextPanelVisible && window.paneTabs.isEmpty
    window.toggleContextPanel()
    search.openFile(link)
    search.closeFile()
    let staysClosed = !window.showContextPanel && window.sidePane == .context && window.paneTabs.isEmpty
    window.openSidePane(.review)
    window.toggleContextPanel()
    let shortcutShowsContext = window.contextPanelVisible && window.paneTabs.contains(.review)
    window.toggleContextPanel()

    // Three tabs in a window of their own: the newest comes in front, closing a tab behind it leaves the front one,
    // closing the front one brings its left neighbour forward with what it showed.
    let tabsWindow = WindowState()
    tabsWindow.showContextPanel = true
    let tabsSearch = SearchCenter()
    tabsSearch.window = tabsWindow
    tabsSearch.openFile(link)
    tabsWindow.openSidePane(.review)
    tabsWindow.openSidePane(.terminal)
    let newestInFront = tabsWindow.sidePane == .terminal && tabsWindow.paneTabs.tabs == [.file, .review, .terminal]
        && tabsWindow.paneTabs.active == .terminal && tabsSearch.filePreview == nil
    tabsWindow.closePaneTab(.review)
    let closingBehindKeepsFront = tabsWindow.sidePane == .terminal && tabsWindow.paneTabs.tabs == [.file, .terminal]
        && tabsWindow.paneTabs.active == .terminal
    tabsWindow.closeSidePane()
    let neighbourComesForward = tabsWindow.sidePane == .file(path: "/tmp/a.swift", line: 3) && tabsWindow.paneTabs.tabs == [.file]
        && tabsWindow.paneTabs.active == .file && tabsSearch.filePreview == link && tabsWindow.showContextPanel
    print("Side pane check: file opens \(fileOpens), changes come in front and the file stays a tab \(reviewInFront), "
          + "closing the changes brings the file back \(fileComesBack), closing the last tab brings the context panel back \(contextBack), "
          + "closed pane stays closed \(staysClosed), Option-Command-I shows the context panel and keeps the tabs \(shortcutShowsContext), "
          + "a third tab comes in front \(newestInFront), closing a tab behind keeps the front one \(closingBehindKeepsFront), "
          + "closing the front tab brings its neighbour forward \(neighbourComesForward)")
}

/// Types into the real composer text view and presses Return, then checks the message reached the session.
@MainActor
private func checkComposer(_ live: LiveWindow, store: SessionStore) {
    guard let session = store.selected, let textView = live.composerTextView() else {
        print("Composer check: text view not found")
        return
    }
    textView.window?.makeFirstResponder(textView)
    textView.insertText("Second message", replacementRange: NSRange(location: NSNotFound, length: 0))
    live.spin(0.2)
    let draftUpdated = live.window.draft(for: session.id) == "Second message"
    textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    live.spin(0.4)
    let sent = session.items.contains { if case .user(_, "Second message", _) = $0 { true } else { false } }
    let cleared = live.window.draft(for: session.id).isEmpty && textView.string.isEmpty
    Task { @MainActor in await store.stop() }
    live.spin(0.4)
    let stopped = !session.isWorking
    print("Composer check: draft follows typing \(draftUpdated), Return sends \(sent), field clears \(cleared), stop ends the turn \(stopped)")
}

/// `MainView` hosted in a window that is never ordered on screen, drawn with `cacheDisplay`.
@MainActor
private final class LiveWindow {
    let window = WindowState()
    private let hosting: NSHostingView<AnyView>
    private let offscreen: NSWindow

    init(store: SessionStore) {
        let root = MainView(store: store, window: window, remoteControlOverride: true, zoomOverride: SnapshotRenderer.requestedZoom)
            .ensembleTheme()
            .environment(\.colorScheme, .dark)
            .environment(SnapshotRenderer.power)
        hosting = NSHostingView(rootView: AnyView(root))
        let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        offscreen = NSWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView, .resizable],
                             backing: .buffered, defer: false)
        offscreen.isReleasedWhenClosed = false
        offscreen.titlebarAppearsTransparent = true
        offscreen.appearance = NSAppearance(named: .darkAqua)
        offscreen.contentView = hosting
        hosting.frame = frame
        spin(1.0)
    }

    /// Runs the main run loop so SwiftUI updates and main-actor tasks proceed.
    func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func capture(to url: URL) -> String? {
        hosting.layoutSubtreeIfNeeded()
        spin(0.4)
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        do {
            try data.write(to: url)
            return url.path
        } catch {
            return nil
        }
    }

    func close() { offscreen.close() }

    func composerTextView() -> NSTextView? {
        func find(_ view: NSView) -> NSTextView? {
            if let textView = view as? NSTextView, textView.isEditable { return textView }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return find(hosting)
    }
}

/// Fixed-size background for a snapshot.
private struct SnapshotCanvas<Content: View>: View {
    let width: CGFloat
    let height: CGFloat?
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        content
            .frame(width: width, height: height, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: height == nil)
            .background(theme.background)
    }
}

/// The composer with the mode menu drawn open, like the real popover.
private struct ComposerMenuSnapshot: View {
    let store: SessionStore
    let session: SessionModel
    let window: WindowState
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 16) {
                menuCard { ModeMenuContent(current: session.permissionMode) { _ in } }
                    .padding(.leading, 40)
                Spacer()
                menuCard {
                    ModelMenuContent(models: store.models, current: session.info.model) { _ in }
                }
                .padding(.trailing, 10)
            }
            ComposerView(store: store, session: session, window: window, snapshotDraft: "Run the tests and fix anything that fails")
            StatusLine(store: store, session: session, window: window)
        }
        .padding(24)
    }

    private func menuCard<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(theme.border))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }
}

/// The Accounts section's column as the Settings page draws it (`SettingsPage.content`), without the section list.
private struct SettingsAccountsColumn: View {
    let store: SessionStore
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionTitle(section: .accounts)
            AccountsSettingsView(store: store)
                .padding(.horizontal, theme.z(SettingsPage.contentInset - 20))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.background)
    }
}

/// The transcript pieces added for the Claude Code look, each in its main states.
private struct PolishSnapshot: View {
    let main: SessionModel

    var body: some View {
        let steps = main.items.filter { item in
            if case .tool(let tool) = item { return !TodoParser.isTodoTool(tool.name) }
            return false
        }
        var running = steps
        running.append(.tool(ToolCallInfo(id: "w_test", name: "bash", title: "swift test --filter RemoteProtocolTests",
                                          inputJSON: #"{"command": "swift test --filter RemoteProtocolTests"}"#, status: .running)))
        let turn: [TranscriptItem] = [.user(id: "w_u", text: "Check the remote protocol", date: Date())] + running
        return VStack(alignment: .leading, spacing: 18) {
            ActivityGroupView(items: steps)
            ActivityGroupView(items: running, expanded: true)
            MarkdownView(Self.visualMessage)
            WidgetBlockView(source: Self.widget, collapsed: true)
            WidgetBlockView(source: Self.widget, pending: true)
            TaskListCard(items: TodoParser.latest(in: main.items) ?? [])
            WorkingRow(items: turn, since: Date().addingTimeInterval(-69), waitingForPermission: false, expanded: true)
            WorkingRow(items: turn, since: Date().addingTimeInterval(-975), waitingForPermission: true)
        }
    }

    static let widget = """
    <div style="display:flex;gap:8px;align-items:flex-end;height:120px">
      <div style="flex:1;height:40%;background:var(--accent)"></div>
      <div style="flex:1;height:75%;background:var(--blue)"></div>
      <div style="flex:1;height:55%;background:var(--teal)"></div>
    </div>
    """

    static let visualMessage = """
    Here is the context use per category:

    ```widget
    \(widget)
    ```

    And the icon as an SVG:

    ```svg
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 96" width="240" height="96">
      <rect x="4" y="4" width="88" height="88" rx="20" fill="#8B7CF6"/>
      <circle cx="30" cy="34" r="7" fill="#fff"/><circle cx="66" cy="30" r="5" fill="#fff"/>
      <circle cx="48" cy="64" r="9" fill="#fff"/>
      <path d="M30 34 L66 30 L48 64 Z" fill="none" stroke="#fff" stroke-width="2" opacity="0.7"/>
      <text x="108" y="58" font-family="-apple-system, sans-serif" font-size="26" fill="#A0A0A0">Ensemble</text>
    </svg>
    ```
    """
}

/// Your messages with their action bar drawn as if hovered.
private struct MessageActionsSnapshot: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            UserBubble(id: "m1", text: "Run the tests and fix anything that fails", date: Date().addingTimeInterval(-300), alwaysShowActions: true)
                .environment(\.transcriptActions, TranscriptActions(historySupported: true))
            UserBubble(id: "m2", text: "Now update the README", date: Date().addingTimeInterval(-20), alwaysShowActions: true)
                .environment(\.transcriptActions, TranscriptActions(historySupported: true, workingAgentName: "Claude Opus 5.5"))
            UserBubble(id: "m3", text: "Engine without fork and rewind", date: Date().addingTimeInterval(-7200), alwaysShowActions: true)
                .environment(\.transcriptActions, TranscriptActions(historySupported: false))
        }
    }
}

/// The composer with a / draft; the command menu draws in the space above it.
private struct ComposerSlashSnapshot: View {
    let store: SessionStore
    let session: SessionModel
    let window: WindowState
    let draft: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 360)
            ComposerView(store: store, session: session, window: window, snapshotDraft: draft)
            StatusLine(store: store, session: session, window: window)
        }
        .padding(24)
    }
}

/// The effort menu drawn open above its chip.
private struct ComposerEffortSnapshot: View {
    let store: SessionStore
    let session: SessionModel
    let window: WindowState
    let options: ModelOptions
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            EffortMenuContent(levels: options.effortLevels, current: session.effort ?? options.defaultEffort) { _ in }
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(theme.border))
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                .padding(.trailing, 90)
            ComposerView(store: store, session: session, window: window, snapshotDraft: "Make the tests faster")
            StatusLine(store: store, session: session, window: window)
        }
        .padding(24)
    }
}

/// Session > Stop's keys, with real key events sent to windows that are never shown. A menu bar holding only
/// Session > Stop, on the key the app gives it (`StopKeys`), stands in for the app's menu bar, which a snapshot run does
/// not have; the message box's own Escape stops through the session store, which holds the session's queue.
@MainActor
private enum StopKeysCheck {
    static func render(to directory: URL, zoom: CGFloat) -> [String] {
        var paths: [String] = []
        let list = ShortcutOverlayPanel(search: SearchCenter())
            .padding(24)
            .frame(width: (ShortcutOverlayPanel.width + 48) * zoom, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.dark.background)
            .ensembleTheme()
            .environment(\.colorScheme, .dark)
            .environment(\.isSnapshot, true)
            .environment(\.zoom, zoom)
        let renderer = ImageRenderer(content: list)
        renderer.scale = 2
        let url = directory.appendingPathComponent("stop-keys-shortcut-list.png")
        if let image = renderer.cgImage,
           let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            if CGImageDestinationFinalize(destination) { paths.append(url.path) }
        }
        check()
        return paths
    }

    private static func check() {
        let menu = StopMenuProbe()
        let previousMenu = NSApp.mainMenu
        defer { NSApp.mainMenu = previousMenu }
        menu.install(key: StopKeys.menuKey, modifiers: StopKeys.menuModifiers)

        // The message box: its menu closes on Escape and the agent keeps working; Return with the menu open closes it
        // and sends nothing, the next Return sends; with no menu open Escape stops the agent. The model has no effort
        // levels, so the effort menu opens with no popover window, which a window that is never shown cannot hold.
        guard let box = ComposerHost(model: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b")) else {
            print("Stop keys check: no sample session")
            return
        }
        box.focusMessageBox()
        box.window.requestedMenu = .effort
        box.spin(0.3)
        box.key(53, "\u{1B}")
        let menuEscapeKeepsWorking = !box.stopped && menu.stops == 0
        box.typeText("Hello")
        box.window.requestedMenu = .effort
        box.spin(0.3)
        box.key(36, "\r")
        let returnClosesMenu = box.draft == "Hello" && box.queued == 0
        box.key(36, "\r")
        let nextReturnSends = box.draft.isEmpty && box.queued == 1
        box.key(53, "\u{1B}")
        let escapeStops = box.stopped && menu.stops == 0
        box.close()

        // A popover window with the keyboard: its own Escape closes it. Without a monitor of its own, the old bare
        // Escape on Session > Stop took the key before it (the control).
        let behind = ComposerHost()
        behind?.focusMessageBox()
        let popover = PopoverProbe()
        popover.key(53, "\u{1B}")
        let popoverCloses = popover.view.cancels == 1 && menu.stops == 0 && behind?.stopped == false
        popover.close()
        menu.install(key: .escape, modifiers: [])
        let oldPopover = PopoverProbe()
        oldPopover.key(53, "\u{1B}")
        let oldShortcutTookIt = oldPopover.view.cancels == 0 && menu.stops == 1
        oldPopover.close()
        menu.stops = 0
        menu.install(key: StopKeys.menuKey, modifiers: StopKeys.menuModifiers)
        behind?.close()

        // Other fields in the window with the message box: the sidebar's search, and a rename field whose own Escape
        // (`onExitCommand`) cancels it.
        let fields = FieldsProbe()
        let fieldsHost = ComposerHost(above: AnyView(FieldsProbeView(probe: fields)))
        var searchKeepsWorking = false, renameCancels = false
        if let fieldsHost, case let textFields = fieldsHost.textFields(), textFields.count == 2 {
            fieldsHost.offscreen.makeFirstResponder(textFields[0])
            fieldsHost.spin(0.2)
            fieldsHost.key(53, "\u{1B}")
            searchKeepsWorking = !fieldsHost.stopped && menu.stops == 0
            fieldsHost.offscreen.makeFirstResponder(textFields[1])
            fieldsHost.spin(0.2)
            fieldsHost.key(53, "\u{1B}")
            renameCancels = fields.exits == 1 && !fieldsHost.stopped && menu.stops == 0
        }
        fieldsHost?.close()

        // A page in the window: Escape goes back, and nothing stops.
        var pageClosed = 0
        let page = KeyHost(size: CGSize(width: 520, height: 300)) {
            InWindowPage(title: "Sample page", onClose: { pageClosed += 1 }) { Text("Page") }
        }
        page.key(53, "\u{1B}")
        let pageGoesBack = pageClosed == 1 && menu.stops == 0
        page.close()

        // Command-period is Session > Stop's own key, wherever the keyboard is.
        let commandPeriod = ComposerHost()
        commandPeriod?.focusMessageBox()
        commandPeriod?.key(47, ".", modifiers: .command)
        let commandPeriodStops = menu.stops == 1 && commandPeriod?.stopped == false
        commandPeriod?.close()

        // Nothing in the window has the keyboard (a click on the transcript): Escape stops the selected session.
        let nothing = ComposerHost()
        nothing?.offscreen.makeFirstResponder(nil)
        nothing?.spin(0.2)
        nothing?.key(53, "\u{1B}")
        let nothingStops = nothing?.stopped == true
        nothing?.close()

        // A Cancel button in the window with Escape as its key (the dev server question in the browser pane) still
        // gets Escape first, as it did before Stop moved.
        let cancel = FieldsProbe()
        let withCancel = ComposerHost(above: AnyView(Button("Cancel") { cancel.exits += 1 }.keyboardShortcut(.cancelAction)))
        withCancel?.offscreen.makeFirstResponder(nil)
        withCancel?.spin(0.2)
        withCancel?.key(53, "\u{1B}")
        let cancelButtonFirst = cancel.exits == 1 && withCancel?.stopped == false
        withCancel?.close()

        // The side question panel (`/btw`) closes on Escape, from the message box and from its own field.
        var sideClosesFromBox = false, sideClosesFromField = false
        if let side = ComposerHost() {
            side.store.openSideQuestion(for: side.session.id)
            side.spin(0.4)
            side.focusMessageBox()
            side.key(53, "\u{1B}")
            sideClosesFromBox = side.store.sideQuestions[side.session.id] == nil && !side.stopped
            side.store.openSideQuestion(for: side.session.id)
            side.spin(0.4)
            if let field = side.textFields().first {
                side.offscreen.makeFirstResponder(field)
                side.spin(0.2)
                side.key(53, "\u{1B}")
                sideClosesFromField = side.store.sideQuestions[side.session.id] == nil && !side.stopped
            }
            side.close()
        }

        // A popover's or a rename's Escape monitor leaves Escape to an input method that is composing text, and takes
        // it again once the text is committed.
        var monitorEscapes = 0
        let typing = KeyHost(size: CGSize(width: 320, height: 80)) {
            TextField("", text: .constant(""))
                .background(EscapeKeyMonitor(isActive: true, onEscape: { monitorEscapes += 1 }))
        }
        var inputMethodKeepsEscape = false
        if let field = typing.textFields().first {
            typing.offscreen.makeFirstResponder(field)
            typing.spin(0.2)
            let editor = typing.offscreen.firstResponder as? NSTextView
            editor?.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
            typing.key(53, "\u{1B}")
            let leftAlone = monitorEscapes == 0
            editor?.unmarkText()
            typing.key(53, "\u{1B}")
            inputMethodKeepsEscape = leftAlone && editor != nil && monitorEscapes == 1
        }
        typing.close()

        print("Stop keys check: Escape in the message box stops a working agent \(escapeStops), "
              + "Escape with a popover window key closes it and does not stop \(popoverCloses), "
              + "the old bare-Escape shortcut took that key before the popover \(oldShortcutTookIt), "
              + "Escape in the sidebar search does not stop \(searchKeepsWorking), "
              + "Escape in a rename field cancels it and does not stop \(renameCancels), "
              + "Escape on a page goes back and does not stop \(pageGoesBack), "
              + "Escape closes a message box menu and does not stop \(menuEscapeKeepsWorking), "
              + "Return with a message box menu open closes it and does not send \(returnClosesMenu), the next Return sends \(nextReturnSends), "
              + "Command-period stops \(commandPeriodStops), Escape with nothing holding the keyboard stops \(nothingStops), "
              + "a Cancel button with the Escape key still gets it first \(cancelButtonFirst), "
              + "Escape closes the side question from the message box \(sideClosesFromBox) and from its own field \(sideClosesFromField), "
              + "a key monitor leaves Escape to input-method text \(inputMethodKeepsEscape)")
    }

    static func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    static func send(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [], to window: NSWindow) {
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                        isARepeat: false, keyCode: code) {
            NSApp.sendEvent(event)
        }
        spin(0.3)
    }

    /// Session > Stop alone in a menu bar, counting its presses.
    @MainActor
    final class StopMenuProbe: NSObject {
        var stops = 0

        @objc func stop(_ sender: Any?) { stops += 1 }

        func install(key: KeyEquivalent, modifiers: EventModifiers) {
            var flags: NSEvent.ModifierFlags = []
            if modifiers.contains(.command) { flags.insert(.command) }
            if modifiers.contains(.option) { flags.insert(.option) }
            if modifiers.contains(.control) { flags.insert(.control) }
            if modifiers.contains(.shift) { flags.insert(.shift) }
            let item = NSMenuItem(title: "Stop", action: #selector(stop(_:)), keyEquivalent: String(key.character))
            item.keyEquivalentModifierMask = flags
            item.target = self
            let session = NSMenu(title: "Session")
            session.addItem(item)
            let sessionItem = NSMenuItem(title: "Session", action: nil, keyEquivalent: "")
            sessionItem.submenu = session
            let bar = KeyWindowMenuBar(title: "Main")
            bar.addItem(sessionItem)
            NSApp.mainMenu = bar
        }
    }

    /// The stand-in menu bar. A window that is never shown is never the key window, so after the menu bar AppKit drops
    /// a key pressed in it. This bar hands the key on the way AppKit hands it to the key window: the window's own key
    /// equivalents first, then the menu bar's, then the window's first responder.
    final class KeyWindowMenuBar: NSMenu {
        /// The key last handed on, so a key the menu bar is asked about twice is still pressed once.
        private var handedOn: TimeInterval?

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.type == .keyDown, event.window != nil else { return super.performKeyEquivalent(with: event) }
            if handedOn == event.timestamp { return true }
            handedOn = event.timestamp
            nonisolated(unsafe) let pressed = event
            let taken = MainActor.assumeIsolated { pressed.window?.performKeyEquivalent(with: pressed) ?? false }
            if taken || super.performKeyEquivalent(with: event) { return true }
            MainActor.assumeIsolated { pressed.window?.sendEvent(pressed) }
            return true
        }
    }

    /// A view in a window that is never shown.
    @MainActor
    final class KeyHost {
        let offscreen: NSWindow
        let hosting: NSView

        init<V: View>(size: CGSize, @ViewBuilder _ view: () -> V) {
            let root = view()
                .frame(width: size.width, height: size.height, alignment: .bottom)
                .background(Theme.dark.background)
                .ensembleTheme()
                .environment(\.colorScheme, .dark)
                .environment(SnapshotRenderer.power)
            let hosting = NSHostingView(rootView: root)
            hosting.sizingOptions = []
            let frame = NSRect(origin: .zero, size: size)
            offscreen = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            offscreen.isReleasedWhenClosed = false
            offscreen.contentView = hosting
            hosting.frame = frame
            self.hosting = hosting
            StopKeysCheck.spin(0.5)
        }

        func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) {
            StopKeysCheck.send(code, characters, modifiers: modifiers, to: offscreen)
        }

        func spin(_ seconds: TimeInterval) { StopKeysCheck.spin(seconds) }

        /// The views leave the window before it closes, so their key monitors go with them (`OffscreenKeyHost.close`).
        func close() {
            offscreen.contentView = nil
            spin(0.1)
            offscreen.close()
            spin(0.1)
        }

        func textFields() -> [NSTextField] {
            func find(_ view: NSView) -> [NSTextField] {
                var found: [NSTextField] = []
                if let field = view as? NSTextField, field.isEditable { found.append(field) }
                for child in view.subviews { found += find(child) }
                return found
            }
            return find(hosting).sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        }
    }

    /// The real message box over a working session, under whatever `above` draws.
    @MainActor
    final class ComposerHost {
        let store: SessionStore
        let session: SessionModel
        let window = WindowState()
        private let host: KeyHost

        var offscreen: NSWindow { host.offscreen }

        init?(model: ModelRef? = nil, above: AnyView? = nil) {
            var seed = PreviewData.seed()
            seed.activities[PreviewData.mainSessionID] = .working
            seed.permissions.removeAll { $0.sessionID == PreviewData.mainSessionID }
            if let model, let index = seed.sessions.firstIndex(where: { $0.id == PreviewData.mainSessionID }) {
                seed.sessions[index].model = model
            }
            let store = SessionStore(engine: PreviewEngine(seed: seed, delayScale: 0))
            store.seed(seed)
            store.select(PreviewData.mainSessionID)
            guard let session = store.session(PreviewData.mainSessionID) else { return nil }
            self.store = store
            self.session = session
            window.route = .session
            let state = window
            host = KeyHost(size: CGSize(width: 820, height: 360)) {
                VStack(spacing: 12) {
                    if let above { above }
                    ComposerView(store: store, session: session, window: state)
                }
                .padding(24)
            }
        }

        /// Escape's stop ran: it holds the session's queue.
        var stopped: Bool { store.isQueueHeld(session.id) }
        var draft: String { window.draft(for: session.id) }
        var queued: Int { store.queue(for: session.id).count }
        func textView() -> NSTextView? {
            func find(_ view: NSView) -> NSTextView? {
                if let textView = view as? ComposerNSTextView { return textView }
                for child in view.subviews { if let found = find(child) { return found } }
                return nil
            }
            return find(host.hosting)
        }

        func focusMessageBox() {
            if let textView = textView() { offscreen.makeFirstResponder(textView) }
            spin(0.2)
        }

        func typeText(_ text: String) {
            textView()?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            spin(0.2)
        }

        func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) {
            host.key(code, characters, modifiers: modifiers)
        }

        func textFields() -> [NSTextField] { host.textFields() }
        func spin(_ seconds: TimeInterval) { host.spin(seconds) }
        func close() { host.close() }
    }

    /// A panel whose class name marks it as a popover, holding a view that has the keyboard and closes on Escape the
    /// way macOS hands it the key (`cancelOperation`).
    @MainActor
    final class PopoverProbe {
        let view = CancelProbeView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        private let panel: StopKeysPopoverWindow

        init() {
            panel = StopKeysPopoverWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.contentView = view
            panel.makeFirstResponder(view)
            StopKeysCheck.spin(0.2)
        }

        func key(_ code: UInt16, _ characters: String) { StopKeysCheck.send(code, characters, to: panel) }

        func close() {
            panel.contentView = nil
            panel.close()
            StopKeysCheck.spin(0.1)
        }
    }

    final class StopKeysPopoverWindow: NSPanel {}

    final class CancelProbeView: NSView {
        var cancels = 0
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
        override func cancelOperation(_ sender: Any?) { cancels += 1 }
    }

    /// Counts Escapes that reach the rename field.
    @MainActor
    @Observable
    final class FieldsProbe {
        var search = ""
        var rename = "Old title"
        var exits = 0
    }

    /// The sidebar's search field and a rename field, side by side.
    struct FieldsProbeView: View {
        @Bindable var probe: FieldsProbe

        var body: some View {
            HStack(spacing: 12) {
                InputField("Search sessions", text: $probe.search, icon: "magnifyingglass", height: 28)
                    .frame(width: 240)
                TextField("", text: $probe.rename)
                    .textFieldStyle(.plain)
                    .onExitCommand { probe.exits += 1 }
                    .frame(width: 240)
            }
        }
    }
}
