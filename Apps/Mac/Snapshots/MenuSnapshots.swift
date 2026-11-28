import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots of the app's own menus (the popovers that replaced stock macOS menus), dark and light, with sample data,
/// and checks of what a snapshot cannot show: secondary clicks reach a row's menu while plain clicks still reach the
/// row, the arrow keys move through a menu, and the keyboard goes back where it was when a menu closes. Call from
/// the `--render-snapshots` flow: `MenuSnapshots.render(to: outputDirectory, zoom: zoom)`.
@MainActor
enum MenuSnapshots {
    @discardableResult
    static func render(to directory: URL, zoom: CGFloat = 1) -> [String] {
        _ = NSApplication.shared
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            print("Could not create \(directory.path): \(error.localizedDescription)")
            return []
        }
        var written: [String] = []
        let suffix = zoom == 1 ? "" : "-\(Int((zoom * 100).rounded()))"

        func save<V: View>(_ name: String, width: CGFloat, scheme: ColorScheme, @ViewBuilder _ view: () -> V) {
            let content = MenuSnapshotCanvas(width: width * zoom) { view() }
                .ensembleTheme()
                .environment(\.colorScheme, scheme)
                .environment(\.isSnapshot, true)
                .environment(\.zoom, zoom)
                .environment(SnapshotRenderer.power)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            renderer.proposedSize = ProposedViewSize(width: width * zoom, height: nil)
            guard let image = renderer.cgImage else {
                print("Failed to render \(name)")
                return
            }
            let url = directory.appendingPathComponent(name + ".png")
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(destination, image, nil)
            if CGImageDestinationFinalize(destination) { written.append(url.path) }
        }

