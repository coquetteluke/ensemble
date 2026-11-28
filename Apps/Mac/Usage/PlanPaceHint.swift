import SwiftUI
import EnsembleKit

/// A plan's limit windows as the pace check reads them.
@MainActor
enum PlanPaceWindows {
    typealias Window = PlanPaceAdvice.Window

    /// The Claude plan's rows, the same ones `PlanLimitsView` draws.
    static func claude(_ limits: ClaudePlanLimits?) -> [Window] {
        guard let limits else { return [] }
        return PlanLimitsView.rows(for: limits).map { ($0.name, $0.utilization, $0.resetsAt) }
    }

    /// The Google AI plan's bars for the group of the session's model (every group when the model has none), the same
    /// ones `GooglePlanLimitsView` draws.
    static func google(_ status: AntigravityPlanStatus?, modelID: String?) -> [Window] {
        guard let usage = status?.usage else { return [] }
        let groups = modelID.flatMap { usage.group(forModel: $0) }.map { [$0] } ?? usage.groups
        return groups.flatMap(\.buckets).filter { !$0.disabled && $0.remainingFraction != nil }.map { bucket in
            let row = GooglePlanLimitsView.row(bucket)
            return (row.name, row.utilization, row.resetsAt)
        }
    }
}

extension View {
    /// Adds the pace hint under a plan's limits: while one of them will be used up before it resets, the next lighter
    /// model of the session's plan and a button that makes the session's next message use it.
    func planPaceHint(store: SessionStore, session: SessionModel?, plan: SubscriptionPlan, snapshot: PlanUsageSnapshot? = nil,
                      namesSession: Bool = false) -> some View {
        modifier(PlanPaceHintModifier(store: store, session: session, plan: plan, snapshot: snapshot, namesSession: namesSession))
    }
}

/// Puts `PlanPaceOffer` under the plan's limits when all of this holds: the session runs on this plan, a limit its
/// model counts against shows the pace warning, and a lighter model of the same provider can be named
/// (`PlanPaceAdvice.advice`). Otherwise the limits stand alone, unchanged.
private struct PlanPaceHintModifier: ViewModifier {
    let store: SessionStore
    /// The session the button acts on: the popover's session, or the selected one on the Usage screen.
    let session: SessionModel?
    let plan: SubscriptionPlan
    /// Snapshots pass fixed plan data; the app reads the engines.
    let snapshot: PlanUsageSnapshot?
    /// On the Usage screen no session is in view, so the button says which one it changes.
    let namesSession: Bool

    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    /// The plan's limits as last read from the engine, and when.
    @State private var claudeLimits: ClaudePlanLimits?
    @State private var googleStatus: AntigravityPlanStatus?
    @State private var readAt = Date()
    @State private var outcome: PlanPaceAdvice.Outcome?

    func body(content: Content) -> some View {
        let now = snapshot?.now ?? readAt
        let warns = PlanPaceAdvice.paceWarns(windowsNow, now: now)
        VStack(alignment: .leading, spacing: theme.z(8)) {
            content
            if let session, PlanEngines.plan(of: session, store: store) == plan {
                let display = PlanPaceDisplay.of(advice: store.paceAdvice(for: session, windows: windowsNow, now: now),
                                                 outcome: outcome, limitWarns: warns,
                                                 nextModelName: store.modelName(store.effectiveModel(for: session)))
                if display != .nothing {
                    PlanPaceHintContent(display: display, sessionTitle: namesSession ? session.title : nil) { advice in
                        outcome = await store.usePaceAdvice(advice, for: session.id)
                    }
                }
            }
        }
        .task(id: session?.id) {
            outcome = nil
            await watch()
        }
        // Once no limit warns, what the button did is over: a later warning starts from a fresh offer.
        .onChange(of: warns) { if !warns { outcome = nil } }
    }

