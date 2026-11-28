import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EnsembleKit

/// Tracks the in-process sidebar session currently being dragged, clearing itself if the drag ends without a drop
/// (Escape, released outside the window, or app loses focus) so no drop overlay can ever stay stuck on screen.
@MainActor @Observable
final class SessionDragState {
    static let shared = SessionDragState()

    private(set) var activeSessionID: String?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var resignObserver: (any NSObjectProtocol)?

    private init() {
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func begin(_ sessionID: String) {
        activeSessionID = sessionID
        watchTask?.cancel()
        watchTask = Task { @MainActor [weak self] in
            // Let the drag session start before watching for mouse-up.
            try? await Task.sleep(for: .milliseconds(150))
            while !Task.isCancelled, NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(80))
            }
            // Give performDrop a short window to consume the drop before clearing.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.end()
        }
    }

    func end() {
        watchTask?.cancel()
        watchTask = nil
        if activeSessionID != nil { activeSessionID = nil }
    }
}

/// What a sidebar session row carries while it is dragged: its id, as Ensemble's own type that only this app reads
/// (plain text would let the message box paste it).
enum SessionDrag {
    static let type = UTType(exportedAs: "com.coquetteluke.ensemble.session-id", conformingTo: .data)

    @MainActor
    static func provider(for sessionID: String) -> NSItemProvider {
        SessionDragState.shared.begin(sessionID)
        let provider = NSItemProvider()
        // `.all` ensures AppKit bridges the representation onto the drag pasteboard reliably; the custom type is
        // private to Ensemble so text fields and other apps ignore it.
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { done in
            done(Data(sessionID.utf8), nil)
            return nil
        }
        return provider
    }
}

/// Drop a session from the sidebar on the centre to see it beside what is open: the left or right half of the pane
/// under the pointer shows where it goes. Up to four panes; with four, it replaces the pane it is dropped on.
/// With `onFiles`, files and pictures dropped anywhere on the page go there too, under the drop overlay. One drop
/// target takes both, so neither hides the other.
struct SessionDropTarget: ViewModifier {
    let store: SessionStore
    let window: WindowState
    var onFiles: (@MainActor ([URL]) -> Void)? = nil
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var hoverX: CGFloat?
    @State private var fileHighlight = FileDragHighlight()

    func body(content: Content) -> some View {
        if isSnapshot {
            content
        } else {
            dropArea(content)
        }
    }

    private func dropArea(_ content: Content) -> some View {
        let dragState = SessionDragState.shared
        return GeometryReader { proxy in
            content
                .environment(\.fileDragHighlight, onFiles == nil ? nil : fileHighlight)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .modifier(FileDropOverlayModifier(highlight: fileHighlight))
                .overlay(alignment: .topLeading) {
                    if let hoverX, canShowIndicator(at: hoverX, width: proxy.size.width) {
                        indicator(x: hoverX, size: proxy.size)
                    }
                }
                .onDrop(of: onFiles == nil ? [SessionDrag.type] : [SessionDrag.type] + FileDrop.acceptedTypes, delegate: Delegate(
                    width: proxy.size.width,
                    fileHighlight: fileHighlight,
                    onFiles: onFiles,
                    fractions: fractions,
                    hoverX: $hoverX,
                    canAccept: { x in canAcceptDrop(at: x, width: proxy.size.width) },
                    onDrop: { id, x in
                        let target = Self.target(x: x, width: proxy.size.width, fractions: fractions)
                        window.dropSession(id, paneIndex: target.index, after: target.after, store: store)
                    }
                ))
        }
        // Clear any leftover overlay whenever the drag ends, the app loses focus, or the view changes.
        .onChange(of: dragState.activeSessionID) { _, active in
            if active == nil { hoverX = nil }
        }
        .onChange(of: window.split) { hoverX = nil }
        .onChange(of: store.selectedSessionID) { hoverX = nil }
        .onChange(of: window.route) { hoverX = nil }
        .onDisappear { hoverX = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            hoverX = nil
        }
    }

    private var fractions: [Double] { window.split.isActive ? window.split.fractions : [1] }

    private var hasOpenSession: Bool { window.split.isActive || store.selected != nil }

    private func canAcceptDrop(at x: CGFloat?, width: CGFloat) -> Bool {
        guard let draggedID = SessionDragState.shared.activeSessionID else { return true }
        guard store.session(draggedID) != nil else { return false }
        if !window.split.isActive {
            // Dragging the sole open session onto itself does nothing.
            return store.selected?.id != draggedID
        }
        guard let x else { return true }
        let target = Self.target(x: x, width: width, fractions: fractions)
        return window.split.wouldChange(dropping: draggedID, paneIndex: target.index, after: target.after)
    }

    private func canShowIndicator(at x: CGFloat, width: CGFloat) -> Bool {
        canAcceptDrop(at: x, width: width)
    }

