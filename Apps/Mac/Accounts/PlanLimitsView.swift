import SwiftUI
import EnsembleKit

/// The session the pace hint acts on, for a view that draws a plan's limits.
struct PlanPaceContext {
    let store: SessionStore
    /// The popover's session, or the selected one where no session is in view.
    let session: SessionModel?
    /// True where no session is in view (the Usage screen, Settings): the button then says which session it changes.
    var namesSession = false
}

/// Claude plan use: one bar per limit window (five-hour, weekly) with the time it resets. Given a `pace` context, the
/// pace hint (a lighter model for the session's next message) shows directly under the row whose pace warning it
/// answers.
struct PlanLimitsView: View {
    @Environment(\.theme) private var theme
    let limits: ClaudePlanLimits?
    var now = Date()
    var pace: PlanPaceContext? = nil
    /// What pressing the hint's button did; it stays until another session is shown.
    @State private var paceOutcome: PlanPaceAdvice.Outcome?

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(8)) {
            if let limits = limits.map({ Self.settled($0, now: now) }) {
                if limits.isLimited {
                    Text(limitedText(limits))
                        .font(theme.font(size: 12, weight: .medium))
                        .foregroundStyle(theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let rows = Self.rows(for: limits)
                let anchor = paceAnchor(rows: rows)
                ForEach(Array(rows.enumerated()), id: \.element.name) { index, row in
                    PlanLimitRow(row: row, now: now)
                    if index == anchor, let pace {
                        PlanPaceSlot(context: pace, plan: .claude, windows: PlanPaceWindows.claude(limits), now: now, outcome: $paceOutcome)
                    }
                }
                Text("Updated \(limits.updated.formatted(date: .omitted, time: .shortened))")
                    .font(theme.font(size: 11))
                    .foregroundStyle(theme.textTertiary)
            } else {
                Text("Plan limits appear after the first Claude reply.")
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textTertiary)
            }
        }
        .onChange(of: pace?.session?.id) { paceOutcome = nil }
    }

    /// The row the pace hint goes under: the first whose own pace warning counts for the session's model (a limit kept
    /// for another tier does not), or the last row while only the result of a pressed button is left to show.
    private func paceAnchor(rows: [Row]) -> Int? {
        guard let pace, let session = pace.session else { return nil }
        let counting = rows.firstIndex { row in
            pace.store.paceAdvice(for: session, windows: [(row.name, row.utilization, row.resetsAt)], now: now) != nil
        }
        if let counting { return counting }
        return paceOutcome != nil && !rows.isEmpty ? rows.count - 1 : nil
    }

    private func limitedText(_ limits: ClaudePlanLimits) -> String {
        guard let reset = limits.resetsAt, !Self.rows(for: limits).contains(where: { $0.resetsAt != nil }) else { return "Limit reached." }
        return PlanLimitRow.resetText(reset, now: now, prefix: "Limit reached. Resets ")
    }

    struct Row: Hashable {
        var name: String
        var utilization: Double
        var resetsAt: Date?
        var status: String?
    }

    /// The limits as they stand at `now`. The engine keeps its last report until a Claude turn sends a new one, so a
    /// window whose reset time has passed is drawn as reset: nothing used and no reset time, and the plan no longer
    /// refuses work once the window that refused it has reset.
    static func settled(_ limits: ClaudePlanLimits, now: Date) -> ClaudePlanLimits {
        var copy = limits
        copy.windows = limits.windows.map { window in
            guard let reset = window.resetsAt, reset <= now else { return window }
            var fresh = window
            fresh.utilization = 0
            fresh.resetsAt = nil
            fresh.status = nil
            return fresh
        }
        let headlineReset = limits.resetsAt ?? limits.windows.first { $0.name == limits.limitType }?.resetsAt
        if let headlineReset, headlineReset <= now {
            copy.status = "allowed"
            copy.utilization = limits.utilization == nil ? nil : 0
            copy.resetsAt = nil
        }
        return copy
    }

    /// The reported windows, five-hour first; the headline window alone when no windows were sent.
    static func rows(for limits: ClaudePlanLimits) -> [Row] {
        var rows = limits.windows.map { Row(name: $0.name, utilization: $0.utilization, resetsAt: $0.resetsAt, status: $0.status) }
        if let type = limits.limitType, !rows.contains(where: { $0.name == type }), let utilization = limits.utilization {
            rows.append(Row(name: type, utilization: utilization, resetsAt: limits.resetsAt, status: limits.status))
        }
        let order = ["five_hour", "seven_day", "seven_day_opus", "seven_day_sonnet"]
        return rows.sorted { (order.firstIndex(of: $0.name) ?? Int.max, $0.name) < (order.firstIndex(of: $1.name) ?? Int.max, $1.name) }
    }

    static func label(for window: String) -> String {
        switch window {
        case "five_hour": "Five-hour limit"
        case "seven_day": "Weekly limit"
        case "seven_day_opus": "Weekly Opus limit"
        case "seven_day_sonnet": "Weekly Sonnet limit"
        default:
            window.split(separator: "_").joined(separator: " ").capitalized(with: nil)
        }
    }
}

