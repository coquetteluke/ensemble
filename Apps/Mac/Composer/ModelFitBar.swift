import SwiftUI
import EnsembleKit

/// A slim bar above the message box when the model cannot do what is about to be asked of it (`ModelFit`): the
/// sentence, the model to use instead, a way to go ahead where that can still work, and an x where there is something
/// to put away. One line when it fits, the buttons under the sentence when it does not.
struct ModelFitBar: View {
    let sentence: String
    /// "Switch to qwen2.5-coder:7b". Nil when the user has no model without the problem.
    var switchTitle: String?
    var onSwitch: () -> Void = {}
    /// "Send anyway" or "Switch anyway". Nil where going ahead cannot work.
    var anywayTitle: String?
    /// What going ahead does, for the tooltip.
    var anywayHelp = ""
    var anywayEnabled = true
    var onAnyway: () -> Void = {}
    /// What the x does, in words ("Keep Opus 5.5", "Hide this warning"). Nil for no x.
    var closeHelp: String?
    var onClose: () -> Void = {}
    @Environment(\.theme) private var theme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.z(6)) {
                message(lines: 1)
                Spacer(minLength: 0)
                buttons
                closeButton
            }
            VStack(alignment: .leading, spacing: theme.z(6)) {
                HStack(alignment: .top, spacing: theme.z(8)) {
                    message(lines: nil)
                    Spacer(minLength: 0)
                    closeButton
                }
                if switchTitle != nil || anywayTitle != nil {
                    FlowRow(spacing: theme.z(6)) { buttons }
                        .padding(.leading, theme.z(20))
                }
            }
        }
        .padding(.leading, theme.z(10))
        .padding(.trailing, theme.z(closeHelp == nil ? 6 : 5))
        .padding(.vertical, theme.z(5))
        .frame(minHeight: theme.z(34))
        .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(sentence)
    }

    private func message(lines: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.z(8)) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(theme.font(size: 11))
                .foregroundStyle(theme.warning)
                .frame(width: theme.z(12))
                .accessibilityHidden(true)
            Text(sentence)
                .font(theme.font(size: 12, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(lines)
                .fixedSize(horizontal: lines == 1, vertical: true)
        }
    }

    @ViewBuilder private var buttons: some View {
        if let switchTitle {
            Button(switchTitle, action: onSwitch)
                .buttonStyle(FitBarButtonStyle(prominent: true))
                .help(switchTitle)
        }
        if let anywayTitle {
            Button(anywayTitle, action: onAnyway)
                .buttonStyle(FitBarButtonStyle(prominent: false))
                .disabled(!anywayEnabled)
                .help(anywayHelp)
        }
    }

    @ViewBuilder private var closeButton: some View {
        if let closeHelp {
            FitBarCloseButton(help: closeHelp, action: onClose)
        }
    }
}

/// The bar's buttons: the app's filled and quiet buttons at the bar's height.
private struct FitBarButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, prominent: prominent)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(theme.font(size: 12, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(prominent ? theme.onAccent : theme.textPrimary)
                .padding(.horizontal, theme.z(10))
                .frame(height: theme.z(24))
                .background(
                    RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                        .fill(prominent ? theme.accent : (hovering || configuration.isPressed ? theme.raisedHover : theme.raisedFill))
                        .brightness(prominent && hovering && !configuration.isPressed ? 0.06 : 0)
                        .opacity(prominent && configuration.isPressed ? 0.8 : 1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                        .strokeBorder(prominent ? Color.clear : theme.border, lineWidth: 1)
                )
                .opacity(isEnabled ? 1 : 0.45)
                // Its full width when there is room, cut short when the bar is narrower than the title.
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// The x at the end of the bar. Its tooltip and accessibility label say what it does.
private struct FitBarCloseButton: View {
    let help: String
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(theme.font(size: 9.5, weight: .semibold))
                .foregroundStyle(hovering ? theme.textPrimary : theme.textSecondary)
                .frame(width: theme.z(24), height: theme.z(24))
                .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).fill(hovering ? theme.raisedHover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The fit bar of one session, above its message box (`ConversationView`). A model switch that the rules held back
/// comes first ("Switch anyway", or keep the model); otherwise what will not work when the next message goes to the
/// session's model. Takes no space when everything fits. A subagent and a room agent get no warning about the model
/// they are on, which is their parent's or their room's to pick; a switch picked in their own message box still asks
/// here, so the pick is never dropped without a word.
struct ModelFitBarHost: View {
    let store: SessionStore
    let session: SessionModel
    let window: WindowState
    @Environment(\.theme) private var theme

    var body: some View {
        let files = window.attachments[session.id] ?? []
        if let pending = store.pendingModelSwitch(for: session.id), let warning = pending.warnings.first {
            switchBar(pending, warning, files: files)
                .padding(.bottom, theme.z(6))
        } else if !session.isSubagent, store.modelUse(for: session) == .agentSession,
                  let warning = store.fitWarnings(forNextMessageIn: session.id, files: files).first {
            sendBar(warning, files: files)
                .padding(.bottom, theme.z(6))
        }
    }

    /// A picked model that would not fit: nothing has changed yet.
    private func switchBar(_ pending: PendingModelSwitch, _ warning: ModelFitWarning, files: [URL]) -> some View {
        let target = store.modelName(pending.model)
        return ModelFitBar(
            sentence: warning.sentence,
            switchTitle: warning.alternative.map { "Switch to \($0.name)" },
            onSwitch: { pick(warning.alternative) },
            anywayTitle: "Switch anyway",
            anywayHelp: "Switch this session to \(target) as it is",
            onAnyway: { Task { await ModelSwitcher.confirm(session: session, store: store, window: window) } },
            closeHelp: "Keep \(store.modelName(store.effectiveModel(for: session)))",
            onClose: { store.cancelModelChange(for: session.id) })
    }

    /// The session's own model does not fit what is about to be sent.
    private func sendBar(_ warning: ModelFitWarning, files: [URL]) -> some View {
        let standing = warning.problem.kind != .cannotReadPictures
        let hasDraft = !window.draft(for: session.id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty
        return ModelFitBar(
            sentence: warning.sentence,
            switchTitle: warning.alternative.map { "Switch to \($0.name)" },
            onSwitch: { pick(warning.alternative) },
            anywayTitle: warning.canSendAnyway ? "Send anyway" : nil,
            anywayHelp: hasDraft ? "Send this message to \(store.modelName(warning.model)) as it is" : "Nothing to send yet",
            anywayEnabled: hasDraft,
            onAnyway: {
                // A problem that stays after this message is not brought up again; a picture goes with the message.
                if standing { store.acknowledgeFit([warning], in: session.id, files: files) }
                window.sendDraft(store: store)
            },
            closeHelp: standing ? "Hide this warning" : nil,
            onClose: { store.acknowledgeFit([warning], in: session.id, files: files) })
    }

    private func pick(_ alternative: ModelInfo?) {
        guard let alternative else { return }
        Task { await ModelSwitcher.pick(alternative.ref, session: session, store: store, window: window) }
    }
}
