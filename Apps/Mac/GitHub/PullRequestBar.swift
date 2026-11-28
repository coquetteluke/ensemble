import SwiftUI
import AppKit
import EnsembleKit

/// Above the composer: the session branch's pull request with its checks, review and actions, or the step
/// that comes before one (Create branch, Create pull request, installing or signing in to gh). Hidden when the
/// folder is not a GitHub repository. Create pull request opens its form in a popover over the bar.
struct PullRequestBar: View {
    @Bindable var controller: GitHubPullRequestController
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    /// Push or Merge when ready, asked in a popover over the bar.
    @State private var question: AppQuestion?
    /// The form was put away by a click outside it: what was typed stays for the next Create pull request. The
    /// controller outlives the bar (the bar is made again each time its session comes back on screen), so a form
    /// already there when the bar is made starts put away and never opens by itself.
    @State private var formHidden: Bool

    init(controller: GitHubPullRequestController) {
        self.controller = controller
        _formHidden = State(initialValue: controller.form != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row
                .padding(.leading, theme.z(12))
                .padding(.trailing, theme.z(6))
                .frame(minHeight: theme.z(38))
            if let error = controller.actionError {
                HLine()
                MessageLine(symbol: "exclamationmark.triangle.fill", tint: theme.danger, text: error) { controller.actionError = nil }
            } else if formHidden, controller.form != nil, let error = controller.formError {
                // The put-away form's own failure (its push, opening the pull request, Write description): the form
                // that shows it is not on screen.
                HLine()
                MessageLine(symbol: "exclamationmark.triangle.fill", tint: theme.danger, text: error) { controller.formError = nil }
            } else if let notice = controller.notice {
                HLine()
                MessageLine(symbol: "checkmark.circle.fill", tint: theme.success, text: notice) { controller.notice = nil }
                    .task(id: notice) {
                        guard !isSnapshot else { return }
                        try? await Task.sleep(for: .seconds(8))
                        if controller.notice == notice { controller.notice = nil }
                    }
            }
        }
        .background(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pull request")
        .questionPopover($question, arrowEdge: .top, width: 340)
        .onChange(of: controller.confirmation?.id, initial: true) { syncQuestion() }
        .onChange(of: controller.form == nil) { syncQuestion() }
        .onChange(of: formHidden) { syncQuestion() }
        .onChange(of: controller.state, initial: true) { discardStaleForm() }
        .popover(isPresented: formShown, arrowEdge: .top) {
            PullRequestFormSheet(controller: controller)
                .ensembleTheme()
        }
        // Escape backs out of the form's question, else closes the form; it never reaches Session > Stop.
        .background(EscapeKeyMonitor(isActive: formShown.wrappedValue, onEscape: {
            if controller.confirmation != nil { controller.cancelConfirmation() } else { controller.cancelPullRequest() }
        }))
        .onChange(of: controller.form == nil) { _, closed in if closed { formHidden = false } }
    }

    /// Create pull request: opens the form, or brings back the one put away with what was typed in it.
    private func createPullRequest() {
        if controller.form != nil {
            formHidden = false
        } else {
            Task { await controller.beginPullRequest() }
        }
    }

    /// The bar asks its own questions; while the form is on screen the form asks in its place. The form's own question
    /// (Push and open a pull request) is never asked by the bar: it goes when the form is put away, like a question
    /// closed by a click outside it.
    private func syncQuestion() {
        guard let confirmation = controller.confirmation else {
            question = nil
            return
        }
        if controller.form != nil {
            guard formHidden else {
                question = nil
                return
            }
            if case .createPullRequest = confirmation.action {
                question = nil
                controller.cancelConfirmation()
                return
            }
        }
        question = Self.question(confirmation, controller: controller)
    }

    /// The form goes once the folder's branch has its pull request or is another branch: kept, it would push one
    /// branch and open the pull request from another.
    private func discardStaleForm() {
        guard let form = controller.form else { return }
        switch controller.state {
        case .noPullRequest(let branch, _) where branch != form.head: break
        case .pullRequest, .defaultBranch: break
        default: return
        }
        if case .createPullRequest? = controller.confirmation?.action { controller.cancelConfirmation() }
        controller.cancelPullRequest()
    }

    /// The question for an outward step: what is sent where, Cancel and the step.
    static func question(_ confirmation: GitHubConfirmation, controller: GitHubPullRequestController) -> AppQuestion {
        AppQuestion(title: confirmation.title, message: confirmation.message, confirmTitle: confirmation.confirmTitle,
                    onConfirm: { Task { await controller.confirm() } },
                    onCancel: { controller.cancelConfirmation() })
    }

    /// Cancel and Escape clear the form; a click outside only puts it away.
    private var formShown: Binding<Bool> {
        Binding(get: { controller.form != nil && !formHidden && !isSnapshot }, set: { if !$0 { formHidden = true } })
    }

    @ViewBuilder private var row: some View {
        switch controller.state {
        case .pullRequest(let pr):
            PullRequestRow(controller: controller, pr: pr)
        case .noPullRequest(let branch, let base):
            BranchRow(controller: controller, branch: branch, base: base, onCreate: createPullRequest)
        case .defaultBranch(let branch):
            DefaultBranchRow(controller: controller, branch: branch)
        case .needsCLI:
            NoteRow(symbol: "terminal", title: "GitHub CLI not installed", lead: "Install it with", code: "brew install gh",
                    trail: nil, controller: controller)
        case .signedOut(let host, let problem):
            // The host comes from the repository's remote URL, so it is shown in a command only when it is a plain
            // host name (see `GitHubParsing.isSafeHost`).
            let safeHost = GitHubParsing.isSafeHost(host) ? host : nil
            NoteRow(symbol: "person.crop.circle.badge.exclamationmark",
                    title: problem ?? "Not signed in to \(safeHost.map { $0 == "github.com" ? "GitHub" : $0 } ?? "GitHub")",
                    lead: "Sign in with", code: safeHost.map { $0 == "github.com" ? "gh auth login" : "gh auth login -h \($0)" } ?? "gh auth login",
                    trail: "in Terminal", controller: controller)
        case .failed(let message):
            FailedRow(controller: controller, message: message)
        case .loading, .hidden:
            EmptyView()
        }
    }
}

// MARK: Rows

/// "#42 Fix the README · 2 checks failing · Changes requested" with Fix checks, Push and the menu. In a narrow pane the
/// status and the buttons keep their icons only (the tooltips keep the words), then move to a second line.
private struct PullRequestRow: View {
    @Bindable var controller: GitHubPullRequestController
    let pr: GitHubPullRequest
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.z(8)) {
                stateIcon
                title
                status(compact: false)
                actions(iconOnly: false)
                PullRequestMenu(controller: controller, pr: pr)
            }
            HStack(spacing: theme.z(8)) {
                stateIcon
                title
                status(compact: true)
                actions(iconOnly: true)
                PullRequestMenu(controller: controller, pr: pr)
            }
            VStack(alignment: .leading, spacing: theme.z(2)) {
                HStack(spacing: theme.z(8)) {
                    stateIcon
                    title
                    PullRequestMenu(controller: controller, pr: pr)
                }
                ViewThatFits(in: .horizontal) {
                    secondLine(compactStatus: false, iconOnly: false)
                    secondLine(compactStatus: true, iconOnly: false)
                    secondLine(compactStatus: true, iconOnly: true)
                }
            }
            .padding(.vertical, theme.z(5))
        }
    }

    private func secondLine(compactStatus: Bool, iconOnly: Bool) -> some View {
        HStack(spacing: theme.z(8)) {
            status(compact: compactStatus)
            Spacer(minLength: theme.z(6))
            actions(iconOnly: iconOnly)
        }
        .padding(.leading, theme.z(24))
        .padding(.trailing, theme.z(4))
    }

    private var stateIcon: some View {
        Image(systemName: pr.state == .merged ? "arrow.triangle.merge" : "arrow.triangle.pull")
            .font(theme.font(size: 12.5, weight: .semibold))
            .foregroundStyle(GitHubColors.state(pr, theme))
            .frame(width: theme.z(16))
            .help(pr.stateLabel)
    }

    /// "#42" and the title, which takes the room left (and at least a short stretch, so a narrow pane picks a more
    /// compact row rather than hiding the title).
    private var title: some View {
        Button {
            if let url = controller.pullRequestURL { openURL(url) }
        } label: {
            HStack(spacing: theme.z(6)) {
                Text("#\(pr.number)")
                    .font(theme.font(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize()
                Text(pr.title)
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(minWidth: 0, idealWidth: theme.z(110), maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open #\(pr.number) on GitHub: \(pr.title)")
        .layoutPriority(-1)
    }

    private func status(compact: Bool) -> some View {
        HStack(spacing: theme.z(compact ? 8 : 10)) {
            if pr.state != .open || pr.isDraft {
                StateBadge(text: pr.stateLabel, tint: GitHubColors.state(pr, theme))
            }
            if pr.isOpen {
                if pr.autoMergeEnabled {
                    HStack(spacing: theme.z(4)) {
                        Image(systemName: "arrow.triangle.merge").font(theme.font(size: 11, weight: .semibold))
                        if !compact { Text("Auto-merge on").font(theme.font(size: 12)) }
                    }
                    .foregroundStyle(theme.accent)
                    .lineLimit(1)
                    .help("Auto-merge on: GitHub merges #\(pr.number) once its required checks and reviews pass")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Auto-merge on")
                }
                if let decision = pr.reviewDecision {
                    Group {
                        if compact {
                            Image(systemName: Self.reviewSymbol(decision)).font(theme.font(size: 11.5, weight: .medium))
                        } else {
                            Text(decision.label).font(theme.font(size: 12))
                        }
                    }
                    .foregroundStyle(GitHubColors.review(decision, theme))
                    .lineLimit(1)
                    .help(decision.label)
                    .accessibilityLabel(decision.label)
                }
                ChecksSummaryView(pr: pr, compact: compact)
            }
        }
        .fixedSize()
    }

    static func reviewSymbol(_ decision: GitHubPullRequest.ReviewDecision) -> String {
        switch decision {
        case .approved: "checkmark.seal"
        case .changesRequested: "exclamationmark.bubble"
        case .reviewRequired: "eye"
        }
    }

    @ViewBuilder private func actions(iconOnly: Bool) -> some View {
        if pr.isOpen, !pr.failingChecks.isEmpty {
            BarButton(title: controller.busy.contains(.fixing) ? "Fetching logs" : "Fix checks", symbol: "wrench.and.screwdriver",
                      busy: controller.busy.contains(.fixing), iconOnly: iconOnly,
                      help: "Send the failed logs to the agent as one message") {
                Task { await controller.fixFailingChecks() }
            }
        }
        if pr.isOpen, let plan = controller.pushPlan {
            BarButton(title: controller.busy.contains(.pushing) ? "Pushing" : "Push", symbol: "arrow.up",
                      busy: controller.busy.contains(.pushing), iconOnly: iconOnly,
                      help: "Push \(plan.commits.map { $0 == 1 ? "1 commit" : "\($0) commits" } ?? plan.branch) to \(plan.remoteName)") {
                Task { await controller.requestPush() }
            }
        }
    }
}

/// The checks in one item: a coloured symbol and "2 checks failing" (the symbol and the count when `compact`), with
/// each check in the tooltip.
private struct ChecksSummaryView: View {
    let pr: GitHubPullRequest
    var compact = false
    @Environment(\.theme) private var theme

    var body: some View {
        let summary = pr.checkSummary
        if summary.overall != .none {
            HStack(spacing: theme.z(compact ? 4 : 5)) {
                switch summary.overall {
                case .pending:
                    Spinner(size: 10, lineWidth: 1.6, color: theme.warning)
                case .failing:
                    Image(systemName: "xmark.circle.fill").foregroundStyle(theme.danger)
                default:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.success)
                }
                Text(compact ? "\(Self.count(summary))" : summary.label)
                    .monospacedDigit()
                    .foregroundStyle(summary.overall == .failing ? theme.danger : theme.textSecondary)
            }
            .font(theme.font(size: 12))
            .lineLimit(1)
            .help(([summary.label] + pr.checks.map { "\($0.label): \(Self.word($0.bucket))" }).joined(separator: "\n"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary.label)
        }
    }

    /// The number the compact item shows: failing checks, else pending ones, else passing ones.
    static func count(_ summary: GitHubCheckSummary) -> Int {
        switch summary.overall {
        case .failing: summary.failing
        case .pending: summary.pending
        default: summary.passing + summary.skipped
        }
    }

    static func word(_ bucket: GitHubCheck.Bucket) -> String {
        switch bucket {
        case .pass: "passed"
        case .fail: "failed"
        case .pending: "running"
        case .skipping: "skipped"
        case .cancel: "cancelled"
        }
    }
}

/// A branch without a pull request: its name, how far ahead it is, and Create pull request. In a narrow pane the details
/// and the button go under the name.
private struct BranchRow: View {
    @Bindable var controller: GitHubPullRequestController
    let branch: String
    let base: String?
    let onCreate: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        NarrowBarRow {
            BranchName(branch)
        } detail: {
            if let detail {
                Text(detail)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(detail)
            }
        } trailing: {
            Button(action: onCreate) {
                HStack(spacing: theme.z(5)) {
                    if controller.busy.contains(.creatingPullRequest) {
                        Spinner(size: 10, color: theme.onAccent)
                    } else {
                        Image(systemName: "arrow.triangle.pull").font(theme.font(size: 11, weight: .semibold))
                    }
                    Text("Create pull request")
                }
            }
            .buttonStyle(SmallPrimaryButtonStyle())
            .disabled(controller.createUnavailableReason != nil || controller.busy.contains(.creatingPullRequest))
            .help(controller.createUnavailableReason ?? "Push \(branch) and open a pull request into \(base ?? "the default branch")")
        }
    }

    private var detail: String? {
        var parts: [String] = []
        if let ahead = controller.local?.ahead {
            let target = base ?? "the default branch"
            parts.append(ahead == 0 ? "No commits ahead of \(target)" : (ahead == 1 ? "1 commit ahead of \(target)" : "\(ahead) commits ahead of \(target)"))
        }
        if let uncommitted = controller.local?.uncommitted, uncommitted > 0 {
            parts.append(uncommitted == 1 ? "1 file not committed" : "\(uncommitted) files not committed")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}

/// On the default branch: Create branch opens a field for the new branch's name.
private struct DefaultBranchRow: View {
    @Bindable var controller: GitHubPullRequestController
    let branch: String
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        NarrowBarRow {
            BranchName(branch)
        } detail: {
            Text("Pull requests need their own branch")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help("Pull requests need their own branch")
        } trailing: {
            BarButton(title: "Create branch", symbol: "plus", busy: controller.busy.contains(.creatingBranch),
                      help: "Make a branch from here and switch this folder to it") {
                controller.beginCreateBranch()
            }
        }
        // On the row rather than the button, which the row's layouts draw more than once.
        .popover(isPresented: branchShown, arrowEdge: .top) {
            CreateBranchPopover(controller: controller)
        }
    }

    private var branchShown: Binding<Bool> {
        Binding(get: { controller.branchName != nil && !isSnapshot }, set: { if !$0 { controller.branchName = nil } })
    }
}

/// gh is missing or signed out: what to run in Terminal, and a close button. In a narrow pane the command goes under the
/// title.
private struct NoteRow: View {
    let symbol: String
    let title: String
    let lead: String
    let code: String
    let trail: String?
    let controller: GitHubPullRequestController
    @Environment(\.theme) private var theme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.z(8)) {
                icon
                titleText.lineLimit(1)
                command(narrow: false)
                Spacer(minLength: theme.z(6))
                buttons
            }
            VStack(alignment: .leading, spacing: theme.z(2)) {
                HStack(spacing: theme.z(8)) {
                    icon
                    titleText
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: theme.z(6))
                    buttons
                }
                command(narrow: true)
                    .padding(.leading, theme.z(24))
            }
            .padding(.vertical, theme.z(5))
        }
    }

    private var icon: some View {
        Image(systemName: symbol)
            .font(theme.font(size: 12))
            .foregroundStyle(theme.warning)
            .frame(width: theme.z(16))
    }

    private var titleText: some View {
        Text(title)
            .font(theme.font(size: 12.5, weight: .medium))
            .foregroundStyle(theme.textPrimary)
    }

    /// "Sign in with [gh auth login] in Terminal". In the narrow layout it takes the width it is given: the chip
    /// shortens in the middle (its tooltip and a click still copy the whole command) rather than running past the bar.
    private func command(narrow: Bool) -> some View {
        HStack(spacing: theme.z(5)) {
            Text(lead).fixedSize()
            CodeChip(code)
            if let trail { Text(trail).fixedSize() }
        }
        .font(theme.font(size: 12))
        .foregroundStyle(theme.textTertiary)
        .lineLimit(1)
        .fixedSize(horizontal: !narrow, vertical: !narrow)
    }

    @ViewBuilder private var buttons: some View {
        IconButton("arrow.clockwise", help: "Check again", size: 24) {
            Task { await controller.refresh(force: true) }
        }
        IconButton("xmark", help: "Hide for this session", size: 24) { controller.isDismissed = true }
    }
}

