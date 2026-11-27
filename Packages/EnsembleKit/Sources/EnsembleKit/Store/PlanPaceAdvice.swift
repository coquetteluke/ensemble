import Foundation

/// A lighter model to move to when a plan limit will be used up before it resets (`PlanPace`): the next tier down
/// from the model the session runs, by the same maker and through the same provider. Same provider means the same
/// plan and the same engine, so the session carries on as it is and only uses the plan more slowly.
///
/// Nothing is suggested when that cannot be said for sure: the session's model has no tier the catalog knows, it is
/// already the lightest tier, or the provider lists no lighter model that can run now. A model on this Mac or a free
/// model is never suggested here, because the model list does not say whether such a model can use tools.
public struct PlanPaceAdvice: Equatable, Sendable {
    public var model: ModelRef
    /// The model's name as the model list has it ("Sonnet 5.5").
    public var name: String

    public init(model: ModelRef, name: String) {
        self.model = model
        self.name = name
    }

    /// The hint under a plan's limits.
    public var line: String { "Lighter model: \(name)" }

    /// The lighter model for a session on `current`, picked from `models` (the store's list), or nil.
    public static func lighter(than current: ModelRef?, models: [ModelInfo]) -> PlanPaceAdvice? {
        guard let current else { return nil }
        let listed = models.first { $0.ref.providerID == current.providerID && $0.ref.id == current.id }
        let own = ModelCatalog.identity(of: listed ?? ModelInfo(ref: current, name: current.id, providerName: ""))
        guard let maker = own.maker, let rank = maker.tierRank.firstIndex(of: own.tier) else { return nil }

        var best: (info: ModelInfo, identity: ModelIdentity, rank: Int)?
        for info in models where info.available && info.ref.providerID == current.providerID {
            let identity = ModelCatalog.identity(of: info)
            guard identity.maker == maker, let candidate = maker.tierRank.firstIndex(of: identity.tier), candidate > rank else { continue }
            guard let held = best else {
                best = (info, identity, candidate)
                continue
            }
            // The nearest tier down; within it the newest version; a plain id before a tagged one ("preview").
            if candidate != held.rank {
                if candidate < held.rank { best = (info, identity, candidate) }
            } else if identity.version != held.identity.version {
                if ModelCatalog.isNewer(identity.version, than: held.identity.version) { best = (info, identity, candidate) }
            } else if held.identity.tagged && !identity.tagged {
                best = (info, identity, candidate)
            }
        }
        return best.map { PlanPaceAdvice(model: $0.info.ref, name: $0.info.name) }
    }

    /// True when one of a plan's limit windows will be used up before it resets (`PlanPace.project`): when the hint shows.
    public static func paceWarns(_ windows: [(name: String, utilization: Double, resetsAt: Date?)], now: Date) -> Bool {
        windows.contains { PlanPace.project(windowName: $0.name, utilization: $0.utilization, resetsAt: $0.resetsAt, now: now) != nil }
    }

    /// What pressing the hint's button did.
    public enum Outcome: Equatable, Sendable {
        /// The session's next message runs on the lighter model (it switched now, or the switch is staged).
        case nextMessageUses(String)
        /// The model could not be changed (`SessionStore.lastError` says why).
        case failed
    }
}

extension SessionStore {
    /// The lighter model to offer for a session whose plan is running out: lighter than the model its next message
    /// will use (a staged model counts).
    public func paceAdvice(for session: SessionModel) -> PlanPaceAdvice? {
        PlanPaceAdvice.lighter(than: effectiveModel(for: session), models: models)
    }

    /// Makes the session's next message use the hint's model, through `changeModel` like every other model pick: an idle
    /// session switches now, a working one with its next message.
    public func usePaceAdvice(_ advice: PlanPaceAdvice, for sessionID: String) async -> PlanPaceAdvice.Outcome {
        switch await changeModel(advice.model, for: sessionID) {
        case .switched, .stagedForNextMessage:
            return .nextMessageUses(advice.name)
        case .restarted(_, let replacement):
            // The same provider never needs another engine, so this is not expected; the store has already opened the
            // session that replaced the empty one.
            select(replacement)
            return .nextMessageUses(advice.name)
        case .needsNewSession, .failed:
            return .failed
        }
    }
}
