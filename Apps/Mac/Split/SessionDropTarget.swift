import SwiftUI
import UniformTypeIdentifiers
import EnsembleKit

/// What a sidebar session row carries while it is dragged: its id, as Ensemble's own type that only this app reads
/// (plain text would let the message box paste it).
enum SessionDrag {
    static let type = UTType(exportedAs: "com.coquetteluke.ensemble.session-id", conformingTo: .data)

    static func provider(for sessionID: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(sessionID.utf8), nil)
            return nil
        }
        return provider
    }
}

/// Drop a session from the sidebar on the centre to see it beside what is open: the left or right half of the pane
/// under the pointer shows where it goes. Up to four panes; with four, it replaces the pane it is dropped on.
struct SessionDropTarget: ViewModifier {
    let store: SessionStore
    let window: WindowState
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var hoverX: CGFloat?

    func body(content: Content) -> some View {
        if isSnapshot {
            content
        } else {
            dropArea(content)
        }
    }

    private func dropArea(_ content: Content) -> some View {
        GeometryReader { proxy in
            content
                .frame(width: proxy.size.width, height: proxy.size.height)
                .overlay(alignment: .topLeading) {
                    if let hoverX { indicator(x: hoverX, size: proxy.size) }
                }
                .onDrop(of: [SessionDrag.type], delegate: Delegate(width: proxy.size.width, fractions: fractions, hoverX: $hoverX) { id, x in
                    let target = Self.target(x: x, width: proxy.size.width, fractions: fractions)
                    window.dropSession(id, paneIndex: target.index, after: target.after, store: store)
                })
        }
    }

    private var fractions: [Double] { window.split.isActive ? window.split.fractions : [1] }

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
        let target = Self.target(x: x, width: size.width, fractions: fractions)
        let replaces = window.split.isFull
        let paneWidth = target.end - target.start
        let start = replaces ? target.start : (target.after ? target.start + paneWidth / 2 : target.start)
        let width = replaces ? paneWidth : paneWidth / 2
        let corner = theme.z(10)
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(theme.accent.opacity(theme.isDark ? 0.08 : 0.06))
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(theme.accent.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            Text(replaces ? "Show here" : "Open beside")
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
        let fractions: [Double]
        @Binding var hoverX: CGFloat?
        let onDrop: @MainActor (String, CGFloat) -> Void

        func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [SessionDrag.type]) }

        func dropEntered(info: DropInfo) { hoverX = info.location.x }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            hoverX = info.location.x
            return DropProposal(operation: .move)
        }

        func dropExited(info: DropInfo) { hoverX = nil }

        func performDrop(info: DropInfo) -> Bool {
            let x = info.location.x
            hoverX = nil
            guard let provider = info.itemProviders(for: [SessionDrag.type]).first else { return false }
            _ = provider.loadDataRepresentation(forTypeIdentifier: SessionDrag.type.identifier) { data, _ in
                guard let data, let id = String(data: data, encoding: .utf8), !id.isEmpty else { return }
                Task { @MainActor in onDrop(id, x) }
            }
            return true
        }
    }
}