private struct FailedRow: View {
    let controller: GitHubPullRequestController
    let message: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(8)) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.warning)
                .frame(width: theme.z(16))
            Text("Could not check for a pull request: \(message)")
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .help(message)
            Spacer(minLength: theme.z(6))
            BarButton(title: "Try again", symbol: nil, busy: controller.isRefreshing, help: "Ask GitHub again") {
                Task { await controller.refresh(force: true) }
            }
            IconButton("xmark", help: "Hide for this session", size: 24) { controller.isDismissed = true }
        }
    }
}

/// A branch row: the name, a detail and a control on one line, or in a narrow pane the name on its own line and the
/// detail and the control under it.
private struct NarrowBarRow<Leading: View, Detail: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let detail: Detail
    @ViewBuilder let trailing: Trailing
    @Environment(\.theme) private var theme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.z(8)) {
                leading
                detail
                    .frame(minWidth: 0, idealWidth: theme.z(90), maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(-1)
                trailing
            }
            VStack(alignment: .leading, spacing: theme.z(4)) {
                leading
                HStack(spacing: theme.z(8)) {
                    detail
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, theme.z(22))
                    trailing
                }
            }
            .padding(.vertical, theme.z(6))
        }
    }
}

/// The pull request's "..." menu, in the app's own menu popover: Open on GitHub, Fix failing checks, Merge when ready,
/// the auto-archive switch and Refresh.
struct PullRequestMenu: View {
    @Bindable var controller: GitHubPullRequestController
    let pr: GitHubPullRequest
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { label }
            .buttonStyle(.plain)
            .fixedSize()
            .help("Pull request actions")
            .accessibilityLabel("Pull request actions")
            .appMenu(isPresented: $open, width: 290) { Self.sections(controller: controller, pr: pr, openURL: openURL) }
    }

    static func sections(controller: GitHubPullRequestController, pr: GitHubPullRequest, openURL: OpenURLAction) -> [AppMenuSection] {
        let merge = pr.autoMergeEnabled
            ? AppMenuItem(id: "merge", title: "Turn off auto-merge", symbol: "arrow.triangle.merge",
                          enabled: !controller.busy.contains(.merging)) { Task { await controller.disableAutoMerge() } }
            : AppMenuItem(id: "merge", title: "Merge when ready\u{2026}", symbol: "arrow.triangle.merge",
                          enabled: pr.isOpen && !pr.isDraft && !controller.busy.contains(.merging)) { Task { await controller.requestMerge() } }
        return [
            AppMenuSection(id: "open", items: [
                AppMenuItem(id: "github", title: "Open on GitHub", symbol: "arrow.up.right.square",
                            enabled: controller.pullRequestURL != nil) { if let url = controller.pullRequestURL { openURL(url) } },
            ]),
            AppMenuSection(id: "act", items: [
                AppMenuItem(id: "fix", title: "Fix failing checks", symbol: "wrench.and.screwdriver",
                            enabled: pr.isOpen && !pr.failingChecks.isEmpty && !controller.busy.contains(.fixing)) {
                    Task { await controller.fixFailingChecks() }
                },
                merge,
            ]),
            AppMenuSection(id: "archive", items: [
                AppMenuItem(id: "archive", title: "Archive session after merge", symbol: "archivebox",
                            mark: .toggle(controller.autoArchive)) { controller.autoArchive.toggle() },
            ]),
            AppMenuSection(id: "refresh", items: [
                AppMenuItem(id: "refresh", title: "Refresh", symbol: "arrow.clockwise") { Task { await controller.refresh(force: true) } },
            ]),
        ]
    }

    private var label: some View {
        Image(systemName: "ellipsis")
            .font(theme.font(size: 13, weight: .medium))
            .foregroundStyle(theme.textSecondary)
            .frame(width: theme.z(26), height: theme.z(26))
            .contentShape(Rectangle())
    }
}

