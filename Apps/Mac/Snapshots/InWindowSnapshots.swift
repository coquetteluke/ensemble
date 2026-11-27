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
        }

        checkKeys()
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

    // MARK: Checks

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

    func close() {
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