    /// The pane under `x` and which half of it.
    static func target(x: CGFloat, width: CGFloat, fractions: [Double]) -> (index: Int, after: Bool, start: CGFloat, end: CGFloat) {
        var edge: CGFloat = 0
        for (index, fraction) in fractions.enumerated() {
            let paneWidth = width * fraction
            if x < edge + paneWidth || index == fractions.count - 1 {
                return (index, x >= edge + paneWidth / 2, edge, edge + paneWidth)
            }
            edge += paneWidth
        }
        return (0, true, 0, width)
    }

    @ViewBuilder private func indicator(x: CGFloat, size: CGSize) -> some View {
        let draggedID = SessionDragState.shared.activeSessionID
        let openingEmpty = !hasOpenSession
        let target = Self.target(x: x, width: size.width, fractions: fractions)
        let movingExisting = window.split.isActive && draggedID.map { window.split.contains(sessionID: $0) } == true
        let replaces = openingEmpty || window.split.isFull
        let paneWidth = target.end - target.start
        let start = replaces ? target.start : (target.after ? target.start + paneWidth / 2 : target.start)
        let width = replaces ? paneWidth : paneWidth / 2
        let label = openingEmpty ? "Open here" : (window.split.isFull ? "Show here" : (movingExisting ? "Move here" : "Open beside"))
        let corner = theme.z(10)
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(theme.accent.opacity(theme.isDark ? 0.08 : 0.06))
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(theme.accent.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            Text(label)
                .font(theme.font(size: 12.5, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .padding(.horizontal, theme.z(10))
                .frame(height: theme.z(26))
                .background(Capsule().fill(theme.elevated))
                .overlay(Capsule().strokeBorder(theme.border))
        }
        .frame(width: max(0, width - theme.z(12)), height: max(0, size.height - theme.z(12)))
        .offset(x: start + theme.z(6), y: theme.z(6))
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.12), value: start)
    }

    private struct Delegate: DropDelegate {
        let width: CGFloat
        let fileHighlight: FileDragHighlight
        let onFiles: (@MainActor ([URL]) -> Void)?
        let fractions: [Double]
        @Binding var hoverX: CGFloat?
        let canAccept: @MainActor (CGFloat?) -> Bool
        let onDrop: @MainActor (String, CGFloat) -> Void

        private func matchesSession(_ info: DropInfo) -> Bool {
            info.hasItemsConforming(to: [SessionDrag.type])
                || MainActor.assumeIsolated { SessionDragState.shared.activeSessionID != nil }
        }

        private func matchesFiles(_ info: DropInfo) -> Bool {
            onFiles != nil && !matchesSession(info) && FileDrop.isSupported(info)
        }

        private func reportFiles(_ on: Bool) {
            MainActor.assumeIsolated { fileHighlight.report("page", on) }
        }

        func validateDrop(info: DropInfo) -> Bool {
            if matchesFiles(info) { return true }
            guard matchesSession(info) else { return false }
            return MainActor.assumeIsolated { canAccept(nil) }
        }

        func dropEntered(info: DropInfo) {
            if matchesFiles(info) {
                reportFiles(true)
                return
            }
            let x = info.location.x
            let valid = matchesSession(info) && MainActor.assumeIsolated { canAccept(x) }
            hoverX = valid ? x : nil
        }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            if matchesFiles(info) {
                reportFiles(true)
                return DropProposal(operation: .copy)
            }
            let x = info.location.x
            let valid = matchesSession(info) && MainActor.assumeIsolated { canAccept(x) }
            hoverX = valid ? x : nil
            return DropProposal(operation: valid ? .move : .forbidden)
        }

        func dropExited(info: DropInfo) {
            hoverX = nil
            if onFiles != nil { reportFiles(false) }
        }

        func performDrop(info: DropInfo) -> Bool {
            if let onFiles, matchesFiles(info) {
                MainActor.assumeIsolated { fileHighlight.clear() }
                return FileDrop.load(info.itemProviders(for: FileDrop.acceptedTypes), onDrop: onFiles)
            }
            let x = info.location.x
            hoverX = nil
            // Use the live in-process session id synchronously when present, so a drop never fails if AppKit's
            // pasteboard bridge drops or delays the custom item provider representation.
            let activeID = MainActor.assumeIsolated { () -> String? in
                guard let id = SessionDragState.shared.activeSessionID else { return nil }
                SessionDragState.shared.end()
                guard canAccept(x) else { return "" }
                return id
            }
            if let activeID {
                guard !activeID.isEmpty else { return false }
                Task { @MainActor in onDrop(activeID, x) }
                return true
            }
            guard let provider = info.itemProviders(for: [SessionDrag.type]).first else { return false }
            _ = provider.loadDataRepresentation(forTypeIdentifier: SessionDrag.type.identifier) { data, _ in
                guard let data, let id = String(data: data, encoding: .utf8), !id.isEmpty else { return }
                Task { @MainActor in onDrop(id, x) }
            }
            return true
        }
    }
}