// MARK: Pieces

private struct BranchName: View {
    let name: String
    @Environment(\.theme) private var theme

    init(_ name: String) { self.name = name }

    var body: some View {
        HStack(spacing: theme.z(6)) {
            Image(systemName: "arrow.triangle.branch")
                .font(theme.font(size: 12, weight: .medium))
                .foregroundStyle(theme.textSecondary)
                .frame(width: theme.z(16))
            Text(name)
                .font(theme.font(size: 12.5, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .layoutPriority(1)
    }
}

/// A command to type, in a monospaced chip; click to copy it.
private struct CodeChip: View {
    let code: String
    @Environment(\.theme) private var theme
    @State private var copied = false

    init(_ code: String) { self.code = code }

    var body: some View {
        Button {
            copyToPasteboard(code)
            copied = true
        } label: {
            Text(code)
                .font(theme.font(size: 11.5, design: .monospaced))
                .truncationMode(.middle)
                .foregroundStyle(theme.inlineCodeText)
                .padding(.horizontal, theme.z(5))
                .padding(.vertical, theme.z(1.5))
                .background(RoundedRectangle(cornerRadius: theme.z(4), style: .continuous).fill(theme.inlineCodeBackground))
        }
        .buttonStyle(.plain)
        .help(copied ? "Copied" : "Copy \(code)")
    }
}

private struct StateBadge: View {
    let text: String
    let tint: Color
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text)
            .font(theme.font(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, theme.z(6))
            .padding(.vertical, theme.z(2))
            .background(Capsule().fill(tint.opacity(0.14)))
    }
}

/// A small bordered button that fits the bar's height.
private struct BarButton: View {
    let title: String
    let symbol: String?
    var busy = false
    /// The symbol alone (the title goes in the tooltip and the accessibility label).
    var iconOnly = false
    let help: String
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.z(5)) {
                if busy {
                    Spinner(size: 10)
                } else if let symbol {
                    Image(systemName: symbol).font(theme.font(size: 10.5, weight: .semibold))
                }
                if !iconOnly || symbol == nil {
                    Text(title).font(theme.font(size: 12, weight: .medium))
                }
            }
            .foregroundStyle(hovering ? theme.textPrimary : theme.textSecondary)
            .padding(.horizontal, theme.z(8))
            .frame(height: theme.z(24))
            .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).fill(hovering ? theme.elevatedHover : .clear))
            .overlay(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { hovering = $0 }
        .help(iconOnly ? "\(title): \(help)" : help)
        .accessibilityLabel(title)
        .fixedSize()
    }
}

