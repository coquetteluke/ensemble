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

    /// One of a plan's limits as the pace check reads it: the window's name (`five_hour`, `seven_day`,
    /// `seven_day_opus`), the share used (0...1) and when it resets.
    public typealias Window = (name: String, utilization: Double, resetsAt: Date?)

    /// The hint for a session on `current` given its plan's limits, or nil when there is nothing to say.
    ///
    /// A plan can keep a limit for one tier ("Weekly Opus limit", `seven_day_opus`). Such a limit only counts for a
    /// session on that tier: a Sonnet session is not told to move because Opus is running out. And a tier whose own
    /// limit is running out or used up is never the answer: the next tier down is offered instead.
    public static func advice(for current: ModelRef?, models: [ModelInfo], windows: [Window], now: Date) -> PlanPaceAdvice? {
        guard let current else { return nil }
        let own = identity(of: current, models: models)
        guard let maker = own.maker else { return nil }
        var warns = false
        var spentTiers: Set<String> = []
        for window in windows {
            let runsOut = PlanPace.project(windowName: window.name, utilization: window.utilization, resetsAt: window.resetsAt,
                                           now: now) != nil
            if let tier = tier(ofWindow: window.name, maker: maker) {
                if runsOut || window.utilization >= 1 { spentTiers.insert(tier) }
                if tier == own.tier, runsOut { warns = true }
            } else if runsOut {
                warns = true
            }
        }
        guard warns else { return nil }
        return lighter(than: current, models: models, skippingTiers: spentTiers)
    }

    /// The tier a limit is kept for ("opus" for `seven_day_opus`), or nil for a limit every model of the plan counts
    /// against. Only the tiers `maker` ranks are read from a window's name.
    static func tier(ofWindow name: String, maker: ModelMaker) -> String? {
        maker.tierRank.first { name.hasSuffix("_" + $0) }
    }

    /// Maker, tier and version of a session's model: as the list has it, else read from the id alone (a model the
    /// engine resolved to an id the list does not carry).
    static func identity(of current: ModelRef, models: [ModelInfo]) -> ModelIdentity {
        let listed = models.first { $0.ref.providerID == current.providerID && $0.ref.id == current.id }
        return ModelCatalog.identity(of: listed ?? ModelInfo(ref: current, name: current.id, providerName: ""))
    }

    /// The lighter model for a session on `current`, picked from `models` (the store's list), or nil. Models of
    /// `skippingTiers` are passed over.
    public static func lighter(than current: ModelRef?, models: [ModelInfo], skippingTiers: Set<String> = []) -> PlanPaceAdvice? {
        guard let current else { return nil }
        let own = identity(of: current, models: models)
        guard let maker = own.maker, let rank = maker.tierRank.firstIndex(of: own.tier) else { return nil }

        var best: (info: ModelInfo, identity: ModelIdentity, rank: Int)?
        for info in models where info.available && info.ref.providerID == current.providerID {
            let identity = ModelCatalog.identity(of: info)
            guard identity.maker == maker, let candidate = maker.tierRank.firstIndex(of: identity.tier), candidate > rank,
                  !skippingTiers.contains(identity.tier) else { continue }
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

    /// True when one of a plan's limit windows will be used up before it resets (`PlanPace.project`). The hint itself
    /// asks `advice(for:models:windows:now:)`, which also knows which limits count for the session's model.
    public static func paceWarns(_ windows: [Window], now: Date) -> Bool {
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

    /// The hint to show for a session given its plan's limits now (`PlanPaceAdvice.advice`): nil unless a limit the
    /// model its next message will use counts against is running out, and a lighter model can be named.
    public func paceAdvice(for session: SessionModel, windows: [PlanPaceAdvice.Window], now: Date = Date()) -> PlanPaceAdvice? {
        PlanPaceAdvice.advice(for: effectiveModel(for: session), models: models, windows: windows, now: now)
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
