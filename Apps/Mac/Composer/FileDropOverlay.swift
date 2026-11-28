import SwiftUI
import AppKit
import EnsembleKit

/// Whether a file or picture drag is over a page that takes it, from any of the page's drop targets (the page itself,
/// the message box, the message field). Each target reports under its own name; the page's overlay shows while any
/// of them has the drag, and stays a moment after the last one lets go so moving between targets does not flicker.
@Observable @MainActor
final class FileDragHighlight {
    private(set) var isActive = false
    @ObservationIgnored private var sources: Set<String> = []
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var watchTask: Task<Void, Never>?

    func report(_ source: String, _ targeted: Bool) {
        if targeted {
            sources.insert(source)
            hideTask?.cancel()
            hideTask = nil
            if !isActive { isActive = true }
            watchForMouseUp()
        } else {
            sources.remove(source)
            guard sources.isEmpty, isActive, hideTask == nil else { return }
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled, let self, self.sources.isEmpty else { return }
                self.isActive = false
                self.hideTask = nil
            }
        }
    }

    func clear() {
        sources.removeAll()
        hideTask?.cancel()
        hideTask = nil
        watchTask?.cancel()
        watchTask = nil
        if isActive { isActive = false }
    }

    /// macOS does not always say a drag left (Escape, a fast exit, a drop elsewhere): once the mouse button is up,
    /// the overlay goes.
    private func watchForMouseUp() {
        guard watchTask == nil else { return }
        watchTask = Task { [weak self] in
            while !Task.isCancelled, NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(80))
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            self.watchTask = nil
            self.clear()
        }
    }
}

private struct FileDragHighlightKey: EnvironmentKey {
    static let defaultValue: FileDragHighlight? = nil
}

extension EnvironmentValues {
    /// The page's drag highlight, for drop targets inside it (the message box) to report to.
    var fileDragHighlight: FileDragHighlight? {
        get { self[FileDragHighlightKey.self] }
        set { self[FileDragHighlightKey.self] = newValue }
    }
}

/// Draws the drop overlay over a page while its highlight is on.
struct FileDropOverlayModifier: ViewModifier {
    let highlight: FileDragHighlight

    func body(content: Content) -> some View {
        content
            .overlay {
                if highlight.isActive {
                    FileDropOverlayView()
                        .transition(.opacity.combined(with: .scale(scale: 1.015)))
                }
            }
            .animation(.easeOut(duration: 0.16), value: highlight.isActive)
            .onDisappear { highlight.clear() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                highlight.clear()
            }
    }
}

/// The overlay itself: the page dims behind a dashed accent outline that runs round, and three cards fan out in the
/// middle over "Drop files here".
struct FileDropOverlayView: View {
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var appeared = false
    private var fanned: Bool { appeared || isSnapshot }
    @State private var dashPhase: CGFloat = 0
    @State private var bob = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
            Rectangle()
                .fill(theme.background.opacity(theme.isDark ? 0.55 : 0.45))
            RoundedRectangle(cornerRadius: theme.z(14), style: .continuous)
                .fill(theme.accent.opacity(theme.isDark ? 0.06 : 0.05))
                .padding(theme.z(10))
            RoundedRectangle(cornerRadius: theme.z(14), style: .continuous)
                .strokeBorder(theme.accent.opacity(0.75),
                              style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [9, 7], dashPhase: dashPhase))
                .padding(theme.z(10))
            VStack(spacing: theme.z(18)) {
                ZStack {
                    card(symbol: "doc.text", rotation: -16, x: -34, y: 6)
                    card(symbol: "photo", rotation: 16, x: 34, y: 6)
                    card(symbol: "arrow.down", rotation: 0, x: 0, y: bob ? -5 : 0, accent: true)
                }
                .frame(height: theme.z(92))
                VStack(spacing: theme.z(5)) {
                    Text("Drop files here")
                        .font(theme.font(size: 18, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text("Files and pictures are added to your message")
                        .font(theme.font(size: 13))
                        .foregroundStyle(theme.textSecondary)
                }
                .opacity(fanned ? 1 : 0)
                .offset(y: fanned ? 0 : theme.z(6))
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .onAppear {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.68)) { appeared = true }
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { dashPhase = -32 }
            withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true).delay(0.3)) { bob = true }
        }
    }

    private func card(symbol: String, rotation: Double, x: CGFloat, y: CGFloat, accent: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: theme.z(12), style: .continuous)
            .fill(accent ? theme.accent : theme.elevated)
            .overlay(
                RoundedRectangle(cornerRadius: theme.z(12), style: .continuous)
                    .strokeBorder(accent ? Color.clear : theme.border)
            )
            .overlay(
                Image(systemName: symbol)
                    .font(theme.font(size: 22, weight: .medium))
                    .foregroundStyle(accent ? theme.onAccent : theme.textSecondary)
            )
            .frame(width: theme.z(62), height: theme.z(78))
            .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.12), radius: theme.z(10), y: theme.z(4))
            .rotationEffect(.degrees(fanned ? rotation : 0))
            .offset(x: fanned ? theme.z(x) : 0, y: theme.z(y))
            .scaleEffect(fanned ? 1 : 0.7)
            .zIndex(accent ? 1 : 0)
    }
}
