import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots of what replaced system alerts, confirmation dialogs and sheets: the questions asked in popovers and in
/// the window, dark and light, with sample data, plus checks of what a picture cannot show (Return answers, Escape
/// cancels and goes no further). Called from `SnapshotRenderer.run`.
@MainActor
enum InWindowSnapshots {
    @discardableResult
    static func render(to directory: URL, zoom: CGFloat = 1) -> [String] {
        _ = NSApplication.shared
        var written: [String] = []
        let suffix = zoom == 1 ? "" : "-\(Int((zoom * 100).rounded()))"

        /// A single view grows with the zoom; a whole window (1440 wide) keeps its size and zooms its content.
        func save<V: View>(_ name: String, width baseWidth: CGFloat, height baseHeight: CGFloat? = nil, scheme: ColorScheme,
                           @ViewBuilder _ view: () -> V) {
            let isWindow = baseWidth == 1440
            let width = isWindow ? baseWidth : baseWidth * zoom
            let height = isWindow ? baseHeight : baseHeight.map { $0 * zoom }
            let content = InWindowSnapshotCanvas(width: width, height: height) { view() }
                .ensembleTheme()
                .environment(\.colorScheme, scheme)
                .environment(\.isSnapshot, true)
                .environment(\.zoom, zoom)
                .environment(SnapshotRenderer.power)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            renderer.proposedSize = ProposedViewSize(width: width, height: height)
            guard let image = renderer.cgImage else {
                print("Failed to render \(name)")
                return
            }
            let url = directory.appendingPathComponent(name + ".png")
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(destination, image, nil)
            if CGImageDestinationFinalize(destination) { written.append(url.path) }
        }

        let store = SessionStore(engine: PreviewEngine())
        store.seed(PreviewData.seed())

        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            // The questions that replaced confirmation dialogs and alerts, each as its popover draws it.
            save("in-window-questions-\(tone)\(suffix)", width: 1080, scheme: scheme) {
                QuestionSheet(store: store)
            }
            // Create pull request asks in place of its form.
            save("in-window-github-form-question-\(tone)\(suffix)", width: 560, scheme: scheme) {
                PullRequestFormSheet(controller: formAskingController())
            }
            // "Trust this folder?" as a card under the title row, in place of the system alert.
            store.pendingFolderTrust = PendingFolderTrust(folder: store.selected?.directory ?? NSHomeDirectory(),
                                                          modelName: "Claude Opus 5.5", onlyThisFolder: false,
                                                          retry: .startLike(sessionID: PreviewData.mainSessionID,
                                                                            model: ModelRef(providerID: "anthropic", id: "claude-opus-5-5")))
            let window = sampleWindow()
            save("in-window-trust-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: window, remoteControlOverride: true, zoomOverride: zoom)
            }
            store.pendingFolderTrust = nil

            // The screens that replaced sheets, in the centre of the window under their own title row.
            let rooms = RoomSeed().controller
            save("in-window-page-new-room-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: sampleWindow(), rooms: rooms, remoteControlOverride: true, zoomOverride: zoom,
                         snapshotPage: .newRoom)
            }
            save("in-window-page-add-agents-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: sampleWindow(), rooms: rooms, remoteControlOverride: true, zoomOverride: zoom,
                         snapshotPage: .promoteToRoom(sessionID: PreviewData.mainSessionID))
            }
            ClaudeImportCenter.shared.model = ClaudeImportModel(engine: nil, permissionMode: .auto, scan: ImportSnapshots.sampleScan())
            let hiddenSidebar = sampleWindow()
            hiddenSidebar.showSidebar = false
            save("in-window-page-import-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: hiddenSidebar, rooms: rooms, remoteControlOverride: true, zoomOverride: zoom,
                         snapshotPage: .importClaude)
            }
            ClaudeImportCenter.shared.model = nil
            // New task opens the editor in place of the Scheduled list.
            save("in-window-schedule-editor-\(tone)\(suffix)", width: 1000, height: 760, scheme: scheme) {
                ScheduledEditorPage(store: store)
            }
            // Waiting for you on a page that draws its own title row: the strip sits under the room's row, its Allow once
            // and Reject clear of the window's buttons.
            let roomWindow = sampleWindow()
            if let first = rooms.rooms.first { roomWindow.openRoom(first.id, rooms: rooms) }
            save("in-window-attention-room-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: roomWindow, rooms: rooms, remoteControlOverride: true, zoomOverride: zoom,
                         snapshotShowsAttention: true)
            }
            // The app's own menus that replaced the last stock context menus and menus.
            save("in-window-menus-\(tone)\(suffix)", width: 1240, scheme: scheme) {
                MenuSheet(room: rooms.rooms.first)
            }
            // Window > Pair iPhone: Settings > Remote with the pairing code shown on the page.
            if let path = capturePairingSettings(store: store, zoom: zoom, scheme: scheme,
                                                 to: directory.appendingPathComponent("in-window-pairing-\(tone)\(suffix).png")) {
                written.append(path)
            }
        }

        checkKeys()
        checkPages()
        print("Rendered \(written.count) in-window snapshots:")
        for path in written { print(path) }
        return written
    }

    static func sampleWindow() -> WindowState {
        let window = WindowState()
        window.showSidebar = true
        window.showContextPanel = true
        return window
    }

    /// The Create pull request form at its question: push the branch, then open the pull request.
    static func formAskingController() -> GitHubPullRequestController {
        let controller = GitHubSnapshots.formController(error: nil)
        let request = GitHubPullRequestRequest(remote: GitHubSnapshots.remote, base: "main", head: GitHubSnapshots.branch, headRemote: nil,
                                               title: "Name the app in the README and check it in CI", body: "", draft: false)
        controller.confirmation = GitHubConfirmation(action: .createPullRequest(push: pushPlan, request: request))
        return controller
    }

    static let pushPlan = GitHubPushPlan(root: "/Projects/widgets", remoteName: "origin", branch: GitHubSnapshots.branch,
                                         remote: GitHubSnapshots.remote, commits: 2)

    /// The Settings page on Remote, opened the way Window > Pair iPhone opens it (`RemotePairingRequest`), drawn in a
    /// window that is never shown so the settings form draws as in the app. The tab is kept in a fixed defaults suite.
    private static func capturePairingSettings(store: SessionStore, zoom: CGFloat, scheme: ColorScheme, to url: URL) -> String? {
        let defaults = UserDefaults(suiteName: "ensemble-in-window-snapshots") ?? .standard
        defaults.set(SettingsSection.remote.rawValue, forKey: CustomizationsFocus.tabKey)
        RemotePairingRequest.shared.pending = true
        defer { RemotePairingRequest.shared.pending = false }
        let remote = RemoteControlController.snapshot(relayStatus: .connected)
        let page = SettingsPage(store: store, remote: remote, onClose: {}).defaultAppStorage(defaults)
        let size = CGSize(width: 1100 * zoom, height: 980 * zoom)
        let root = page
            .frame(width: size.width, height: size.height)
            .ensembleTheme()
            .environment(\.zoom, zoom)
            .environment(\.isSnapshot, true)
            .environment(SnapshotRenderer.power)
            .preferredColorScheme(scheme)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        window.close()
        guard let image = rep.cgImage,
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? url.path : nil
    }

    // MARK: Checks

    /// Which screen the centre shows, and that going elsewhere closes it unless it is busy.
    private static func checkPages() {
        let importFirst = CenterPage.open(importing: true, newRoom: true, promoting: "ses") == .importClaude
        let newRoomNext = CenterPage.open(importing: false, newRoom: true, promoting: "ses") == .newRoom
        let promoteLast = CenterPage.open(importing: false, newRoom: false, promoting: "ses") == .promoteToRoom(sessionID: "ses")
        let noneShut = CenterPage.open(importing: false, newRoom: false, promoting: nil) == nil
        let pages = CenterPages(promotingSessionID: "ses")
        pages.promoting = true
        pages.closeIdle(rooms: nil)
        let busyStays = pages.promotingSessionID == "ses"
        pages.promoting = false
        pages.closeIdle(rooms: nil)
        let idleCloses = pages.promotingSessionID == nil
        let rooms = RoomSeed().controller
        rooms.showNewRoom = true
        CenterPages().closeIdle(rooms: rooms)
        let newRoomCloses = !rooms.showNewRoom
        print("In-window pages check: an import comes first \(importFirst), then New room \(newRoomNext), then Add agents \(promoteLast), "
              + "nothing open shows the page \(noneShut), a room being made stays \(busyStays), an idle screen closes \(idleCloses), "
              + "New room closes \(newRoomCloses)")
    }

    /// Return answers a window question and Escape cancels it; Escape on a page goes back. Neither Escape reaches
    /// the window behind (a button there with the Escape shortcut stands in for Session > Stop).
    private static func checkKeys() {
        let probe = KeyProbe()
        let banner = OffscreenKeyHost(size: CGSize(width: 520, height: 220)) {
            KeyProbeView(probe: probe) {
                WindowQuestionBanner(question: AppQuestion(title: "Trust this folder?", message: "Sample", confirmTitle: "Trust and start",
                                                           onConfirm: { probe.confirmed += 1 }, onCancel: { probe.cancelled += 1 }))
            }
        }
        banner.key(36, "\r")
        let returnConfirms = probe.confirmed == 1 && probe.cancelled == 0
        banner.close()

        let second = OffscreenKeyHost(size: CGSize(width: 520, height: 220)) {
            KeyProbeView(probe: probe) {
                WindowQuestionBanner(question: AppQuestion(title: "Trust this folder?", message: "Sample", confirmTitle: "Trust and start",
                                                           onConfirm: { probe.confirmed += 1 }, onCancel: { probe.cancelled += 1 }))
            }
        }
        second.key(53, "\u{1B}")
        let escapeCancels = probe.cancelled == 1 && probe.confirmed == 1
        let escapeStops = probe.behind == 0
        second.close()

        let page = OffscreenKeyHost(size: CGSize(width: 520, height: 300)) {
            KeyProbeView(probe: probe) {
                InWindowPage(title: "Sample page", onClose: { probe.pageClosed += 1 }) { Text("Page") }
            }
        }
        page.key(53, "\u{1B}")
        let pageCloses = probe.pageClosed == 1
        let pageStops = probe.behind == 0
        page.close()

        print("In-window keys check: Return answers a window question \(returnConfirms), Escape cancels it \(escapeCancels), "
              + "the question's Escape goes no further \(escapeStops), Escape goes back from a page \(pageCloses), "
              + "the page's Escape goes no further \(pageStops)")
    }
}

