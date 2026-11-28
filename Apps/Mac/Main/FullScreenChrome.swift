import AppKit
import SwiftUI

/// Whether the main window is in full screen. In full screen the window toolbar shows only on hover
/// (`windowToolbarFullScreenVisibility(.onHover)`), so the window draws its own buttons in the title row instead of
/// leaving an empty strip over it.
@Observable @MainActor
final class FullScreenState {
    static let shared = FullScreenState()
    var isOn = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        // A window restored in full screen entered it before anyone was listening.
        isOn = NSApp?.windows.contains { $0.styleMask.contains(.fullScreen) } ?? false
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FullScreenState.shared.isOn = true }
        })
        observers.append(center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FullScreenState.shared.isOn = false }
        })
    }
}

/// In full screen with the menu bar always shown, macOS keeps the window's title strip on screen as its own window,
/// 52 points tall across the top of the main window. It draws nothing (the app draws its own top row) but it takes
/// every click there: the sidebar and pane buttons, Back in Settings, Add agent. This passes such a click to the main
/// window under it. A click on one of macOS's own buttons in the strip (the window buttons) still goes to macOS.
@MainActor
final class FullScreenClickForwarder {
    static let shared = FullScreenClickForwarder()
    private var monitor: Any?
    /// The window a forwarded press went to, so its drag and release follow it there.
    private weak var target: NSWindow?

    func start() {
        guard monitor == nil else { return }
        let types: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                            .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
        monitor = NSEvent.addLocalMonitorForEvents(matching: types) { event in
            MainActor.assumeIsolated { FullScreenClickForwarder.shared.forward(event) } ? nil : event
        }
    }

    /// True when the event went to the main window instead.
    private func forward(_ event: NSEvent) -> Bool {
        guard let strip = event.window else { return false }
        let isDown = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        let main: NSWindow
        if isDown, strip.frame.height < 120 {
            NSLog("FullScreenClickForwarder: press in %@ strip=%d", String(describing: type(of: strip)), Self.isTitleStrip(strip) ? 1 : 0)
        }
        if isDown {
            guard Self.isTitleStrip(strip), let under = Self.mainWindow(under: strip),
                  !Self.hitsSystemButton(event, in: strip) else {
                target = nil
                return false
            }
            main = under
            target = under
        } else {
            guard let target, target !== strip, Self.isTitleStrip(strip) else { return false }
            main = target
            if event.type != .leftMouseDragged { self.target = nil }
        }
        let screenPoint = strip.convertPoint(toScreen: event.locationInWindow)
        let point = main.convertPoint(fromScreen: screenPoint)
        guard let copy = NSEvent.mouseEvent(with: event.type, location: point, modifierFlags: event.modifierFlags,
                                            timestamp: event.timestamp, windowNumber: main.windowNumber, context: nil,
                                            eventNumber: event.eventNumber, clickCount: event.clickCount,
                                            pressure: event.pressure) else { return false }
        main.sendEvent(copy)
        return true
    }

    /// macOS's full-screen title strip: a window of this app named for the toolbar or full screen, not a popover,
    /// menu or panel.
    private static func isTitleStrip(_ window: NSWindow) -> Bool {
        let name = String(describing: type(of: window))
        guard name.contains("FullScreen") || name.contains("Toolbar") || name.contains("Titlebar") else { return false }
        return !(name.contains("Popover") || name.contains("Menu") || window is NSPanel)
    }

    /// The full-screen window whose top the strip covers.
    private static func mainWindow(under strip: NSWindow) -> NSWindow? {
        NSApp.windows.first { window in
            window !== strip && window.isVisible && window.styleMask.contains(.fullScreen)
                && window.frame.intersects(strip.frame)
        }
    }

    /// True for a click on a real control in the strip (the window buttons when macOS shows them).
    private static func hitsSystemButton(_ event: NSEvent, in strip: NSWindow) -> Bool {
        guard let content = strip.contentView, let frameView = content.superview ?? Optional(content) else { return false }
        let hit = frameView.hitTest(frameView.convert(event.locationInWindow, from: nil))
        var view = hit
        while let current = view {
            if current is NSButton || current is NSControl { return !current.isHidden && current.alphaValue > 0.01 }
            view = current.superview
        }
        return false
    }
}
