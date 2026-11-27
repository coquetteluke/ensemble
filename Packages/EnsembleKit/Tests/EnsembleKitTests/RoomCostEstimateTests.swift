import Foundation
import Testing
@testable import EnsembleKit

@Suite struct RoomCostEstimateTests {
    let opus = ModelRef(providerID: "anthropic", id: "claude-opus-5-5")
    let mini = ModelRef(providerID: "openai", id: "gpt-5.5-mini")
    let planOpus = ModelRef(providerID: "claude-code", id: "claude-opus-5-5")
    let gemini = ModelRef(providerID: "antigravity", id: "gemini-3-pro")
    let qwen = ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b")
    let freeModel = ModelRef(providerID: "opencode", id: "big-pickle")
    let unpriced = ModelRef(providerID: "claude-code-api", id: "claude-sonnet-5")
    let unlisted = ModelRef(providerID: "somewhere", id: "model-x")

    var billing: [String: ModelBilling] {
        ["anthropic": .apiKey, "openai": .apiKey, "claude-code": .subscription, "antigravity": .subscription, "ollama": .local,
         "opencode/big-pickle": .free, "claude-code-api": .apiKey]
    }

    var prices: [String: ModelTokenPrice] {
        ["anthropic/claude-opus-5-5": ModelTokenPrice(inputPerMillion: 10, outputPerMillion: 50),
         "openai/gpt-5.5-mini": ModelTokenPrice(inputPerMillion: 0.25, outputPerMillion: 2)]
    }

    func line(_ mode: RoomMode, _ models: [ModelRef?], rounds: Int = 3) -> String? {
        RoomCostEstimate.summary(mode: mode, debateRounds: rounds, models: models, billing: billing, prices: prices).line
    }

    @Test func dollarsComeFromEachModelsOwnPrice() {
        // Team, per agent: 45,000 in and 3,000 out at the low end, 160,000 in and 11,000 out at the high end.
        // Opus at $10 and $50: 0.45 + 0.15 = $0.60 to 1.60 + 0.55 = $2.15.
        #expect(line(.team, [opus, opus]) == "Est. API cost: $1.20 to $4.30 for a typical task")
        // The mini at $0.25 and $2: $0.01725 to $0.062 each, so two cost $0.03 to $0.12.
        #expect(line(.team, [mini, mini]) == "Est. API cost: $0.03 to $0.12 for a typical task")
        // One of each: the sum of the two, not twice one of them.
        #expect(line(.team, [opus, mini]) == "Est. API cost: $0.62 to $2.21 for a typical task")
        let summary = RoomCostEstimate.summary(mode: .team, models: [opus, mini], billing: billing, prices: prices)
        #expect(summary.apiAgents == 2)
        #expect(abs(summary.lowUSD - 0.61725) < 0.000001)
        #expect(abs(summary.highUSD - 2.212) < 0.000001)
        #expect(summary.showsDollars)
    }

    @Test func aRoomOnAPlanSaysSoAndShowsNoDollars() {
        #expect(line(.team, [planOpus, planOpus, planOpus]) == "Included in your plan")
        #expect(line(.debate, [planOpus, gemini]) == "Included in your plans", "two different plans")
        #expect(line(.solo, [gemini]) == "Included in your plan")
        let summary = RoomCostEstimate.summary(mode: .team, models: [planOpus, gemini], billing: billing, prices: prices)
        #expect(!summary.showsDollars)
        #expect(summary.lowUSD == 0)
        #expect(summary.highUSD == 0)
        #expect(summary.plans == 2)
    }

    @Test func aRoomOnThisMacSaysSoAndFreeModelsToo() {
        #expect(line(.team, [qwen, qwen]) == "Runs on this Mac, no cost")
        #expect(line(.compete, [freeModel, freeModel]) == "Free models, no cost")
        #expect(RoomCostEstimate.summary(mode: .team, models: [qwen], billing: billing, prices: prices).showsDollars == false)
    }