        let accounts = sampleAccounts()
        let official = officialSamples()
        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            // A sidebar row's menu: a plain session, and one that is pinned, unread and already in the split on an
            // engine that cannot fork.
            save("menu-sidebar-row-\(tone)\(suffix)", width: 560, scheme: scheme) {
                HStack(alignment: .top, spacing: 24) {
                    MenuSnapshotCard {
                        SessionRowMenuContent(state: SessionMenuState(), holder: .session("ses_menu_plain"),
                                              power: SnapshotRenderer.power) { _ in }
                    }
                    MenuSnapshotCard {
                        SessionRowMenuContent(state: SessionMenuState(pinned: true, unread: true, completed: false, archived: false,
                                                                      canFork: false, canOpenBeside: true, shownInSplit: true),
                                              holder: .session("ses_menu_marked"), power: SnapshotRenderer.power) { _ in }
                    }
                }
                .padding(24)
            }
            // Delete asks in the same popover; Rename turns the row into a field (here between two plain rows).
            save("menu-sidebar-delete-rename-\(tone)\(suffix)", width: 560, scheme: scheme) {
                HStack(alignment: .top, spacing: 24) {
                    MenuSnapshotCard {
                        SessionDeleteConfirmation(title: "Fix the flaky relay test", onCancel: {}, onDelete: {})
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        SidebarNavRow(symbol: "clock", title: "Scheduled") {}
                        SessionRenameRow(title: "Fix the flaky relay test", onCommit: { _, _ in }, onCancel: {})
                        SidebarNavRow(symbol: "chart.bar", title: "Usage") {}
                    }
                    .frame(width: 240)
                }
                .padding(24)
            }
            // Sidebar: Group and sort (with a manual folder order to clear, and the arrow keys on "State"), and a
            // folder header's menu at the top of the list.
            save("menu-sidebar-sort-\(tone)\(suffix)", width: 520, scheme: scheme) {
                HStack(alignment: .top, spacing: 24) {
                    MenuSnapshotCard {
                        AppMenuList(sections: GroupAndSortMenu.sections(grouping: .constant(SidebarGrouping.project.rawValue),
                                                                        sort: .constant(SidebarSort.recent.rawValue),
                                                                        hasManualFolderOrder: true, onClearFolderOrder: {}),
                                    width: 230, highlighted: "group." + SidebarGrouping.state.rawValue) { _ in }
                    }
                    MenuSnapshotCard {
                        AppMenuList(sections: [AppMenuSection(id: "move", items: [
                            AppMenuItem(id: "up", title: "Move up", symbol: "arrow.up", enabled: false) {},
                            AppMenuItem(id: "down", title: "Move down", symbol: "arrow.down") {},
                        ])], width: 180) { _ in }
                    }
                }
                .padding(24)
            }
            // The side pane's "+" with two panes left to open, and the composer's More with everything moved into it.
            save("menu-pane-and-more-\(tone)\(suffix)", width: 620, scheme: scheme) {
                HStack(alignment: .top, spacing: 24) {
                    MenuSnapshotCard {
                        AppMenuList(sections: SidePaneTabStrip.addSections(closed: [.file, .browser, .terminal]) { _ in },
                                    width: 190) { _ in }
                    }
                    MenuSnapshotCard {
                        AppMenuList(sections: ComposerMoreMenu.sections(
                            items: ComposerMoreItems(effort: true, fast: true, workInCopy: true, attach: true, keepAwake: true),
                            effortLevels: [.low, .medium, .high], effort: .medium, fastMode: true,
                            workInCopy: false, workInCopyBlocked: "This folder is not a Git repository",
                            keepAwake: true, lidLock: false, actions: ComposerMoreActions()), width: 320) { _ in }
                    }
                }
                .padding(24)
            }
            // Settings > Accounts: the Google AI row in each state it can be in.
            save("accounts-google-ai-\(tone)\(suffix)", width: 720, scheme: scheme) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(geminiStates.enumerated()), id: \.offset) { _, sample in
                        AntigravityAccountRow(model: accounts, install: sample.install, state: sample.state, loading: false)
                    }
                }
                .padding(24)
            }
            // Settings > Accounts, "Official apps": signed in (Sign out for Claude, Switch account for agy, which has no
            // sign-out), signed out (Sign in), commands running, commands that failed, and the sign-out question.
            save("accounts-official-apps-\(tone)\(suffix)", width: 720, scheme: scheme) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(official.enumerated()), id: \.offset) { _, sample in
                        MenuSnapshotCaption(text: sample.caption)
                        ClaudeAccountRow(model: sample.model)
                        AntigravityAccountRow(model: sample.model, install: sample.model.antigravity, state: sample.model.geminiState,
                                              loading: false)
                    }
                    MenuSnapshotCaption(text: "Sign out question")
                    MenuSnapshotCard {
                        QuestionCard(question: AppQuestion(title: ClaudeAccountRow.signOutQuestionTitle, message: ClaudeAccountRow.signOutMessage,
                                                           confirmTitle: "Sign out", destructive: true),
                                     width: 300, onCancel: {}, onConfirm: {}) {
                            CommandLineBox(command: "claude auth logout")
                        }
                    }
                }
                .padding(24)
            }
            // A sign-in form with a list of values, a field with suggested values, and a sign-in row with other ways
            // to sign in; under them the two menus those controls open.
            save("accounts-form-menus-\(tone)\(suffix)", width: 720, scheme: scheme) {
                VStack(alignment: .leading, spacing: 16) {
                    BrowserSignInRow(model: accounts, integration: accounts.integrations[0])
                    AccountCard {
                        AccountHeader(title: "Google Vertex AI", subtitle: "Google Cloud credentials (gcloud)", status: .off("Not connected"))
                        AccountFormFields(fields: sampleFields, values: .constant(["location": "europe-west4"]))
                    }
                    HStack(alignment: .top, spacing: 24) {
                        MenuSnapshotCard {
                            AppMenuList(sections: AccountChoices.sections(sampleFields[0].options, selection: .constant("europe-west4")),
                                        width: 320) { _ in }
                        }
                        MenuSnapshotCard {
                            AppMenuList(sections: [AppMenuSection(id: "methods", title: "Other ways to sign in", items: [
                                AppMenuItem(id: "device", title: "Sign in with a device code") {},
                                AppMenuItem(id: "enterprise", title: "GitHub Enterprise") {},
                            ])], width: 260) { _ in }
                        }
                    }
                }
                .padding(24)
            }
            // Customizations: the folder menu and a file's Open in, with editors and with none installed.
            save("menu-customizations-\(tone)\(suffix)", width: 880, scheme: scheme) {
                HStack(alignment: .top, spacing: 24) {
                    MenuSnapshotCard {
                        AppMenuList(sections: CustomizationsView.folderSections(
                            recent: ["/Users/me/Projects/ensemble", "/Users/me/Projects/relay", "/Users/me/Documents/notes"],
                            current: "/Users/me/Projects/ensemble", choose: { _ in }, browse: {}), width: 340) { _ in }
                    }
                    MenuSnapshotCard {
                        AppMenuList(sections: CustomizationFileActions.openInSections(editors: [
                            (title: "Xcode", open: {}), (title: "Visual Studio Code", open: {}), (title: "Zed", open: {}),
                        ]), width: 220) { _ in }
                    }
                    MenuSnapshotCard {
                        AppMenuList(sections: CustomizationFileActions.openInSections(editors: []), width: 220) { _ in }
                    }
                }
                .padding(24)
            }
        }

        checkSecondaryClicks()
        checkScrolledRow()
        checkMenuKeys()
        checkOneMenuAtATime()
        checkKeyboardReturn()

        print("Rendered \(written.count) menu snapshots:")
        for path in written { print(path) }
        return written
    }

    // MARK: Sample data

    private static let geminiStates: [(install: AntigravityInstall, state: AntigravityAccountState)] = {
        let installed = AntigravityInstall(path: "/opt/homebrew/bin/agy", version: "1.4.2")
        return [
            (installed, AntigravityAccountState(installed: true, engineRunning: true, signedIn: true, modelCount: 5)),
            (installed, AntigravityAccountState(installed: true, engineRunning: true, signedIn: false, modelCount: 5)),
            (installed, AntigravityAccountState(installed: true, engineRunning: false, modelCount: 0)),
            (installed, AntigravityAccountState(installed: true, engineRunning: true, problem: "The agent did not start.", modelCount: 0)),
            (AntigravityInstall(), AntigravityAccountState(installed: false, engineRunning: false, modelCount: 0)),
        ]
    }()

    /// The official apps' rows signed in, signed out, with their commands running, and after a failed command.
    private static func officialSampleModel(signedIn: Bool, runs: [OfficialApp: OfficialAppRun] = [:]) -> AccountsModel {
        let claude = ClaudeAuthState(installed: true, version: "2.1.319", loggedIn: signedIn,
                                     authMethod: signedIn ? "claude.ai" : nil, subscriptionType: signedIn ? "max" : nil)
        let model = AccountsModel(integrations: [], claudeState: claude, claudeLimits: nil,
                                  antigravity: AntigravityInstall(path: "/opt/homebrew/bin/agy", version: "1.5.10"))
        model.geminiOverride = AntigravityAccountState(installed: true, engineRunning: true, signedIn: signedIn, modelCount: 5)
        model.officialRuns = runs
        return model
    }

    private static func officialSamples() -> [(caption: String, model: AccountsModel)] {
        let page = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")
        return [
            ("Signed in", officialSampleModel(signedIn: true)),
            ("Signed out", officialSampleModel(signedIn: false)),
            ("Signing out of Claude, and signing in to Google AI with the page the command printed",
             officialSampleModel(signedIn: true, runs: [.claude: OfficialAppRun(running: .signOut),
                                                        .antigravity: OfficialAppRun(running: .signIn, signInPage: page)])),
            ("Commands that failed",
             officialSampleModel(signedIn: false, runs: [
                .claude: OfficialAppRun(note: AccountNote(text: "claude auth login --claudeai failed (exit code 1): Login timed out", isError: true)),
                .antigravity: OfficialAppRun(note: AccountNote(text: "Sign-in cancelled", isError: false)),
             ])),
        ]
    }

    private static let sampleFields: [OpenCodeIntegration.FormField] = [
        OpenCodeIntegration.FormField(key: "location", kind: .string, title: "Location",
                                      summary: "Where your Vertex AI requests run.", defaultValue: "us-central1",
                                      options: [
                                          .init("us-central1", label: "us-central1", summary: "Iowa"),
                                          .init("europe-west4", label: "europe-west4", summary: "Netherlands"),
                                          .init("asia-northeast1", label: "asia-northeast1", summary: "Tokyo"),
                                      ]),
        OpenCodeIntegration.FormField(key: "project", kind: .string, title: "Project", placeholder: "my-project",
                                      options: [.init("sample-project", label: "sample-project")],
                                      allowsCustom: true),
    ]

    private static func sampleAccounts() -> AccountsModel {
        let copilot = OpenCodeIntegration(id: "github-copilot", name: "GitHub Copilot", methods: [
            .init(kind: .oauth, methodID: "browser", label: "Sign in with GitHub"),
            .init(kind: .oauth, methodID: "device", label: "Sign in with a device code"),
            .init(kind: .oauth, methodID: "enterprise", label: "GitHub Enterprise"),
        ], connections: [])
        return AccountsModel(integrations: [copilot], claudeState: nil, claudeLimits: nil, antigravity: nil)
    }

    // MARK: Checks

    /// A secondary click on a row reaches its menu and a plain click is never taken. Rows that must stay quiet do:
    /// under the search overlay (menus suspended), and where an AppKit view of its own lies on the row.
    private static func checkSecondaryClicks() {
        let probe = ClickProbe()
        let size = CGSize(width: 320, height: 120)
        let hosting = NSHostingView(rootView: ClickProbeView(probe: probe).ensembleTheme())
        hosting.sizingOptions = []
        let frame = NSRect(origin: .zero, size: size)
        // No title bar, so the rows start at the very top of the window.
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = frame
        spin(0.5)
        defer { window.close() }

        // Window coordinates start at the bottom left: three 40 point rows from the top.
        let menuRow = NSPoint(x: 100, y: size.height - 20)
        let suspendedRow = NSPoint(x: 100, y: size.height - 60)
        let fieldRow = NSPoint(x: 100, y: size.height - 100)
        let center = SecondaryClickCenter.shared

        let rightTaken = event(.rightMouseDown, at: menuRow, in: window).map(center.handle) ?? false
        let rightReaches = rightTaken && probe.menus == 1 && abs(probe.lastPoint.x - 100) < 1 && abs(probe.lastPoint.y - 20) < 1

        let controlTaken = event(.leftMouseDown, at: menuRow, in: window, modifiers: .control).map(center.handle) ?? false
        let controlCounts = controlTaken && probe.menus == 2

        // A plain click is not taken, and the catcher is never what the window finds under the pointer.
        let plainTaken = event(.leftMouseDown, at: menuRow, in: window).map(center.handle) ?? true
        let plainNotTaken = !plainTaken && probe.menus == 2 && !(hosting.hitTest(menuRow) is SecondaryClickCatcher.CatcherView)

        let suspendedTaken = event(.rightMouseDown, at: suspendedRow, in: window).map(center.handle) ?? true
        let suspendedQuiet = !suspendedTaken && probe.suspendedMenus == 0

        let fieldTaken = event(.rightMouseDown, at: fieldRow, in: window).map(center.handle) ?? true
        let fieldKeepsItsMenu = !fieldTaken && probe.fieldMenus == 0
        // Beside the field, the same row's menu still opens.
        let besideField = NSPoint(x: 300, y: size.height - 100)
        let besideTaken = event(.rightMouseDown, at: besideField, in: window).map(center.handle) ?? false
        let rowBesideField = besideTaken && probe.fieldMenus == 1

        print("Menu click check: secondary click reaches the row's menu \(rightReaches), Control-click counts \(controlCounts), "
              + "a plain click is not taken \(plainNotTaken), a row under the search overlay stays quiet \(suspendedQuiet), "
              + "a text field in a row keeps its own menu \(fieldKeepsItsMenu), the row beside the field still has its menu \(rowBesideField)")
    }

    /// A row scrolled half out of sight, as in the sidebar: a secondary click on the part that shows opens its menu,
    /// one on the part the scroll view cut off (under the header above the list) opens nothing.
    private static func checkScrolledRow() {
        let probe = ClickProbe()
        let size = CGSize(width: 320, height: 200)
        let hosting = NSHostingView(rootView: ScrolledRowsProbeView(probe: probe).ensembleTheme())
        hosting.sizingOptions = []
        let frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = frame
        spin(0.5)
        defer { window.close() }

        // The list is scrolled to its end: row 6 shows only its lower half, right under the 40 point header.
        let center = SecondaryClickCenter.shared
        let cutOff = NSPoint(x: 100, y: size.height - 30)
        let cutOffTaken = event(.rightMouseDown, at: cutOff, in: window).map(center.handle) ?? true
        let cutOffQuiet = !cutOffTaken && probe.rows.isEmpty
        let shown = NSPoint(x: 100, y: size.height - 50)
        let shownTaken = event(.rightMouseDown, at: shown, in: window).map(center.handle) ?? false
        let shownOpens = shownTaken && probe.rows == [6]
        print("Menu scroll check: a row's part the scroll view cut off opens nothing \(cutOffQuiet), "
              + "its part that shows opens its own menu \(shownOpens) (rows opened: \(probe.rows))")
    }

    /// Down, Up and Return in an open app menu: the highlight skips greyed-out rows, wraps, a switch stays open and
    /// any other row closes the menu before it acts.
    private static func checkMenuKeys() {
        var log: [String] = []
        var closes = 0
        let dismiss = MenuDismiss.counting { closes += 1 }
        let sections = [
            AppMenuSection(id: "a", items: [
                AppMenuItem(id: "one", title: "One") { log.append("one") },
                AppMenuItem(id: "off", title: "Greyed out", enabled: false) { log.append("off") },
                AppMenuItem(id: "switch", title: "Switch", mark: .toggle(false)) { log.append("switch") },
            ]),
            AppMenuSection(id: "b", items: [AppMenuItem(id: "last", title: "Last") { log.append("last") }]),
        ]
        let keys = AppMenuKeys()
        let down: Character = "\u{F701}", up: Character = "\u{F700}"

        // Taken, so it never reaches the message box behind the menu; the menu closes and nothing is picked.
        let returnWithoutHighlight = keys.handle("\r", sections: sections, dismiss: dismiss) && log.isEmpty && closes == 1
        closes = 0
        _ = keys.handle(down, sections: sections, dismiss: dismiss)
        let first = keys.highlighted == "one"
        _ = keys.handle(down, sections: sections, dismiss: dismiss)
        let skipsGreyedOut = keys.highlighted == "switch"
        _ = keys.handle("\r", sections: sections, dismiss: dismiss)
        let switchStaysOpen = log == ["switch"] && closes == 0
        _ = keys.handle(down, sections: sections, dismiss: dismiss)
        _ = keys.handle(down, sections: sections, dismiss: dismiss)
        let wraps = keys.highlighted == "one"
        _ = keys.handle(up, sections: sections, dismiss: dismiss)
        let upWraps = keys.highlighted == "last"
        _ = keys.handle("\r", sections: sections, dismiss: dismiss)
        let rowCloses = log == ["switch", "last"] && closes == 1
        let lettersPass = !keys.handle("x", sections: sections, dismiss: dismiss)

        print("Menu keys check: Return with no row picked closes the menu and is not typed \(returnWithoutHighlight), Down starts at the top \(first), "
              + "greyed-out rows are skipped \(skipsGreyedOut), a switch stays open \(switchStaysOpen), Down wraps \(wraps), "
              + "Up wraps \(upWraps), a row closes the menu then acts \(rowCloses), letters pass on \(lettersPass)")
    }

    /// Opening a second menu closes the first, the same menu opening again is left alone, and the first menu's late
    /// "closed" does not make the second one forgotten.
    private static func checkOneMenuAtATime() {
        let menus = OpenMenu()
        var closedFirst = 0, closedSecond = 0
        let first = UUID(), second = UUID()
        menus.opened(first) { closedFirst += 1 }
        menus.opened(first) { closedFirst += 1 }
        let sameMenuStays = closedFirst == 0
        menus.opened(second) { closedSecond += 1 }
        let secondClosesFirst = closedFirst == 1 && closedSecond == 0
        menus.closed(first)
        menus.opened(first) { closedFirst += 1 }
        let lateCloseIgnored = closedSecond == 1
        menus.closed(first)
        menus.opened(second) { closedSecond += 1 }
        let closedMenuIsForgotten = closedFirst == 1
        print("Menu open check: the same menu opening again stays \(sameMenuStays), a second menu closes the first \(secondClosesFirst), "
              + "a late close is ignored \(lateCloseIgnored), a closed menu is not closed again \(closedMenuIsForgotten)")
    }

    /// Closing a menu by Escape or by a row gives the keyboard back to the field that had it; a click outside the
    /// menu leaves the keyboard where the click put it.
    private static func checkKeyboardReturn() {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 120)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let first = NSTextField(frame: NSRect(x: 10, y: 70, width: 200, height: 24))
        let second = NSTextField(frame: NSRect(x: 10, y: 20, width: 200, height: 24))
        window.contentView?.addSubview(first)
        window.contentView?.addSubview(second)
        defer { window.close() }

        func owner() -> NSResponder? { MenuFocusKeeper.owner(of: window.firstResponder) }

        let keeper = MenuFocusKeeper()
        window.makeFirstResponder(first)
        let typingInField = owner() === first
        keeper.remember(in: window)
        window.makeFirstResponder(second)
        keeper.returnsOnClose = true
        keeper.closed()
        spin(0.5)
        let escapeReturns = owner() === first

        keeper.remember(in: window)
        window.makeFirstResponder(second)
        keeper.closed()
        spin(0.5)
        let clickOutsideStays = owner() === second

        print("Menu keyboard check: the field holds the keyboard \(typingInField), closing by Escape or a row hands it back \(escapeReturns), "
              + "a click outside leaves it where the click put it \(clickOutsideStays)")
    }

    private static func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private static func event(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow,
                              modifiers: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }
}

