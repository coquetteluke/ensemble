import SwiftUI
import EnsembleKit

/// A problem, shown in the window above the page it happened on instead of in a system alert: what went wrong, in
/// the words of the code that reported it ("Could not send: ..."), and a button that hides it. It stays until it is
/// hidden or a newer problem takes its place.
struct ErrorBanner: View {
    let message: String
    let onDismiss: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        // The transcript's error row look (warning mark, red tint, red edge) on one card, with a button to hide it.
        HStack(alignment: .top, spacing: theme.z(8)) {
            HStack(alignment: .firstTextBaseline, spacing: theme.z(8)) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.danger)
                    .accessibilityHidden(true)
                Text(message)
                    .font(theme.font(size: 13))
                    .foregroundStyle(theme.textPrimary)
                    // A long engine answer is cut here; the tooltip has all of it.
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .selectableText()
                Spacer(minLength: 0)
            }
            .padding(.top, theme.z(3))
            IconButton("xmark", help: "Hide this message", size: 22, action: onDismiss)
        }
        .padding(.leading, theme.z(14))
        .padding(.trailing, theme.z(8))
        .padding(.vertical, theme.z(8))
        .background(
            // Opaque under the tint: over a side panel the banner floats on top of content.
            RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                .fill(theme.elevated)
                .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.danger.opacity(0.08)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                .strokeBorder(theme.danger.opacity(0.4), lineWidth: 1)
        )
        .shadow(color: .black.opacity(theme.isDark ? 0.25 : 0.06), radius: theme.z(8), y: theme.z(2))
        .help(message)
        .onAppear { announce(message) }
        .onChange(of: message) { _, new in announce(new) }
    }

    /// An alert was read out by VoiceOver when it opened; the banner says the same.
    private func announce(_ text: String) {
        guard !isSnapshot else { return }
        AccessibilityNotification.Announcement(text).post()
    }
}

/// The window's problems, newest reporter last: one banner for the sessions (`SessionStore.lastError`) and one for
/// rooms (`RoomsController.lastError`). Draws nothing when there is none.
struct WindowErrorBanners: View {
    let store: SessionStore
    var rooms: RoomsController?
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        let sessionError = store.lastError
        let roomError = rooms?.lastError
        if sessionError != nil || roomError != nil {
            VStack(spacing: theme.z(6)) {
                if let sessionError {
                    ErrorBanner(message: sessionError) { dismiss { store.lastError = nil } }
                }
                if let roomError, let rooms {
                    ErrorBanner(message: roomError) { dismiss { rooms.lastError = nil } }
                }
            }
            .padding(.horizontal, theme.z(16))
            .padding(.top, theme.z(8))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func dismiss(_ clear: () -> Void) {
        if isSnapshot {
            clear()
        } else {
            withAnimation(.easeOut(duration: 0.15)) { clear() }
        }
    }
}
