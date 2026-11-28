import SwiftUI
import AppKit
import EnsembleKit

// Questions the app asks inside its own window, in place of system alerts and confirmation dialogs: in a popover on
// the control that asked (`questionPopover`), or as a card under the window's title row (`WindowQuestionBanner`).
// Return answers with the question's action, Escape cancels and goes no further (a bare Escape is also Session > Stop
// while an agent works), and the keyboard goes back to whatever had it before.

/// A question with one action: what it does, what it costs, Cancel and the action.
struct AppQuestion {
    var title: String
    var message: String?
    /// The button that does it ("Delete", "Switch to main"). Nil asks nothing: the card only explains, with one button.
    var confirmTitle: String?
    var cancelTitle = "Cancel"
    /// Drawn in the danger colour: the action removes something.
    var destructive = false
    var onConfirm: () -> Void = {}
    var onCancel: () -> Void = {}
}

/// The question's look, shared by the popover and the window card: title, message, anything else the question shows,
/// then Cancel and the action. The look of `SessionDeleteConfirmation`.
struct QuestionCard<Detail: View>: View {
    let question: AppQuestion
    var width: CGFloat = 280
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @ViewBuilder var detail: () -> Detail
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            Text(question.title)
                .font(theme.font(size: 13, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let message = question.message {
                Text(message)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            detail()
            QuestionButtons(question: question, onCancel: onCancel, onConfirm: onConfirm)
                .padding(.top, theme.z(6))
        }
        .padding(theme.z(14))
        .frame(width: theme.z(width), alignment: .leading)
        .background(theme.popover)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(question.title)
    }
}

extension QuestionCard where Detail == EmptyView {
    init(question: AppQuestion, width: CGFloat = 280, onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void) {
        self.init(question: question, width: width, onCancel: onCancel, onConfirm: onConfirm) { EmptyView() }
    }
}

/// Cancel and the action, right-aligned; one button when the question asks nothing.
struct QuestionButtons: View {
    let question: AppQuestion
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(8)) {
            Spacer(minLength: 0)
            if let confirmTitle = question.confirmTitle {
                Button(question.cancelTitle, action: onCancel)
                    .buttonStyle(SecondaryButtonStyle())
                    .help("\(question.cancelTitle) (Escape)")
                Button(confirmTitle, action: onConfirm)
                    .buttonStyle(PrimaryButtonStyle(tint: question.destructive ? theme.danger : nil))
                    .help("\(confirmTitle) (Return)")
            } else {
                Button(question.cancelTitle, action: onCancel)
                    .buttonStyle(PrimaryButtonStyle())
                    .help("\(question.cancelTitle) (Return)")
            }
        }
    }
}

extension View {
    /// Asks `question` in a popover on this view while it is set. Return answers with its action; Escape, Cancel or
    /// a click outside cancel it. No other key reaches the window behind the question while it is open.
    func questionPopover(_ question: Binding<AppQuestion?>, arrowEdge: Edge = .bottom, width: CGFloat = 280) -> some View {
        modifier(QuestionPopoverModifier(question: question, arrowEdge: arrowEdge, width: width, detail: { _ in EmptyView() }))
    }

    /// `questionPopover` with more under the message (a command the action runs, a list of what goes).
    func questionPopover<Detail: View>(_ question: Binding<AppQuestion?>, arrowEdge: Edge = .bottom, width: CGFloat = 280,
                                       @ViewBuilder detail: @escaping (AppQuestion) -> Detail) -> some View {
        modifier(QuestionPopoverModifier(question: question, arrowEdge: arrowEdge, width: width, detail: detail))
    }
}

private struct QuestionPopoverModifier<Detail: View>: ViewModifier {
    @Binding var question: AppQuestion?
    let arrowEdge: Edge
    let width: CGFloat
    @ViewBuilder let detail: (AppQuestion) -> Detail
    /// The question on screen, kept while the popover closes so it does not empty out as it goes.
    @State private var shownQuestion: AppQuestion?