/// Menus as their popovers draw them: a sidebar room's menu and its Delete question, the pull request's "..." menu,
/// and the transcript view menu.
private struct MenuSheet: View {
    let room: RoomState?
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: theme.z(24)) {
            if let room {
                caption("Sidebar room, secondary click") {
                    AppMenuList(sections: RoomRowMenu.sections(room, power: SnapshotRenderer.power, onDelete: {}), width: 240,
                                highlighted: "reveal") { _ in }
                }
                caption("Delete room") {
                    QuestionCard(question: RoomRowMenu.deleteQuestion(room), width: 260, onCancel: {}, onConfirm: {})
                }
            }
            caption("Pull request, \u{2026}") {
                let pr = GitHubSnapshots.pr(.open, checks: [.pass, .fail])
                AppMenuList(sections: PullRequestMenu.sections(controller: .preview(state: .pullRequest(pr)), pr: pr, openURL: openURL),
                            width: 290) { _ in }
            }
            caption("Transcript view") {
                AppMenuList(sections: TranscriptViewModeMenu.sections(current: .normal) { _ in }, width: 260) { _ in }
            }
        }
        .padding(theme.z(24))
    }

    private func caption<Content: View>(_ text: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: theme.z(8)) {
            Text(text)
                .font(theme.font(size: 11.5, weight: .medium))
                .foregroundStyle(theme.textTertiary)
            InWindowSnapshotCard { content() }
        }
    }
}

