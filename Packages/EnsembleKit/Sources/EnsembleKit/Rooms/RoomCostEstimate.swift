import Foundation

/// What a model costs per million tokens, in US dollars.
public struct ModelTokenPrice: Hashable, Sendable {
    public var inputPerMillion: Double
    public var outputPerMillion: Double

    public init(inputPerMillion: Double, outputPerMillion: Double) {
        self.inputPerMillion = inputPerMillion
        self.outputPerMillion = outputPerMillion
    }
}

/// The cost line under the agent list of a new room: what the picked models cost, as far as that is known.
///
/// Dollars are shown only for agents billed to an API key whose model has a price, and are worked out from that price
/// and the tokens a typical task in the room's mode uses. Agents on a plan say so, agents on this Mac say so, and an
/// agent whose billing or price is not known adds nothing: a room of only such agents has no line at all.
public enum RoomCostEstimate {
    /// Tokens one agent reads and writes in a typical task, as a low and a high case.
    public struct TokenBudget: Equatable, Sendable {
        public var lowInput: Double
        public var lowOutput: Double
        public var highInput: Double
        public var highOutput: Double

        func scaled(by factor: Double) -> TokenBudget {
            TokenBudget(lowInput: lowInput * factor, lowOutput: lowOutput * factor, highInput: highInput * factor,
                        highOutput: highOutput * factor)
        }
    }

    /// The token sizes of a typical task per agent, by mode. They are the app's own rough sizes, set so that a model
    /// priced at $3 in and $15 out per million tokens gets the dollar ranges this line printed for every model before
    /// it read prices. A debate uses its budget once per round.
    public static func budget(mode: RoomMode, debateRounds: Int = 1) -> TokenBudget {
        switch mode {
        case .solo: TokenBudget(lowInput: 20_000, lowOutput: 1_500, highInput: 80_000, highOutput: 4_000)
        case .debate:
            TokenBudget(lowInput: 10_000, lowOutput: 700, highInput: 35_000, highOutput: 2_300).scaled(by: Double(max(1, debateRounds)))
        case .team: TokenBudget(lowInput: 45_000, lowOutput: 3_000, highInput: 160_000, highOutput: 11_000)
        case .compete: TokenBudget(lowInput: 50_000, lowOutput: 3_300, highInput: 175_000, highOutput: 11_700)
        case .roundTable: TokenBudget(lowInput: 38_000, lowOutput: 2_400, highInput: 135_000, highOutput: 9_700)
        }
    }

    /// How one agent's model is paid for, as far as it is known.
    public enum AgentCost: Equatable, Sendable {
        /// Billed per token to an API key, at a known price.
        case apiKey(ModelTokenPrice)
        /// Part of a plan the user pays for anyway; `providerID` tells plans apart.
        case subscription(providerID: String)
        /// Runs on this Mac.
        case local
        /// A free model.
        case free
        /// No model picked, billing not known, or an API-key model with no price.
        case unknown
    }

    /// Prices by `ModelBilling.key`, from the engine's priced model list. A model listed without a price (an empty cost
    /// list reads as zero) is left out: its price is not known, which is not the same as free.
    public static func prices(from models: [SafetyCheckModel]) -> [String: ModelTokenPrice] {
        var prices: [String: ModelTokenPrice] = [:]
        for model in models where model.priceKnown && (model.inputCostPerMillion > 0 || model.outputCostPerMillion > 0) {
            prices[ModelBilling.key(for: model.ref)] = ModelTokenPrice(inputPerMillion: model.inputCostPerMillion,
                                                                     outputPerMillion: model.outputCostPerMillion)
        }
        return prices
    }

    /// How `model` is paid for. `billing` is the engine's map (`EngineModelBilling`); a model it does not name, and whose
    /// provider it does not name, is unknown rather than assumed to be on an API key.
    public static func cost(of model: ModelRef?, billing: [String: ModelBilling], prices: [String: ModelTokenPrice]) -> AgentCost {
        guard let model, let kind = billing[ModelBilling.key(for: model)] ?? billing[model.providerID] else { return .unknown }
        switch kind {
        case .subscription: return .subscription(providerID: model.providerID)
        case .local: return .local
        case .free: return .free
        case .apiKey:
            guard let price = prices[ModelBilling.key(for: model)] else { return .unknown }
            return .apiKey(price)
        }
    }