/// The accent button at the bar's height.
private struct SmallPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(theme.font(size: 12, weight: .medium))
                .foregroundStyle(theme.onAccent)
                .padding(.horizontal, theme.z(9))
                .frame(height: theme.z(24))
                .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).fill(theme.accent)
                    .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4))
                .contentShape(Rectangle())
                .fixedSize()
        }
    }
}

/// A line under the bar after an action: what worked or what failed, with a close button.
private struct MessageLine: View {
    let symbol: String
    let tint: Color
    let text: String
    let onClose: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: theme.z(8)) {
            Image(systemName: symbol)
                .font(theme.font(size: 11))
                .foregroundStyle(tint)
                .frame(width: theme.z(16))
                .padding(.top, theme.z(1))
            Text(text)
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .selectableText()
            IconButton("xmark", help: "Dismiss", size: 20, action: onClose)
        }
        .padding(.leading, theme.z(12))
        .padding(.trailing, theme.z(6))
        .padding(.vertical, theme.z(6))
    }
}

enum GitHubColors {
    /// Green open, grey draft, purple merged, red closed (the colours GitHub uses).
    static func state(_ pr: GitHubPullRequest, _ theme: Theme) -> Color {
        switch pr.state {
        case .open: pr.isDraft ? theme.textTertiary : theme.success
        case .merged: theme.isDark ? Color(hex: 0xA371F7) : Color(hex: 0x8250DF)
        case .closed: theme.danger
        }
    }

    static func review(_ decision: GitHubPullRequest.ReviewDecision, _ theme: Theme) -> Color {
        switch decision {
        case .approved: theme.success
        case .changesRequested: theme.danger
        case .reviewRequired: theme.textTertiary
        }
    }
}
