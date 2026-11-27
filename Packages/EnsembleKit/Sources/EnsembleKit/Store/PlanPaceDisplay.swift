import Foundation

/// What the pace hint under a plan's limits shows, from the offer for the session now and what the last press of its
/// button did.
public enum PlanPaceDisplay: Equatable, Sendable {
    case nothing
    /// The lighter model and its button. `afterFailure`: the last press could not change the model; the button tries
    /// again.
    case offer(PlanPaceAdvice, afterFailure: Bool)
    /// "Next message uses Sonnet 5.5", after the button worked.
    case result(name: String)

    /// - Parameters:
    ///   - advice: the offer for the session now (`SessionStore.paceAdvice(for:windows:now:)`).
    ///   - outcome: what the last press of the button did, nil when it was not pressed.
    ///   - limitWarns: a limit of the plan still runs out before it resets (`PlanPaceAdvice.paceWarns`).
    ///   - nextModelName: the name of the model the session's next message uses.
    ///
    /// The result stays only while it is true and still matters: while a limit warns and the next message still uses
    /// the model the button picked. A failed press leaves the offer up with its button, to try again.
    public static func of(advice: PlanPaceAdvice?, outcome: PlanPaceAdvice.Outcome?, limitWarns: Bool,
                          nextModelName: String?) -> PlanPaceDisplay {
        if case .nextMessageUses(let name) = outcome, limitWarns, name == nextModelName { return .result(name: name) }
        guard let advice else { return .nothing }
        return .offer(advice, afterFailure: outcome == .failed)
    }
}