    /// The plan's limits now. Which of them count for the session's model is the kit's call (`PlanPaceAdvice.advice`).
    private var windowsNow: [PlanPaceAdvice.Window] {
        let claude = snapshot.map(\.claude) ?? claudeLimits
        let google = snapshot.map(\.google) ?? googleStatus
        switch plan {
        case .claude: return PlanPaceWindows.claude(claude)
        case .googleAI: return PlanPaceWindows.google(google, modelID: session?.info.model?.id)
        }
    }

    /// Reads the plan's limits while shown, as often as the bars above do. Both readings are the engines' cached ones.
    private func watch() async {
        guard snapshot == nil, !isSnapshot, session != nil else { return }
        while !Task.isCancelled {
            switch plan {
            case .claude: claudeLimits = await PlanEngines.claude(store)?.planLimits()
            case .googleAI: googleStatus = await PlanEngines.google(store)?.planStatus()
            }
            readAt = Date()
            try? await Task.sleep(for: .seconds(plan == .claude ? 30 : 60))
        }
    }
}

/// The pace hint inside a plan's limits (`PlanLimitsView`), under the row it answers: the result of a pressed button,
/// or the offer while a limit the session's model counts against is running out and a lighter model can be named.
/// Nothing for a session on another plan.
struct PlanPaceSlot: View {
    let context: PlanPaceContext
    let plan: SubscriptionPlan
    let windows: [PlanPaceAdvice.Window]
    let now: Date
    @Binding var outcome: PlanPaceAdvice.Outcome?

    var body: some View {
        let warns = PlanPaceAdvice.paceWarns(windows, now: now)
        Group {
            if let session = context.session, PlanEngines.plan(of: session, store: context.store) == plan {
                let store = context.store
                let display = PlanPaceDisplay.of(advice: store.paceAdvice(for: session, windows: windows, now: now),
                                                 outcome: outcome, limitWarns: warns,
                                                 nextModelName: store.modelName(store.effectiveModel(for: session)))
                if display != .nothing {
                    PlanPaceHintContent(display: display, sessionTitle: context.namesSession ? session.title : nil) { advice in
                        outcome = await store.usePaceAdvice(advice, for: session.id)
                    }
                }
            }
        }
        // Once no limit warns, what the button did is over: a later warning starts from a fresh offer. Also on appearing:
        // when the warning row stops warning, the slot moves to the last row and starts there with no warning.
        .onChange(of: warns, initial: true) { if !warns { outcome = nil } }
    }
}

/// The offer (with its failure line after a press that could not change the model) or the result.
struct PlanPaceHintContent: View {
    let display: PlanPaceDisplay
    var sessionTitle: String?
    let onUse: (PlanPaceAdvice) async -> Void

    var body: some View {
        switch display {
        case .nothing:
            EmptyView()
        case .offer(let advice, let afterFailure):
            PlanPaceOffer(advice: advice, sessionTitle: sessionTitle, afterFailure: afterFailure) { await onUse(advice) }
        case .result(let name):
            PlanPaceResult(outcome: .nextMessageUses(name))
        }
    }
}

