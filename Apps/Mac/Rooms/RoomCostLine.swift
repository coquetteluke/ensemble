import SwiftUI
import EnsembleKit

/// The cost line at the foot of the new room page (`RoomCostEstimate`): dollars for agents on API keys with a known
/// price, "Included in your plan" or "Runs on this Mac, no cost" where that is who runs them. Draws nothing when
/// nothing is known about any agent.
struct RoomCostLine: View {
    let summary: RoomCostEstimate.Summary
    @Environment(\.theme) private var theme

    var body: some View {
        if let line = summary.line {
            HStack(alignment: .firstTextBaseline, spacing: theme.z(6)) {
                Image(systemName: symbol)
                    .font(theme.font(size: 11))
                    .foregroundStyle(theme.accentSecondary)
                    .frame(width: theme.z(14))
                Text(line)
                    .font(theme.font(size: 11.5).monospacedDigit())
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help(summary.showsDollars
                ? "From each model's price per million tokens and the tokens a typical task in this mode uses. A long task costs more."
                : "")
            .accessibilityElement(children: .combine)
            .accessibilityLabel(line)
        }
    }

    private var symbol: String {
        if summary.showsDollars { return "chart.bar" }
        let onThisMacOnly = summary.localAgents > 0 && summary.planAgents == 0 && summary.freeAgents == 0
        return onThisMacOnly ? "laptopcomputer" : "checkmark.circle"
    }
}
