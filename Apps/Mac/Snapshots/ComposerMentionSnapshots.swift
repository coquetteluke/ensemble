import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots for the message box work: the `@` file menu above the composer (with files, and while it searches) and
/// the file viewer's bar with "Attach to message", in dark and light at the requested zoom. Then a check of the real composer in a window that
/// is never shown: Command-Up and Command-Down through the sent messages, picking a file from the `@` menu, Escape,
/// and attaching from the Files pane. Called from `SnapshotRenderer.run`.
@MainActor
enum ComposerMentionSnapshots {
    @discardableResult
    static func render(to directory: URL, zoom: CGFloat) -> [String] {
        var seed = PreviewData.seed()
        seed.activities[PreviewData.mainSessionID] = .idle
        let store = SessionStore(engine: PreviewEngine(seed: seed, delayScale: 0))
        store.seed(seed)
        store.select(PreviewData.mainSessionID)
        let window = WindowState()
        guard let session = store.session(PreviewData.mainSessionID) else { return [] }
        let root = session.directory
        let files = ["Apps/Mac/Composer/ComposerView.swift", "Apps/Mac/Composer/ComposerMenus.swift",
                     "Apps/Mac/Composer/ComposerTextView.swift", "Apps/Mac/Snapshots/ComposerQueueSnapshots.swift",
                     "Packages/EnsembleKit/Tests/EnsembleKitTests/ComposerQueueTests.swift", "docs/composer-notes.md"]
            .map { FileTreeEntry(path: root + "/" + $0, name: ($0 as NSString).lastPathComponent, isDirectory: false) }
        let link = FileLink(path: root + "/Apps/Mac/Composer/ComposerView.swift", line: 4)

        var written: [String] = []
        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            written += save("composer-file-mention-\(tone)", to: directory, width: 820, height: nil, zoom: zoom, scheme: scheme) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 250 * zoom)
                    ComposerView(store: store, session: session, window: window, snapshotDraft: "Add a retry to @compo",
                                 snapshotMentionFiles: files)
                    StatusLine(store: store, session: session, window: window)
                }
                .padding(24)
            }
            // The moment before the first answer, in a folder where nothing found earlier matches.
            written += save("composer-file-mention-searching-\(tone)", to: directory, width: 820, height: nil, zoom: zoom,
                            scheme: scheme) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 80 * zoom)
                    ComposerView(store: store, session: session, window: window, snapshotDraft: "Add a retry to @uploadqueue",
                                 snapshotMentionFiles: [])
                    StatusLine(store: store, session: session, window: window)
                }
                .padding(24)
            }
            var theme: Theme = scheme == .dark ? .dark : .light
            theme.scale = zoom
            let content = FileViewerContent.make(sampleFile, language: "swift", theme: theme)
            written += save("file-viewer-attach-\(tone)", to: directory, width: FileViewerPane.width, height: 240, zoom: zoom,
                            scheme: scheme) {
                FileViewerPane(link: link, base: root, onClose: {}, topInset: 0, content: content, onAttach: { _ in })
            }
            // A file that is gone cannot be attached: its bar has no "Attach to message".
            written += save("file-viewer-missing-\(tone)", to: directory, width: FileViewerPane.width, height: 240, zoom: zoom,
                            scheme: scheme) {
                FileViewerPane(link: link, base: root, onClose: {}, topInset: 0,
                               content: FileViewerContent(kind: .unreadable("This file could not be opened.")), onAttach: { _ in })
            }
        }
        written += checkLiveComposer(directory: directory)
        print("Rendered \(written.count) message box snapshots:")
        for path in written { print(path) }
        return written
    }

    private static let sampleFile = """
    import SwiftUI
    import EnsembleKit

    /// Message box: text, attachments, attach button, permission-mode menu, model chip, dictation, send or stop.
    struct ComposerView: View {
        let store: SessionStore
        let session: SessionModel
    }
    """

    // MARK: Live check

    /// The real composer, with a session whose folder is a small made-up project in the temporary folder. Prints one
    /// line with the results and returns the picture it took of the real `@` menu.
    private static func checkLiveComposer(directory: URL) -> [String] {
        var written: [String] = []
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-mention-check-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let names = ["Upload.swift", "UploadQueue.swift", "notes.md"]
        do {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("Sources"), withIntermediateDirectories: true)
            for name in names {
                try Data("x".utf8).write(to: folder.appendingPathComponent("Sources").appendingPathComponent(name))
            }
        } catch {
            print("Message box check: could not make the sample folder")
            return []
        }
        // The folder as the file list spells it (the temporary folder is reached through a link).
        let root = folder.resolvingSymlinksInPath().path

        var seed = PreviewData.seed()
        seed.activities[PreviewData.mainSessionID] = .idle
        seed.permissions.removeAll { $0.sessionID == PreviewData.mainSessionID }
        if let index = seed.sessions.firstIndex(where: { $0.id == PreviewData.mainSessionID }) {
            seed.sessions[index].directory = root
        }
        seed.transcripts[PreviewData.mainSessionID] = [
            .user(id: "check-0", text: "/compact", date: Date(timeIntervalSince1970: 0)),
            .notice(id: "check-0a", text: "Compacted the conversation"),
            .user(id: "check-1", text: "First message", date: Date(timeIntervalSince1970: 1)),
            .agentText(id: "check-2", text: "Done.", agentID: nil, streaming: false),
            .user(id: "check-3", text: "Second message", date: Date(timeIntervalSince1970: 2)),
            .agentText(id: "check-4", text: "Done.", agentID: nil, streaming: false),
        ]
        let store = SessionStore(engine: PreviewEngine(seed: seed, delayScale: TestScale.longTurn))
        store.seed(seed)
        store.select(PreviewData.mainSessionID)
        let window = WindowState()
        window.route = .session
        guard let session = store.session(PreviewData.mainSessionID) else { return [] }
        let size = CGSize(width: 820, height: 300)
        let rootView = ComposerView(store: store, session: session, window: window)
            .padding(24)
            .frame(width: size.width, height: size.height, alignment: .bottom)
            .background(Theme.dark.background)
            .ensembleTheme()
            .environment(\.colorScheme, .dark)
            .environment(SnapshotRenderer.power)
        let hosting = NSHostingView(rootView: rootView)
        let offscreen = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                                 backing: .buffered, defer: false)
        offscreen.isReleasedWhenClosed = false
        offscreen.appearance = NSAppearance(named: .darkAqua)
        offscreen.contentView = hosting
        func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        spin(0.5)
        defer { offscreen.close() }
        guard let textView = findTextView(in: hosting) else {
            print("Message box check: text view not found")
            return []
        }
        offscreen.makeFirstResponder(textView)
        func draft() -> String { window.draft(for: session.id) }
        func press(_ selector: Selector) {
            textView.doCommand(by: selector)
            spin(0.2)
        }
        func type(_ text: String) {
            textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            spin(0.2)
        }
        let up = #selector(NSResponder.moveToBeginningOfDocument(_:))
        let down = #selector(NSResponder.moveToEndOfDocument(_:))

        // Command-Up and Command-Down.
        press(up)
        let last = draft() == "Second message" && textView.string == "Second message"
        press(up)
        let before = draft() == "First message"
        // The oldest message is a bare command, so the command menu opens on it. The keys still walk on from there.
        press(up)
        press(up)
        let oldestStays = draft() == "/compact"
        press(down)
        let pastCommand = draft() == "First message"
        press(down)
        let forward = draft() == "Second message"
        press(down)
        let endsEmpty = draft().isEmpty && textView.string.isEmpty
        press(up)
        type(" again")
        press(up)
        let typingLeaves = draft() == "Second message again"
        textView.undoManager?.undo()
        textView.undoManager?.undo()
        spin(0.2)
        textView.selectAll(nil)
        textView.delete(nil)
        spin(0.2)

        // Escape is the command menu's only while the message box has the keyboard. Both halves are read from what
        // Tab does next: with the menu closed it types a tab, with the menu open it completes the command. (The key
        // cannot be followed further here: a window that is never shown gets no keys, and key monitors are not asked
        // in a dependable order, so a second monitor cannot tell whether the first let a key through.)
        func pressEscape() {
            if let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: offscreen.windowNumber, context: nil, characters: "\u{1B}",
                                             charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
                NSApp.sendEvent(escape)
            }
            spin(0.3)
        }
        type("/")
        spin(0.3)
        pressEscape()
        press(#selector(NSResponder.insertTab(_:)))
        let menuTakesEscape = draft() == "/\t"
        textView.selectAll(nil)
        textView.delete(nil)
        spin(0.2)
        // The keyboard is elsewhere (the terminal, a search field): the menu must not take the key, or a `/` left in
        // the message box would swallow Escape for the rest of the app.
        type("/c")
        spin(0.3)
        offscreen.makeFirstResponder(nil)
        spin(0.3)
        pressEscape()
        offscreen.makeFirstResponder(textView)
        spin(0.2)
        press(#selector(NSResponder.insertTab(_:)))
        let escapeLeftAlone = draft() == "/compact "
        textView.selectAll(nil)
        textView.delete(nil)
        spin(0.2)

        // The `@` menu: Down, then Return picks the second file and attaches it; nothing is sent.
        let rows = session.items.count
        type("Look at @Upl")
        spin(1.0)
        // The real menu, scroll view and all, above the real message field.
        hosting.layoutSubtreeIfNeeded()
        if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let url = directory.appendingPathComponent("composer-file-mention-live.png")
            if let data = rep.representation(using: .png, properties: [:]), (try? data.write(to: url)) != nil {
                written.append(url.path)
            }
        }
        press(#selector(NSResponder.moveDown(_:)))
        press(#selector(NSResponder.insertNewline(_:)))
        let picked = draft() == "Look at @Sources/UploadQueue.swift "
        let attachedFiles = (window.attachments[session.id] ?? []).map(\.path)
        let attached = attachedFiles == [root + "/Sources/UploadQueue.swift"]
        let cursorAfter = textView.selectedRange() == NSRange(location: (textView.string as NSString).length, length: 0)
        let notSent = session.items.count == rows && store.queue(for: session.id).isEmpty
        // The same file again is attached once.
        type("and @UploadQ")
        spin(1.0)
        press(#selector(NSResponder.insertTab(_:)))
        let once = (window.attachments[session.id] ?? []).count == 1
            && draft() == "Look at @Sources/UploadQueue.swift and @Sources/UploadQueue.swift "
        textView.selectAll(nil)
        textView.delete(nil)
        window.attachments[session.id] = []
        spin(0.2)

        // The menu closes when the message box loses the keyboard: back in the box, Tab types a tab and picks no file.
        type("see @Upl")
        spin(1.0)
        offscreen.makeFirstResponder(nil)
        spin(0.3)
        offscreen.makeFirstResponder(textView)
        spin(0.2)
        press(#selector(NSResponder.insertTab(_:)))
        let closesWithoutKeyboard = draft() == "see @Upl\t" && (window.attachments[session.id] ?? []).isEmpty
        textView.selectAll(nil)
        textView.delete(nil)
        window.attachments[session.id] = []
        spin(0.2)

        // Escape with the menu open, while the agent works: the menu closes, the agent goes on, and Return then
        // queues the text as it stands.
        Task { @MainActor in await store.send("Start a long turn", to: session.id) }
        spin(0.6)
        let working = session.isWorking
        type("ping @Upl")
        spin(1.0)
        pressEscape()
        let stillWorking = session.isWorking
        press(#selector(NSResponder.insertNewline(_:)))
        let escapeClosed = store.queue(for: session.id).map(\.text) == ["ping @Upl"] && (window.attachments[session.id] ?? []).isEmpty

        // "Attach to message" from the Files pane.
        let attach = AttachToMessage.action(store: store, window: window)
        attach?(root + "/Sources/notes.md")
        attach?(root + "/Sources/notes.md")
        let paneAttaches = (window.attachments[session.id] ?? []).map(\.lastPathComponent) == ["notes.md"]
        attach?(root + "/Sources/gone.md")
        let missingRefused = (window.attachments[session.id] ?? []).map(\.lastPathComponent) == ["notes.md"]
        window.route = .hub
        let noButtonElsewhere = AttachToMessage.action(store: store, window: window) == nil
        window.route = .session
        Task { @MainActor in await store.stop(session.id) }
        spin(0.4)

        print("Message box check: Command-Up recalls the last message \(last), again the one before \(before), "
              + "the oldest stays \(oldestStays), Command-Down walks on from a recalled command \(pastCommand), "
              + "goes forward \(forward), ends on the empty box \(endsEmpty), "
              + "typing leaves recall \(typingLeaves), the command menu takes Escape \(menuTakesEscape), "
              + "and leaves it alone with the keyboard elsewhere \(escapeLeftAlone), "
              + "@ lists files and Return picks \(picked), cursor after the file \(cursorAfter), "
              + "file attached \(attached), nothing sent \(notSent), same file attached once \(once), "
              + "the @ menu closes without the keyboard \(closesWithoutKeyboard), "
              + "agent working \(working), Escape leaves it working \(stillWorking), Escape closes the menu \(escapeClosed), "
              + "Attach to message adds once \(paneAttaches), a missing file is not attached \(missingRefused), "
              + "no button outside a session \(noButtonElsewhere)")
        return written
    }

    private enum TestScale {
        /// Keeps the preview engine's turn running for minutes, so the check can act while the agent works.
        static let longTurn: Double = 30
    }

    private static func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView, textView.isEditable { return textView }
        for child in view.subviews { if let found = findTextView(in: child) { return found } }
        return nil
    }

    // MARK: Drawing

    private static func save<V: View>(_ name: String, to directory: URL, width: CGFloat, height: CGFloat?, zoom: CGFloat,
                                      scheme: ColorScheme, @ViewBuilder _ view: () -> V) -> [String] {
        let suffix = zoom == 1 ? "" : "-\(Int((zoom * 100).rounded()))"
        let content = Canvas(width: width * zoom, height: height.map { $0 * zoom }) { view() }
            .ensembleTheme()
            .environment(\.colorScheme, scheme)
            .environment(\.isSnapshot, true)
            .environment(\.zoom, zoom)
            .environment(SnapshotRenderer.power)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(width: width * zoom, height: height.map { $0 * zoom })
        guard let image = renderer.cgImage else {
            print("Failed to render \(name)")
            return []
        }
        let url = directory.appendingPathComponent(name + suffix + ".png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return [] }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? [url.path] : []
    }

    private struct Canvas<Content: View>: View {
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
}