/// "Lighter model: Sonnet 5.5" and the button that makes the next message use it. Side by side when there is room,
/// the button under the line in the narrow usage popover. There a long model name wraps and a long button title is
/// cut, so neither runs past the popover's edge.
struct PlanPaceOffer: View {
    let advice: PlanPaceAdvice
    /// The session's title when the button has to name it (the Usage screen).
    var sessionTitle: String?
    /// The last press could not change the model: a line says so and the button tries again.
    var afterFailure = false
    let onUse: () async -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(4)) {
            if afterFailure, !busy {
                PlanPaceResult(outcome: .failed)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: theme.z(10)) {
                    line(wraps: false)
                    Spacer(minLength: 0)
                    button(shrinks: false)
                }
                VStack(alignment: .leading, spacing: theme.z(6)) {
                    line(wraps: true)
                    button(shrinks: true)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func line(wraps: Bool) -> some View {
        let text = Text(advice.line)
            .font(theme.font(size: 11.5))
            .foregroundStyle(theme.textSecondary)
        if wraps {
            text.lineLimit(2).fixedSize(horizontal: false, vertical: true)
        } else {
            text.lineLimit(1).fixedSize()
        }
    }

    private var title: String {
        if afterFailure { return "Try again" }
        guard let sessionTitle, !sessionTitle.isEmpty else { return "Use for next message" }
        return "Use for next message in \(Self.shortened(sessionTitle))"
    }

    /// A long session title is cut so the button stays one line.
    static func shortened(_ title: String, limit: Int = 36) -> String {
        title.count > limit ? String(title.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "\u{2026}" : title
    }

    private func button(shrinks: Bool) -> some View {
        Button {
            guard !busy else { return }
            busy = true
            Task {
                await onUse()
                busy = false
            }
        } label: {
            Text(title)
                .font(theme.font(size: 11.5, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: !shrinks, vertical: true)
                .padding(.horizontal, theme.z(9))
                .frame(height: theme.z(24))
                .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).fill(hovering ? theme.elevatedHover : theme.elevated))
                .overlay(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .opacity(busy ? 0.55 : 1)
        .onHover { hovering = $0 }
        .help(afterFailure ? "Make this session's next message use \(advice.name)"
                           : "\(advice.name) uses the plan more slowly. This session's next message runs on it.")
        .accessibilityLabel(afterFailure ? "Try again to use \(advice.name) for the next message" : title)
        .accessibilityHint("\(advice.name) uses the plan more slowly.")
    }
}

/// Every state of the pace hint for snapshots: the offer with room (the Usage screen, naming the session), the offer in
/// the usage popover's width, the result once the button worked, and the offer again after a press that failed.
struct PlanPaceHintSamples: View {
    @Environment(\.theme) private var theme
    private let advice = PlanPaceAdvice(model: ModelRef(providerID: "claude-code", id: "sonnet"), name: "Sonnet 5.5")
    private let longName = PlanPaceAdvice(model: ModelRef(providerID: "antigravity", id: "claude-sonnet-4-6-thinking"),
                                          name: "Claude Sonnet 4.6 (Thinking)")
    private let longTitle = "Rewrite the importer so that it reads every older file format too"

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(14)) {
            sample("On the Usage screen") {
                PlanPaceOffer(advice: advice, sessionTitle: "Build the context panel") {}
            }
            sample("A long session title") {
                PlanPaceOffer(advice: advice, sessionTitle: longTitle) {}
            }
            sample("In the usage popover") {
                popoverWidth { PlanPaceOffer(advice: advice) {} }
            }
            sample("A long model name in the usage popover") {
                popoverWidth { PlanPaceOffer(advice: longName) {} }
            }
            sample("A long model name and a session title in the same width") {
                popoverWidth { PlanPaceOffer(advice: longName, sessionTitle: longTitle) {} }
            }
            sample("After the button") {
                PlanPaceResult(outcome: .nextMessageUses("Sonnet 5.5"))
            }
            sample("When the model could not be changed: the offer stays, to try again") {
                PlanPaceOffer(advice: advice, afterFailure: true) {}
            }
            sample("The same in the usage popover") {
                popoverWidth { PlanPaceOffer(advice: advice, afterFailure: true) {} }
            }
        }
        .padding(theme.z(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.popover)
    }

    /// The width the usage popover gives its content, drawn as a hairline box so anything past the edge shows.
    private func popoverWidth<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(width: theme.z(208), alignment: .leading)
            .overlay(Rectangle().strokeBorder(theme.border, lineWidth: 1))
    }

    private func sample<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            Text(title)
                .font(theme.font(size: 11))
                .foregroundStyle(theme.textTertiary)
            content()
        }
    }
}

/// What the button did, in place of the offer.
struct PlanPaceResult: View {
    let outcome: PlanPaceAdvice.Outcome
    @Environment(\.theme) private var theme

    var body: some View {
        switch outcome {
        case .nextMessageUses(let name):
            HStack(spacing: theme.z(5)) {
                Image(systemName: "checkmark")
                    .font(theme.font(size: 10, weight: .semibold))
                    .foregroundStyle(theme.success)
                Text("Next message uses \(name)")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        case .failed:
            Text("Could not change the model")
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.danger)
        }
    }
}
