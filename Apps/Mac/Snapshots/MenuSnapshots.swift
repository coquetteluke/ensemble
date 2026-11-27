import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots of the app's own menus (the popovers that replaced stock macOS menus), dark and light, with sample data,
/// and checks of what a snapshot cannot show: secondary clicks reach a row's menu while plain clicks still reach the
/// row, and the keyboard goes back where it was when a menu closes. Call from the `--render-snapshots` flow:
/// `MenuSnapshots.render(to: outputDirectory, zoom: zoom)`.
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

        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            // A sidebar row's menu: a plain session, and one that is pinned, unread and already in the split.
            save("menu-sidebar-row-\(tone)\(suffix)", width: 560, scheme: scheme) {
                HStack(alignment: .top, spacing: 24) {
                    SnapshotPopoverCard {
                        SessionRowMenuContent(state: SessionMenuState(), holder: .session("ses_menu_plain"),
                                              power: SnapshotRenderer.power) { _ in }
                    }
                    SnapshotPopoverCard {
                        SessionRowMenuContent(state: SessionMenuState(pinned: true, unread: true, completed: false, archived: false,
                                                                      canFork: false, canOpenBeside: true, shownInSplit: true),
                                              holder: .session("ses_menu_marked"), power: SnapshotRenderer.power) { _ in }
                    }
                }
                .padding(24)
            }
        }

        checkSecondaryClicks()
        checkKeyboardReturn()

        print("Rendered \(written.count) menu snapshots:")
        for path in written { print(path) }
        return written
    }

    // MARK: Checks

    /// A secondary click on a row reaches its menu, a plain click still reaches the row, and a row under something
    /// else stays quiet.
    private static func checkSecondaryClicks() {
        let probe = ClickProbe()
        let size = CGSize(width: 320, height: 120)
        let hosting = NSHostingView(rootView: ClickProbeView(probe: probe).ensembleTheme())
        hosting.sizingOptions = []
        let frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = frame
        spin(0.5)
        defer { window.close() }

        // Window coordinates start at the bottom left: the open row is the top 40 points, the covered one the next 40.
        let openRow = NSPoint(x: 100, y: size.height - 20)
        let coveredRow = NSPoint(x: 100, y: size.height - 60)

        send(.rightMouseDown, at: openRow, in: window)
        send(.rightMouseUp, at: openRow, in: window)
        spin(0.2)
        let rightReaches = probe.menus == 1 && abs(probe.lastPoint.x - 100) < 1 && abs(probe.lastPoint.y - 20) < 1

        send(.leftMouseDown, at: openRow, in: window, modifiers: .control)
        send(.leftMouseUp, at: openRow, in: window, modifiers: .control)
        spin(0.2)
        let controlCounts = probe.menus == 2 && probe.rowClicks == 0

        send(.leftMouseDown, at: openRow, in: window)
        send(.leftMouseUp, at: openRow, in: window)
        spin(0.3)
        let plainReachesRow = probe.rowClicks == 1 && probe.menus == 2

        send(.rightMouseDown, at: coveredRow, in: window)
        send(.rightMouseUp, at: coveredRow, in: window)
        spin(0.2)
        let coveredQuiet = probe.menus == 2 && probe.coveredMenus == 0

        print("Menu click check: secondary click reaches the row's menu \(rightReaches), Control-click counts \(controlCounts), "
              + "a plain click still reaches the row \(plainReachesRow), a covered row stays quiet \(coveredQuiet)")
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

    private static func send(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        NSApp.sendEvent(event)
    }
}

/// What the click check counts.
@MainActor
@Observable
private final class ClickProbe {
    var rowClicks = 0
    var menus = 0
    var coveredMenus = 0
    var lastPoint = CGPoint.zero
}

/// Two 40 point rows with a menu catcher each; the second lies under a view that takes clicks.
private struct ClickProbeView: View {
    let probe: ClickProbe

    var body: some View {
        VStack(spacing: 0) {
            Button { probe.rowClicks += 1 } label: {
                Text("Row")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(height: 40)
            .overlay {
                SecondaryClickCatcher { point in
                    probe.menus += 1
                    probe.lastPoint = point
                }
            }
            ZStack {
                Text("Covered")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay { SecondaryClickCatcher { _ in probe.coveredMenus += 1 } }
                Color.black.opacity(0.4)
                    .contentShape(Rectangle())
                    .onTapGesture {}
            }
            .frame(height: 40)
            Spacer(minLength: 0)
        }
        .frame(width: 320, height: 120)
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