    func body(content: Content) -> some View {
        content
            .menuPopover(isPresented: shown, arrowEdge: arrowEdge, onKey: { key, dismiss in
                // Return answers. Every other key stops here, so nothing is typed into the window behind the question.
                if let question, QuestionKeys.answer(for: key) == .confirm {
                    if question.confirmTitle == nil { cancel(dismiss) } else { confirm(dismiss) }
                }
                return true
            }) { dismiss in
                if let asked = question ?? shownQuestion {
                    QuestionCard(question: asked, width: width,
                                 onCancel: { cancel(dismiss) },
                                 onConfirm: { confirm(dismiss) }) { detail(asked) }
                }
            }
            .onChange(of: question != nil, initial: true) { _, asking in
                if asking { shownQuestion = question }
            }
    }

    /// Closing the popover any other way (Escape, a click outside) cancels.
    private var shown: Binding<Bool> {
        Binding(get: { question != nil }, set: { open in
            guard !open, let asked = question else { return }
            question = nil
            asked.onCancel()
        })
    }

    private func confirm(_ dismiss: MenuDismiss) {
        guard let asked = question else { return }
        question = nil
        dismiss()
        asked.onConfirm()
    }

    private func cancel(_ dismiss: MenuDismiss) {
        guard let asked = question else { return }
        question = nil
        dismiss()
        asked.onCancel()
    }
}

/// A question about the whole window, drawn like the error banner: a card under the title row, above the page. While
/// it shows it takes the keyboard (and gives it back after the answer), Return answers with the action unless a text
/// field has been clicked since, and Escape cancels it without reaching Session > Stop.
struct WindowQuestionBanner: View {
    let question: AppQuestion
    var symbol = "questionmark.circle.fill"
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var focus = MenuFocusKeeper()
    @State private var answered = false