/// What the click check counts.
@MainActor
@Observable
private final class ClickProbe {
    var menus = 0
    var suspendedMenus = 0
    var fieldMenus = 0
    var lastPoint = CGPoint.zero
    /// Rows of the scrolled list whose menu opened, in order.
    var rows: [Int] = []
}

/// A 40 point header over a list of ten 40 point rows and a 20 point end, scrolled to the end: the list shows the
/// lower half of row 6 at its top, the upper half lies under the header.
private struct ScrolledRowsProbeView: View {
    let probe: ClickProbe

    var body: some View {
        VStack(spacing: 0) {
            Text("Sessions")
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 40)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<10, id: \.self) { index in
                        Text("Row \(index)")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 40)
                            .onSecondaryClick { _ in probe.rows.append(index) }
                    }
                    Color.clear.frame(height: 20)
                }
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: 160)
        }
        .frame(width: 320, height: 200)
        .ignoresSafeArea()
    }
}

/// Three 40 point rows with a menu each: a button, a row whose menus are suspended, and a row with an AppKit text
/// field over its left 280 points.
private struct ClickProbeView: View {
    let probe: ClickProbe

    var body: some View {
        VStack(spacing: 0) {
            Button {} label: {
                Text("Row")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(height: 40)
            .onSecondaryClick { point in
                probe.menus += 1
                probe.lastPoint = point
            }
            Text("Under the search overlay")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(height: 40)
                .onSecondaryClick { _ in probe.suspendedMenus += 1 }
                .environment(\.rowMenusSuspended, true)
            HStack(spacing: 0) {
                ProbeTextField()
                    .frame(width: 280)
                Spacer(minLength: 0)
            }
            .frame(height: 40)
            .onSecondaryClick { _ in probe.fieldMenus += 1 }
        }
        .frame(width: 320, height: 120)
        .ignoresSafeArea()
    }
}

/// A real AppKit text field, as a row has while it is renamed.
private struct ProbeTextField: NSViewRepresentable {
    func makeNSView(context: Context) -> NSTextField { NSTextField(string: "Title") }
    func updateNSView(_ view: NSTextField, context: Context) {}
}

/// A menu's rows on a card with the popover's corners, border and shadow. The card is flattened before the shadow
/// is drawn, so the shadow falls around the card and not around every row inside it.
private struct MenuSnapshotCard<Content: View>: View {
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

/// What the rows under it show, in a snapshot with several states.
private struct MenuSnapshotCaption: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text)
            .font(theme.font(size: 11, weight: .semibold))
            .foregroundStyle(theme.textTertiary)
            .padding(.top, theme.z(6))
    }
}

/// Background for a menu snapshot; as tall as its content.
private struct MenuSnapshotCanvas<Content: View>: View {
    let width: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        content
            .frame(width: width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .background(theme.background)
    }
}