    @Test func nothingIsShownWhenNothingIsKnown() {
        #expect(line(.team, [unlisted, unlisted]) == nil, "a provider the billing map does not name")
        #expect(line(.team, [unpriced, unpriced]) == nil, "an API-key model without a price gets no made-up dollars")
        #expect(line(.team, [nil, nil]) == nil, "no model picked yet")
        #expect(line(.team, []) == nil)
        #expect(RoomCostEstimate.summary(mode: .team, models: [opus, opus], billing: [:], prices: prices).line == nil,
                "before the engine said who pays")
    }

    @Test func aMixedRoomCountsEachKindAndSaysNothingAboutTheUnknown() {
        #expect(line(.team, [opus, planOpus, qwen])
            == "Est. API cost: $0.60 to $2.15 for a typical task (1 agent). 1 agent included in your plan. 1 agent runs on this Mac, no cost.")
        #expect(line(.team, [planOpus, gemini, qwen, qwen])
            == "2 agents included in your plans. 2 agents run on this Mac, no cost.")
        #expect(line(.team, [freeModel, planOpus]) == "1 agent included in your plan. 1 agent on a free model, no cost.")
        #expect(line(.team, [freeModel, freeModel, qwen]) == "1 agent runs on this Mac, no cost. 2 agents on free models, no cost.")
        // The unknown agent adds nothing, and the others are counted so the line does not speak for it.
        #expect(line(.team, [planOpus, unpriced]) == "1 agent included in your plan.")
        #expect(line(.team, [opus, unlisted, nil]) == "Est. API cost: $0.60 to $2.15 for a typical task (1 agent).")
        let summary = RoomCostEstimate.summary(mode: .team, models: [opus, unlisted, nil], billing: billing, prices: prices)
        #expect(summary.unknownAgents == 2)
    }

    @Test func aDebateCostsItsBudgetOncePerRound() {
        // Debate, per agent and round: 10,000 in and 700 out to 35,000 in and 2,300 out. Opus: $0.135 to $0.465.
        #expect(line(.debate, [opus, opus], rounds: 1) == "Est. API cost: $0.27 to $0.93 for a typical task")
        #expect(line(.debate, [opus, opus], rounds: 4) == "Est. API cost: $1.08 to $3.72 for a typical task")
        #expect(line(.debate, [opus, opus], rounds: 0) == line(.debate, [opus, opus], rounds: 1))
        // Rounds only count in a debate.
        #expect(line(.team, [opus], rounds: 9) == line(.team, [opus], rounds: 1))
    }

    @Test func everyModeHasItsOwnBudget() {
        var seen = Set<String>()
        for mode in RoomMode.allCases {
            let budget = RoomCostEstimate.budget(mode: mode)
            #expect(budget.lowInput > 0 && budget.lowOutput > 0, "\(mode)")
            #expect(budget.highInput > budget.lowInput && budget.highOutput > budget.lowOutput, "\(mode)")
            seen.insert("\(budget.lowInput)/\(budget.highInput)")
        }
        #expect(seen.count == RoomMode.allCases.count)
        // At $3 in and $15 out the budgets give the ranges the line printed for every model before it read prices.
        let old: [RoomMode: (Double, Double)] = [.solo: (0.08, 0.30), .debate: (0.04, 0.14), .team: (0.18, 0.65),
                                                 .compete: (0.20, 0.70), .roundTable: (0.15, 0.55)]
        for (mode, range) in old {
            let summary = RoomCostEstimate.summary(mode: mode, agents: [.apiKey(ModelTokenPrice(inputPerMillion: 3, outputPerMillion: 15))])
            #expect(abs(summary.lowUSD - range.0) < 0.006, "\(mode) low \(summary.lowUSD)")
            #expect(abs(summary.highUSD - range.1) < 0.006, "\(mode) high \(summary.highUSD)")
        }
    }

    @Test func smallAmountsAreNotRoundedToNothing() {
        #expect(RoomCostEstimate.rangeText(low: 0.002, high: 0.004) == "under $0.01")
        #expect(RoomCostEstimate.rangeText(low: 0.004, high: 0.04) == "up to $0.04")
        #expect(RoomCostEstimate.rangeText(low: 0.12, high: 0.43) == "$0.12 to $0.43")
        #expect(RoomCostEstimate.rangeText(low: 0.121, high: 0.124) == "$0.12")
        let cheap = ["openai/gpt-5.5-mini": ModelTokenPrice(inputPerMillion: 0.05, outputPerMillion: 0.2)]
        #expect(RoomCostEstimate.summary(mode: .solo, models: [mini], billing: billing, prices: cheap).line
            == "Est. API cost: under $0.01 for a typical task")
    }

    @Test func aModelsOwnBillingEntryWinsOverItsProviders() {
        var map = billing
        map["openai/gpt-5.5-mini"] = .subscription
        #expect(RoomCostEstimate.cost(of: mini, billing: map, prices: prices) == .subscription(providerID: "openai"))
        #expect(RoomCostEstimate.cost(of: mini, billing: billing, prices: prices)
            == .apiKey(ModelTokenPrice(inputPerMillion: 0.25, outputPerMillion: 2)))
        #expect(RoomCostEstimate.cost(of: qwen, billing: billing, prices: prices) == .local)
        #expect(RoomCostEstimate.cost(of: freeModel, billing: billing, prices: prices) == .free)
        #expect(RoomCostEstimate.cost(of: ModelRef(providerID: "opencode", id: "other"), billing: billing, prices: prices) == .unknown)
        #expect(RoomCostEstimate.cost(of: unpriced, billing: billing, prices: prices) == .unknown)
        #expect(RoomCostEstimate.cost(of: nil, billing: billing, prices: prices) == .unknown)
        // A variant is the same model for billing and price.
        #expect(RoomCostEstimate.cost(of: ModelRef(providerID: "anthropic", id: "claude-opus-5-5", variant: "max"), billing: billing,
                                      prices: prices) == .apiKey(ModelTokenPrice(inputPerMillion: 10, outputPerMillion: 50)))
    }

    @Test func pricesLeaveOutModelsListedWithoutOne() {
        let listed = [
            SafetyCheckModel(ref: opus, name: "Claude Opus 5.5", inputCostPerMillion: 10, outputCostPerMillion: 50),
            // An empty cost list reads as zero: no price, which is not the same as free.
            SafetyCheckModel(ref: qwen, name: "qwen2.5-coder:7b"),
            SafetyCheckModel(ref: mini, name: "GPT-5.5 mini", inputCostPerMillion: 0.25, outputCostPerMillion: 2, priceKnown: false),
            SafetyCheckModel(ref: freeModel, name: "Big Pickle", inputCostPerMillion: 0, outputCostPerMillion: 0.5),
        ]
        let prices = RoomCostEstimate.prices(from: listed)
        #expect(Set(prices.keys) == ["anthropic/claude-opus-5-5", "opencode/big-pickle"])
        #expect(prices["anthropic/claude-opus-5-5"] == ModelTokenPrice(inputPerMillion: 10, outputPerMillion: 50))
    }
}
