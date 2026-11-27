import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots of what stands in for the main window before the engine is ready (starting, too old in its four
/// shapes, updating, failed) and of the in-window error banner, dark and light, with sample data.
/// Called from `RelaySnapshots.render` until `SnapshotRenderer.run` lists it.
@MainActor
enum StatusScreenSnapshots {
    @discardableResult
    static func render(to directory: URL, zoom: CGFloat = 1) -> [String] {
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
        let old = EngineVersion("2.2.1")
        // (name, status, version on disk, plan, install state)
        let screens: [(String, EngineStatus, EngineVersion?, EngineUpdatePlan?, EngineSetupView.Install)] = [
            ("engine-status-starting", .starting, nil, nil, .idle),
            ("engine-status-too-old", tooOld, old, .ensembleInstalls, .idle),
            ("engine-status-too-old-updating", tooOld, old, .ensembleInstalls, .working(.downloading(fraction: 0.43))),
            ("engine-status-too-old-update-failed", tooOld, old, .ensembleInstalls,
             .failed("The download did not match the checksum OpenCode publishes, so it was thrown away.")),
            ("engine-status-too-old-homebrew", tooOld, old, .homebrew, .idle),
            ("engine-status-too-old-other-copy", tooOld, old, .manual(path: NSHomeDirectory() + "/.bun/bin/opencode"), .idle),
            ("engine-status-service-old", tooOld, EngineVersion("2.3.4"), .restartService, .idle),
            ("engine-status-failed", .failed("The OpenCode service did not start. Try `opencode service status` in Terminal."),
             EngineVersion("2.3.4"), nil, .idle),
        ]
        // The main window's smallest size: the content zooms, the window does not grow.
        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            for (name, status, version, plan, install) in screens {
                save("\(name)-\(tone)\(suffix)", width: 980, height: 620, scheme: scheme) {
                    EngineStatusView(status: status, installedVersion: version, retry: {}, restart: {},
                                     fixedPlan: plan, fixedInstall: install, zoomOverride: zoom)
                }
            }
        }

        // The error banner alone (one line, and an answer long enough to be cut), and in the window.
        let store = SessionStore(engine: PreviewEngine())
        store.seed(PreviewData.seed())
        let window = WindowState()
        window.showSidebar = true
        window.showContextPanel = true
        let short = "Could not send: The request timed out."
        let long = "Engine not reachable: "
            + String(repeating: "The OpenCode service at 127.0.0.1:4096 closed the connection before it answered. ", count: 8)
        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            save("error-banner-\(tone)\(suffix)", width: 720 * zoom, height: nil, scheme: scheme) {
                VStack(spacing: 12 * zoom) {
                    ErrorBanner(message: short, onDismiss: {})
                    ErrorBanner(message: long, onDismiss: {})
                }
                .padding(16 * zoom)
            }
            store.lastError = short
            save("main-window-error-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: window, remoteControlOverride: true, zoomOverride: zoom)
            }
            store.lastError = nil
        }

        // Pages that draw their own title row (Settings, a room): the message sits under that row, clear of the
        // window's buttons on the right and, with the sidebar hidden, of the traffic lights on the left.
        let settingsWindow = WindowState()
        settingsWindow.showSidebar = true
        settingsWindow.showContextPanel = true
        settingsWindow.openSettings()
        let roomSeed = RoomSeed()
        let roomWindow = WindowState()
        roomWindow.showSidebar = false
        roomWindow.showContextPanel = false
        roomWindow.openRoom(roomSeed.team.state.id, rooms: roomSeed.controller)
        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            store.lastError = short
            save("main-window-error-settings-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: settingsWindow, rooms: roomSeed.controller, remoteControlOverride: true,
                         zoomOverride: zoom)
            }
            store.lastError = nil
            roomSeed.controller.lastError = "Could not answer the prompt: The request timed out."
            save("main-window-error-room-\(tone)", width: 1440, height: 900, scheme: scheme) {
                MainView(store: store, window: roomWindow, rooms: roomSeed.controller, remoteControlOverride: true,
                         zoomOverride: zoom)
            }
            roomSeed.controller.lastError = nil
        }

        // A side panel that fills the window covers the centre column: the message is drawn over the panel.
        let paneWindow = WindowState()
        paneWindow.showSidebar = true
        paneWindow.showContextPanel = true
        paneWindow.openSidePane(.file(path: (store.selected?.directory ?? "") + "/Apps/Mac/ContextPanel/ContextBar.swift", line: 14))
        paneWindow.sidePaneMaximized = true
        var fileTheme = Theme.dark
        fileTheme.scale = zoom
        let fileContent = FileViewerContent.make(SearchSnapshots.sampleFile, language: "swift", theme: fileTheme)
        store.lastError = short
        save("main-window-error-full-pane-dark", width: 1440, height: 900, scheme: .dark) {
            MainView(store: store, window: paneWindow, remoteControlOverride: true, zoomOverride: zoom,
                     snapshotFileContent: fileContent)
        }
        store.lastError = nil

        print("Rendered \(written.count) status screen snapshots:")
        for path in written { print(path) }
        return written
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