/// The Scheduled page with New task open: the window's header row, then the editor in place of the list.
private struct ScheduledEditorPage: View {
    let store: SessionStore
    @State private var window: WindowState = {
        let window = InWindowSnapshots.sampleWindow()
        window.route = .scheduled
        return window
    }()

    var body: some View {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let samples = ScheduleSamples.contents(now: now)
        let scheduler = TaskScheduler(storage: InMemoryScheduleStorage(samples), now: { now })
        let request = ScheduleEditorRequest(task: ScheduledTask(name: "Morning triage", prompt: "Read new issues and label them",
                                                                directory: store.selected?.directory ?? NSHomeDirectory(),
                                                                model: store.defaultModel, permissionMode: .ask), isNew: true)
        VStack(spacing: 0) {
            CenterHeader(store: store, window: window)
            ScheduledView(store: store, window: window, scheduler: scheduler, now: now, initialEditor: request)
        }
    }
}

/// What the key check counts.
@MainActor
@Observable
private final class KeyProbe {
    var confirmed = 0
    var cancelled = 0
    var pageClosed = 0
    /// Escape reached the window behind the question.
    var behind = 0
}

/// The view under test over a hidden button with the Escape shortcut, which counts any Escape that gets past it.
private struct KeyProbeView<Content: View>: View {
    let probe: KeyProbe
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .top) {
            Button("Behind") { probe.behind += 1 }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// A view in a window that is never shown, for keys.
@MainActor
private final class OffscreenKeyHost {
    private let window: NSWindow

    init<V: View>(size: CGSize, @ViewBuilder _ view: () -> V) {
        let hosting = NSHostingView(rootView: view().ensembleTheme().environment(\.colorScheme, .dark))
        hosting.sizingOptions = []
        let frame = NSRect(origin: .zero, size: size)
        window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = frame
        spin(0.5)
    }

    func key(_ code: UInt16, _ characters: String) {
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, characters: characters,
                                        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
            NSApp.sendEvent(event)
        }
        spin(0.4)
    }

    /// Takes the view out of the window before closing it, so its views go away and remove their key monitors. AppKit
    /// calls local key monitors in no fixed order, so a monitor left behind by a closed window can take a later check's
    /// Escape in the same run, some runs and not others.
    func close() {
        window.contentView = nil
        spin(0.1)
        window.close()
        spin(0.1)
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

/// Every question that replaced a confirmation dialog or an alert, on cards with the popover's look.
private struct QuestionSheet: View {
    let store: SessionStore
    @Environment(\.theme) private var theme

    var body: some View {
        let columns = [GridItem(.fixed(theme.z(320)), spacing: theme.z(20), alignment: .top),
                       GridItem(.fixed(theme.z(320)), spacing: theme.z(20), alignment: .top),
                       GridItem(.fixed(theme.z(340)), spacing: theme.z(20), alignment: .top)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: theme.z(24)) {
            ForEach(Array(Self.questions(store: store).enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: theme.z(8)) {
                    Text(item.caption)
                        .font(theme.font(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textTertiary)
                    InWindowSnapshotCard {
                        QuestionCard(question: item.question, width: item.width, onCancel: {}, onConfirm: {}) {
                            if item.showsRule { PowerSetupPrompt.rule(for: item.question, user: "sam") }
                        }
                    }
                }
            }
        }
        .padding(theme.z(24))
    }

    struct Item {
        let caption: String
        let question: AppQuestion
        var width: CGFloat = 280
        var showsRule = false
    }

    static func questions(store: SessionStore) -> [Item] {
        let folder = "/Users/sam/Projects/widgets"
        let record = SessionWorktreeRecord(id: "9f31c2aa", sessionID: "ses_sample", home: folder,
                                           path: folder + "/.ensemble/worktrees/session-9f31c2aa",
                                           sessionDirectory: folder + "/.ensemble/worktrees/session-9f31c2aa",
                                           branch: "ensemble/session-9f31c2aa", baseBranch: "main", created: Date(), lastUsed: Date())
        let changed = SessionWorktreeStatus(record: record, exists: true, branch: "feature/tokenizer",
                                            changedFiles: ["Sources/Widgets/Lexer.swift", "Sources/Widgets/Parser.swift", "notes.md"],
                                            sizeBytes: 48_300_000)
        let clean = SessionWorktreeStatus(record: record, exists: true, branch: "feature/tokenizer", changedFiles: [], sizeBytes: 48_300_000)
        let task = ScheduledTask(name: "Morning triage", prompt: "Triage new issues", directory: folder,
                                 model: ModelRef(providerID: "anthropic", id: "claude-opus-5-5"), permissionMode: .ask)
        let merge = GitHubConfirmation(action: .merge(number: 42, method: .squash, remote: GitHubSnapshots.remote, base: "main"))
        let power = SnapshotRenderer.power
        return [
            Item(caption: "Scheduled, Delete", question: ScheduleTaskCard.deleteQuestion(task) {}),
            Item(caption: "Branch chip, a copy with uncommitted changes",
                 question: WorktreeStatusControls.switchQuestion(.init(branch: "main", changes: ["README.md", "Sources/App.swift"]),
                                                                 sessionID: "ses_sample", store: store), width: 320),
            Item(caption: "Settings, Power, Run setup", question: PowerSetupPrompt.question(power, user: "sam"), width: 340, showsRule: true),
            Item(caption: "Settings, Worktrees, Remove", question: WorktreesSettingsSection.removeQuestion(clean, store: store), width: 320),
            Item(caption: "Remove, with uncommitted changes", question: WorktreesSettingsSection.removeQuestion(changed, store: store), width: 320),
            Item(caption: "Settings, Worktrees, Remove unused",
                 question: AppQuestion(title: WorktreesSettingsSection.unusedTitle([clean, changed]),
                                       message: WorktreesSettingsSection.unusedMessage([clean, changed]),
                                       confirmTitle: "Remove unused", destructive: true), width: 300),
            Item(caption: "Pull request bar, Push",
                 question: PullRequestBar.question(GitHubConfirmation(action: .push(InWindowSnapshots.pushPlan)), controller: .preview(state: .loading)),
                 width: 340),
            Item(caption: "Pull request menu, Merge when ready",
                 question: PullRequestBar.question(merge, controller: .preview(state: .loading)), width: 340),
            Item(caption: "Lid lock setup, a user name sudo cannot take", question: PowerSetupPrompt.question(power, user: "sam smith"),
                 width: 340),
        ]
    }
}

/// A popover's content on a card with the popover's corners, border and shadow.
struct InWindowSnapshotCard<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous).strokeBorder(theme.border))
            .compositingGroup()
            .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.14), radius: theme.z(14), y: theme.z(6))
    }
}

/// Background for an in-window snapshot; as tall as its content unless a height is given.
private struct InWindowSnapshotCanvas<Content: View>: View {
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
