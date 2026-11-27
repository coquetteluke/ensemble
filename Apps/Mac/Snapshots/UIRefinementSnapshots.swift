import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots of the refinements of 2026-11-27, dark and light: the app's own menus on views the Mac shares with the
/// iPhone (a file link, a drawn picture) and on the model chip, and Check again on the too-old engine screen. Then
/// checks of what a picture cannot show, in windows that are never shown: a secondary click on a file link or a
/// picture opens the app's menu (nothing once the file is gone), Undo after Command-Up takes the recalled message's
/// files back with its text, and the `@` menu keeps a file picked before the search answered.
@MainActor
enum UIRefinementSnapshots {
    @discardableResult
    static func render(to directory: URL, zoom: CGFloat) -> [String] {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var written: [String] = []
        let suffix = zoom == 1 ? "" : "-\(Int((zoom * 100).rounded()))"

        func save<V: View>(_ name: String, width: CGFloat, height: CGFloat?, scheme: ColorScheme, @ViewBuilder _ view: () -> V) {
            let content = Canvas(width: width, height: height) { view() }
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

        let tooOld = EngineStatus.tooOld(found: "2.2.1", required: EnsembleKit.minimumEngineVersion)
        // A fixed time, so the line reads the same in every run.
        let checkedAt = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 9, minute: 41)) ?? Date()
        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            // A file link's menu (with an "Open in" group), a drawn picture's, and the model chip's while a model waits.
            save("refine-row-menus-\(tone)\(suffix)", width: 820 * zoom, height: nil, scheme: scheme) {
                HStack(alignment: .top, spacing: 24 * zoom) {
                    MenuCard { AppMenuList(sections: AppRowMenu.sections(sampleFileLinkEntries)) { _ in } }
                    MenuCard { AppMenuList(sections: AppRowMenu.sections(sampleImageEntries)) { _ in } }
                    MenuCard {
                        AppMenuList(sections: [AppMenuSection(id: "staged", items: [
                            AppMenuItem(id: "keep", title: "Keep Claude Opus 5.5", symbol: "xmark") {},
                        ])], width: 260) { _ in }
                    }
                }
                .padding(24 * zoom)
            }
            // Check again on the too-old screen: running, and done with nothing changed.
            save("refine-engine-checking-\(tone)\(suffix)", width: 980, height: 620, scheme: scheme) {
                EngineStatusView(status: tooOld, installedVersion: EngineVersion("2.2.1"), retry: {},
                                 fixedPlan: .ensembleInstalls, fixedInstall: .idle, fixedCheck: .checking, zoomOverride: zoom)
            }
            save("refine-engine-checked-\(tone)\(suffix)", width: 980, height: 620, scheme: scheme) {
                EngineStatusView(status: tooOld, installedVersion: EngineVersion("2.2.1"), retry: {},
                                 fixedPlan: .homebrew, fixedInstall: .idle, fixedCheck: .checked(checkedAt), zoomOverride: zoom)
            }
        }

        checkRowMenus()
        checkComposer()
        print("Rendered \(written.count) refinement snapshots:")
        for path in written { print(path) }
        return written
    }

    /// A file link's entries as `FileActions.menu` makes them, with fixed editors so every Mac draws the same.
    private static var sampleFileLinkEntries: [RowMenuEntry] {
        [
            RowMenuEntry(id: "viewer", title: "Open in file viewer", symbol: "doc.text.magnifyingglass") {},
            RowMenuEntry(id: "open-in", title: "Open in", symbol: "arrow.up.forward.app", children: [
                RowMenuEntry(id: "xcode", title: "Xcode") {},
                RowMenuEntry(id: "zed", title: "Zed") {},
            ]),
            RowMenuEntry(id: "copy", title: "Copy path", symbol: "doc.on.doc") {},
            RowMenuEntry(id: "reveal", title: "Reveal in Finder", symbol: "folder") {},
        ]
    }

    /// The entries `SVGBlockView` gives a drawn picture on the Mac.
    private static var sampleImageEntries: [RowMenuEntry] {
        [
            RowMenuEntry(id: "copy", title: "Copy SVG", symbol: "doc.on.doc") {},
            RowMenuEntry(id: "window", title: "Open in a window", symbol: "arrow.up.left.and.arrow.down.right") {},
        ]
    }

    // MARK: Checks

    /// A file link and a drawn picture in agent text, in a window that is never shown, with the app's menus: a
    /// secondary click on each reaches its menu, the menu's rows run the link's actions, and once the file is gone
    /// the click opens nothing.
    private static func checkRowMenus() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-row-menu-check-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appendingPathComponent("Sources").appendingPathComponent("notes.md")
        do {
            try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: note)
        } catch {
            print("Row menu check: could not make the sample folder")
            return
        }
        let root = folder.resolvingSymlinksInPath().path
        let probe = RowMenuProbe()
        // The app's presenter, with the rows it opens with written down.
        let presenter = RowMenuPresenter { content, label, entries in
            AnyView(content.secondaryClickAppMenuWhenAny(label) {
                let sections = AppRowMenu.sections(entries())
                probe.asked.append(sections)
                return sections
            })
        }
        let actions = FileLinkActions(open: { _ in }, menu: { _ in
            [
                FileLinkMenuItem(id: "viewer", title: "Open in file viewer", symbol: "doc.text.magnifyingglass") { probe.picked.append("viewer") },
                FileLinkMenuItem(id: "open-in", title: "Open in", symbol: "arrow.up.forward.app", children: [
                    FileLinkMenuItem(id: "zed", title: "Zed") { probe.picked.append("zed") },
                ]),
                FileLinkMenuItem(id: "copy", title: "Copy path", symbol: "doc.on.doc") { probe.picked.append("copy") },
            ]
        })
        let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" width="160" height="60"><rect width="160" height="60" fill="#888888"/></svg>"##
        let size = CGSize(width: 560, height: 260)
        let rootView = VStack(alignment: .leading, spacing: 16) {
            MarkdownView("Read Sources/notes.md before you start.")
                .environment(\.sessionDirectory, root)
                .environment(\.fileLinkActions, actions)
            SVGBlockView(source: svg)
        }
        .padding(20)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .environment(\.rowMenuPresenter, presenter)
        .ensembleTheme()
        .environment(\.colorScheme, .dark)
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        let frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = frame
        spin(0.6)
        // The views leave the window before it closes, so their key monitors go with them (`OffscreenKeyHost.close`).
        defer {
            window.contentView = nil
            spin(0.1)
            window.close()
        }

        // The catchers in reading order: the link's, then the picture's.
        let catchers = findCatchers(in: hosting).sorted {
            $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY
        }
        guard catchers.count == 2 else {
            print("Row menu check: expected a menu on the link and on the picture, found \(catchers.count)")
            return
        }
        func click(_ catcher: SecondaryClickCatcher.CatcherView) -> Bool {
            let point = catcher.convert(NSPoint(x: catcher.bounds.midX, y: catcher.bounds.midY), to: nil)
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return false }
            let taken = SecondaryClickCenter.shared.handle(event)
            spin(0.2)
            return taken
        }
        func titles(_ sections: [AppMenuSection]?) -> [String] { (sections ?? []).flatMap { $0.items.map(\.title) } }

        let linkTaken = click(catchers[0])
        let linkSections = probe.asked.last
        let linkMenu = linkTaken && titles(linkSections) == ["Open in file viewer", "Zed", "Copy path"]
            && linkSections?.map(\.title) == [nil, "Open in", nil]
        linkSections?.flatMap(\.items).first { $0.id == "zed" }?.action()
        let rowsAct = probe.picked == ["zed"]

        let pictureTaken = click(catchers[1])
        let pictureMenu = pictureTaken && titles(probe.asked.last) == ["Copy SVG", "Open in a window"]

        try? FileManager.default.removeItem(at: note)
        let asksBefore = probe.asked.count
        _ = click(catchers[0])
        let goneOpensNothing = probe.asked.count == asksBefore + 1 && titles(probe.asked.last).isEmpty

        print("Row menu check: a secondary click on a file link opens the app's menu \(linkMenu), its rows act \(rowsAct), "
              + "on a drawn picture \(pictureMenu), once the file is gone nothing opens \(goneOpensNothing)")
    }

    /// The real message box over a session whose sent message carried a file, in a window that is never shown.
    private static func checkComposer() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-refine-check-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sources = folder.appendingPathComponent("Sources")
        do {
            try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
            for name in ["Upload.swift", "UploadQueue.swift", "notes.md"] {
                try Data("x".utf8).write(to: sources.appendingPathComponent(name))
            }
        } catch {
            print("Message box undo check: could not make the sample folder")
            return
        }
        let root = folder.resolvingSymlinksInPath().path
        let note = URL(fileURLWithPath: root + "/Sources/notes.md")

        var seed = PreviewData.seed()
        seed.activities[PreviewData.mainSessionID] = .idle
        seed.permissions.removeAll { $0.sessionID == PreviewData.mainSessionID }
        if let index = seed.sessions.firstIndex(where: { $0.id == PreviewData.mainSessionID }) {
            seed.sessions[index].directory = root
        }
        seed.transcripts[PreviewData.mainSessionID] = [
            .user(id: "refine-1", text: "Look at the notes", date: Date(timeIntervalSince1970: 1)),
            .agentText(id: "refine-2", text: "Done.", agentID: nil, streaming: false),
        ]
        seed.attachments["refine-1"] = MessageAttachments.forFiles([note])
        let store = SessionStore(engine: PreviewEngine(seed: seed, delayScale: 0))
        store.seed(seed)
        store.select(PreviewData.mainSessionID)
        let window = WindowState()
        window.route = .session
        guard let session = store.session(PreviewData.mainSessionID) else { return }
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
        offscreen.contentView = hosting
        spin(0.5)
        // The composer leaves the window before it closes, so its key monitors go with it (`OffscreenKeyHost.close`).
        defer {
            offscreen.contentView = nil
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            offscreen.close()
        }
        guard let textView = findTextView(in: hosting) else {
            print("Message box undo check: text view not found")
            return
        }
        offscreen.makeFirstResponder(textView)
        func draft() -> String { window.draft(for: session.id) }
        func files() -> [String] { (window.attachments[session.id] ?? []).map(\.lastPathComponent) }
        func press(_ selector: Selector) {
            textView.doCommand(by: selector)
            spin(0.2)
        }

        // Command-Up brings the message back with its file; Undo takes both back, Redo brings both again.
        press(#selector(NSResponder.moveToBeginningOfDocument(_:)))
        let recalled = draft() == "Look at the notes" && files() == ["notes.md"]
        textView.undoManager?.undo()
        spin(0.2)
        let undoTakesFiles = draft().isEmpty && textView.string.isEmpty && files().isEmpty
        textView.undoManager?.redo()
        spin(0.2)
        let redoBringsFiles = draft() == "Look at the notes" && files() == ["notes.md"]
        textView.selectAll(nil)
        textView.delete(nil)
        window.attachments[session.id] = []
        spin(0.2)

        // The `@` menu: a letter typed, Down pressed before that letter's search has answered, then the answer: the
        // file Down went to stays picked, and Return attaches it.
        textView.insertText("see @Up", replacementRange: NSRange(location: NSNotFound, length: 0))
        spin(1.0)
        textView.insertText("l", replacementRange: NSRange(location: NSNotFound, length: 0))
        spin(0.03)
        press(#selector(NSResponder.moveDown(_:)))
        spin(1.0)
        press(#selector(NSResponder.insertNewline(_:)))
        let keepsChoice = draft() == "see @Sources/UploadQueue.swift " && files() == ["UploadQueue.swift"]
        textView.selectAll(nil)
        textView.delete(nil)
        window.attachments[session.id] = []
        spin(0.2)

        print("Message box undo check: Command-Up brings the message and its file \(recalled), Undo takes both back \(undoTakesFiles), "
              + "Redo brings both again \(redoBringsFiles), the @ menu keeps a file picked before the search answered \(keepsChoice)")
    }

    private static func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView, textView.isEditable { return textView }
        for child in view.subviews { if let found = findTextView(in: child) { return found } }
        return nil
    }

    private static func findCatchers(in view: NSView) -> [SecondaryClickCatcher.CatcherView] {
        var found: [SecondaryClickCatcher.CatcherView] = []
        if let catcher = view as? SecondaryClickCatcher.CatcherView { found.append(catcher) }
        for child in view.subviews { found += findCatchers(in: child) }
        return found
    }

    private static func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: Drawing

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

    /// A menu drawn as its popover would show it.
    private struct MenuCard<Content: View>: View {
        @ViewBuilder let content: Content
        @Environment(\.theme) private var theme

        var body: some View {
            content
                .clipShape(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous).strokeBorder(theme.border))
                .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.12), radius: theme.z(14), y: theme.z(6))
        }
    }
}

/// What the row menu check saw: the rows of each menu as it opened, and the rows picked.
@MainActor
private final class RowMenuProbe {
    var asked: [[AppMenuSection]] = []
    var picked: [String] = []
}