    var body: some View {
        let tint = question.destructive ? theme.danger : theme.warning
        HStack(alignment: .top, spacing: theme.z(10)) {
            Image(systemName: symbol)
                .font(theme.font(size: 13))
                .foregroundStyle(tint)
                .padding(.top, theme.z(1))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: theme.z(4)) {
                Text(question.title)
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = question.message {
                    Text(message)
                        .font(theme.font(size: 12))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .selectableText()
                }
                QuestionButtons(question: question, onCancel: cancel, onConfirm: confirm)
                    .padding(.top, theme.z(6))
            }
        }
        .padding(.horizontal, theme.z(14))
        .padding(.vertical, theme.z(12))
        .background(
            RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                .fill(theme.elevated)
                .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(tint.opacity(0.06)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                .strokeBorder(tint.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: .black.opacity(theme.isDark ? 0.25 : 0.06), radius: theme.z(8), y: theme.z(2))
        .background(EscapeKeyMonitor(isActive: !answered, onEscape: cancel, onKey: { key in
            guard let answer = QuestionKeys.answer(for: key, typing: Self.isTyping) else { return false }
            if answer == .confirm, question.confirmTitle != nil { confirm() } else { cancel() }
            return true
        }))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(question.title)
        .onAppear(perform: takeKeyboard)
    }

    /// A text field or the message box has the keyboard: Return belongs to it.
    static var isTyping: Bool {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.firstResponder is NSText
    }

    /// The question is what the person answers next, so Return goes to it. Whatever had the keyboard gets it back
    /// after the answer.
    private func takeKeyboard() {
        guard !isSnapshot, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        AccessibilityNotification.Announcement(question.title).post()
        focus.remember(in: window)
        window.makeFirstResponder(nil)
    }

    private func confirm() {
        guard !answered else { return }
        answered = true
        giveKeyboardBack()
        question.onConfirm()
    }

    private func cancel() {
        guard !answered else { return }
        answered = true
        giveKeyboardBack()
        question.onCancel()
    }

    private func giveKeyboardBack() {
        guard !isSnapshot else { return }
        focus.returnsOnClose = true
        focus.closed()
    }
}

// MARK: Pages

/// A screen opened inside the window in place of a sheet: a row with Back and the screen's name, then the screen.
/// Escape goes back (a popover open over the page closes first) and never reaches Session > Stop.
struct InWindowPage<Content: View>: View {
    let title: String
    /// Room on the left of the row, for the window's traffic lights when the sidebar is hidden.
    var leadingInset: CGFloat = 0
    /// The row is the window's title row: it leaves room on the right for the window's own buttons.
    var isTitleRow = true
    /// False for a screen that scrolls its own middle and keeps its buttons in view.
    var scrolls = true
    /// Back is greyed out while the screen is busy (a room being made).
    var canClose = true
    let onClose: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        VStack(spacing: 0) {
            header
            if scrolls {
                AdaptiveScroll(.vertical) {
                    content
                        .frame(maxWidth: .infinity, alignment: .top)
                        .padding(.top, theme.z(isTitleRow ? 18 : 8))
                        .padding(.bottom, theme.z(24))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.background)
        // While the screen is busy Escape does nothing, and still goes no further.
        .background(PageEscapeMonitor(isActive: !isSnapshot, canClose: canClose, onEscape: onClose))
    }

    private var header: some View {
        HStack(spacing: theme.z(8)) {
            if leadingInset > 0 {
                Color.clear.frame(width: leadingInset, height: 1)
            }
            PageBackButton(action: onClose)
                .disabled(!canClose)
            Text(title)
                .font(theme.font(size: 13.5, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: isTitleRow ? SettingsPage.headerTrailingInset : theme.z(12))
        }
        .padding(.leading, theme.z(10))
        .frame(height: isTitleRow ? 46 : theme.z(40))
        .background(theme.background)
        .overlay(alignment: .bottom) { HLine(color: theme.separator.opacity(0.7)) }
    }
}

/// "‹ Back", the look of the Settings page's Back button.
struct PageBackButton: View {
    var title = "Back"
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.z(4)) {
                Image(systemName: "chevron.left")
                    .font(theme.font(size: 11, weight: .semibold))
                Text(title)
                    .font(theme.font(size: 12.5))
            }
            .foregroundStyle(theme.textSecondary)
            .padding(.horizontal, theme.z(8))
            .frame(height: theme.z(26))
        }
        .buttonStyle(RowButtonStyle(cornerRadius: theme.z(7)))
        .help("\(title) (Escape)")
    }
}

/// Takes a bare Escape for a page shown in the window while `isActive`, unless a popover is open over it: that
/// popover closes first, and the page stays. An open or save panel, and input-method text, keep their Escape.
struct PageEscapeMonitor: View {
    let isActive: Bool
    /// False while the page is busy: Escape is taken and does nothing.
    var canClose = true
    let onEscape: () -> Void
    @State private var monitor: Any?

    var body: some View {
        Color.clear
            .onAppear(perform: sync)
            .onChange(of: isActive) { sync() }
            // The monitor keeps the values it was made with, so it is made again when the page gets busy or idle.
            .onChange(of: canClose) { remove(); sync() }
            .onDisappear(perform: remove)
    }

    private func sync() {
        if isActive { install() } else { remove() }
    }

    private func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  !MainActor.assumeIsolated({ EscapeKeyMonitor.leavesKeysAlone(for: event) }) else { return event }
            let taken = MainActor.assumeIsolated { () -> Bool in
                guard QuestionKeys.escapeClosesPage(popoverOpen: PopoverWindows.anyOpen) else { return false }
                if canClose { onEscape() }
                return true
            }
            return taken ? nil : event
        }
    }

    private func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// The popovers on screen: AppKit draws each one in a window of its own.
@MainActor
enum PopoverWindows {
    static var anyOpen: Bool {
        NSApp.windows.contains { $0.isVisible && isPopover($0) }
    }

    static func isPopover(_ window: NSWindow) -> Bool {
        NSStringFromClass(type(of: window)).contains("Popover")
    }
}