    /// The agents of a room, counted by how they are paid for.
    public struct Summary: Equatable, Sendable {
        /// Agents billed to an API key at a known price, and what a typical task costs for all of them together.
        public var apiAgents = 0
        public var lowUSD = 0.0
        public var highUSD = 0.0
        public var planAgents = 0
        /// How many different plans the plan agents are on.
        public var plans = 0
        public var localAgents = 0
        public var freeAgents = 0
        public var unknownAgents = 0

        public init() {}

        /// True when the line names a dollar amount.
        public var showsDollars: Bool { apiAgents > 0 }

        /// The line, or nil when nothing is known about any agent.
        public var line: String? {
            let known = apiAgents + planAgents + localAgents + freeAgents
            guard known > 0 else { return nil }
            let total = known + unknownAgents
            let estimate = "Est. API cost: \(RoomCostEstimate.rangeText(low: lowUSD, high: highUSD)) for a typical task"
            let plan = plans > 1 ? "your plans" : "your plan"
            // One answer covers every agent: no counts.
            if apiAgents == total { return estimate }
            if planAgents == total { return "Included in \(plan)" }
            if localAgents == total { return "Runs on this Mac, no cost" }
            if freeAgents == total { return "Free models, no cost" }
            var parts: [String] = []
            if apiAgents > 0 { parts.append("\(estimate) (\(Self.count(apiAgents)))") }
            if planAgents > 0 { parts.append("\(Self.count(planAgents)) included in \(plan)") }
            if localAgents > 0 { parts.append("\(Self.count(localAgents)) \(localAgents == 1 ? "runs" : "run") on this Mac, no cost") }
            if freeAgents > 0 { parts.append("\(Self.count(freeAgents)) on \(freeAgents == 1 ? "a free model" : "free models"), no cost") }
            return parts.joined(separator: ". ") + "."
        }

        static func count(_ agents: Int) -> String { agents == 1 ? "1 agent" : "\(agents) agents" }
    }

    /// Counts `agents` by how they are paid for and prices the API-key ones for a typical task in `mode`.
    public static func summary(mode: RoomMode, debateRounds: Int = 1, agents: [AgentCost]) -> Summary {
        let budget = budget(mode: mode, debateRounds: debateRounds)
        var summary = Summary()
        var plans = Set<String>()
        for agent in agents {
            switch agent {
            case .apiKey(let price):
                summary.apiAgents += 1
                summary.lowUSD += (budget.lowInput * price.inputPerMillion + budget.lowOutput * price.outputPerMillion) / 1_000_000
                summary.highUSD += (budget.highInput * price.inputPerMillion + budget.highOutput * price.outputPerMillion) / 1_000_000
            case .subscription(let providerID):
                summary.planAgents += 1
                plans.insert(providerID)
            case .local: summary.localAgents += 1
            case .free: summary.freeAgents += 1
            case .unknown: summary.unknownAgents += 1
            }
        }
        summary.plans = plans.count
        return summary
    }

    /// The summary for a room's agents by their models.
    public static func summary(mode: RoomMode, debateRounds: Int = 1, models: [ModelRef?], billing: [String: ModelBilling],
                               prices: [String: ModelTokenPrice]) -> Summary {
        summary(mode: mode, debateRounds: debateRounds, agents: models.map { cost(of: $0, billing: billing, prices: prices) })
    }

    /// "$0.18 to $0.65", "up to $0.04" when the low end is under a cent, "under $0.01" when the whole range is.
    static func rangeText(low: Double, high: Double) -> String {
        guard high >= 0.01 else { return "under $0.01" }
        let highText = String(format: "$%.2f", high)
        guard low >= 0.01 else { return "up to \(highText)" }
        let lowText = String(format: "$%.2f", low)
        return lowText == highText ? highText : "\(lowText) to \(highText)"
    }
}