struct PlanLimitRow: View {
    @Environment(\.theme) private var theme
    let row: PlanLimitsView.Row
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(4)) {
            HStack {
                Text(PlanLimitsView.label(for: row.name))
                    .font(theme.font(size: 12, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text("\(Int((min(max(row.utilization, 0), 1) * 100).rounded()))% used")
                    .font(theme.font(size: 12).monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.track)
                    Capsule().fill(color).frame(width: proxy.size.width * min(max(row.utilization, 0), 1))
                }
            }
            .frame(height: theme.z(5))
            if let reset = row.resetsAt {
                Text(Self.resetText(reset, now: now, prefix: "Resets "))
                    .font(theme.font(size: 11))
                    .foregroundStyle(theme.textTertiary)
            }
            // Only when the limit would be used up before it resets, at the rate so far in this window.
            if let pace = PlanPace.project(windowName: row.name, utilization: row.utilization, resetsAt: row.resetsAt, now: now) {
                Text("At this pace it runs out \(Self.resetText(pace.runsOutAt, now: now, prefix: "")), "
                     + "\(PlanPace.durationText(pace.shortBy)) before the reset")
                    .font(theme.font(size: 11))
                    .foregroundStyle(theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var color: Color {
        if row.status == "rejected" || row.utilization >= 1 { return theme.danger }
        if row.status == "allowed_warning" || row.utilization >= 0.8 { return theme.warning }
        return theme.accent
    }

    /// "Resets 3:40 PM" today, "Resets Thu 9:00 AM" within a week, "Resets Nov 25" later.
    static func resetText(_ date: Date, now: Date, prefix: String) -> String {
        let calendar = Calendar.current
        let text: String
        if calendar.isDate(date, inSameDayAs: now) {
            text = date.formatted(date: .omitted, time: .shortened)
        } else if date.timeIntervalSince(now) < 6 * 24 * 3600 {
            text = date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        } else {
            text = date.formatted(.dateTime.month(.abbreviated).day())
        }
        return prefix + text
    }
}

/// Plan limits for the usage popover: reads the Claude engine behind the store every 30 seconds while shown.
/// Shows nothing when the app has no Claude engine.
struct ClaudePlanLimitsSection: View {
    @Environment(\.theme) private var theme
    let store: SessionStore
    /// The session the pace hint acts on; nil shows the limits without it.
    var pace: PlanPaceContext? = nil
    @State private var limits: ClaudePlanLimits?

    private var claude: ClaudeCodeEngine? {
        (store.engine as? EngineRouter)?.engine(ClaudeCodeEngine.self) ?? (store.engine as? ClaudeCodeEngine)
    }

    var body: some View {
        if let claude {
            VStack(alignment: .leading, spacing: theme.z(8)) {
                Text("Claude plan")
                    .font(theme.font(size: 12, weight: .semibold))
                    .foregroundStyle(theme.textSecondary)
                PlanLimitsView(limits: limits, pace: pace)
            }
            .task {
                while !Task.isCancelled {
                    limits = await claude.planLimits()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
        }
    }
}
