import SwiftUI
import AppKit
import EnsembleKit

/// The window's top row, drawn by the app instead of the system toolbar: the sidebar button on the left (after the
/// traffic lights), the pane buttons on the right. The system toolbar turned into a separate thick grey strip in full
/// screen with every button pushed into one corner; this row stays inside the window in both modes.
struct WindowTopBar: View {
    let store: SessionStore
    @Bindable var window: WindowState
    var rooms: RoomsController?
    let isFullScreen: Bool
    let onCustomizations: () -> Void
    @Environment(\.theme) private var theme

    /// Height of the row; matches the old toolbar so the sidebar, headers and side panes line up with it.
    static let height: CGFloat = 52
    /// Room the traffic lights take on the left in a normal window.
    static let trafficLightsWidth: CGFloat = 80

    var body: some View {
        HStack(spacing: 0) {
            IconButton("sidebar.left", help: window.showSidebar ? "Hide sidebar" : "Show sidebar", size: 28) {
                window.toggleSidebar()
            }
            .padding(.leading, isFullScreen ? theme.z(12) : Self.trafficLightsWidth)
            Spacer(minLength: 0)
            HStack(spacing: theme.z(2)) {
                BackgroundToolbarButton(store: store, window: window, rooms: rooms)
                ReviewToolbarButton(isOpen: window.reviewOpen) { window.toggleReview() }
                BrowserToolbarButton(isOpen: window.browserOpen) { window.toggleBrowser() }
                TerminalToolbarButton(isOpen: window.terminalOpen) { window.toggleTerminal() }
                IconButton("puzzlepiece.extension", help: "Customizations: what each agent loads in this folder", size: 28,
                           action: onCustomizations)
                IconButton("sidebar.right",
                           help: window.contextPanelVisible ? "Hide context panel (Option-Command-I)" : "Show context panel (Option-Command-I)",
                           size: 28, active: window.contextPanelVisible) {
                    window.toggleContextPanel()
                }
            }
            .padding(.trailing, theme.z(14))
        }
        .frame(height: Self.height)
    }
}

/// Reports whether the hosting window is in full screen, following it in and out.
struct FullScreenReader: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = { value in
            if isFullScreen != value { isFullScreen = value }
        }
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        var onChange: ((Bool) -> Void)?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            report(window)
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window = self.window else { return }
                        self.report(window)
                    }
                })
            }
        }

        private func report(_ window: NSWindow) {
            let value = window.styleMask.contains(.fullScreen)
            DispatchQueue.main.async { [weak self] in self?.onChange?(value) }
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}
