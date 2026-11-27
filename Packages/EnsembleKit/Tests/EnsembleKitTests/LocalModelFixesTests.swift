import Foundation
import Testing
@testable import EnsembleKit

/// The safety check's fake engine also says who pays: the providers Ensemble runs on this Mac are local, like the
/// real engine reports them. No other safety check test uses these providers.
extension SafetyCheckFakeEngine: EngineModelBilling {
    func modelBilling() async throws -> [String: ModelBilling] { ["ollama": .local, "lmstudio": .local] }
}

/// What a model on this Mac changes outside the model picker: the safety check gives it time to load and does not
/// call it free, and its session shows no plan ring.
@MainActor
@Suite(.serialized) struct LocalModelFixesTests {
    static let local = SafetyCheckModel(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"), name: "qwen2.5-coder:7b",
                                        providerName: "Ollama")
    static let freeCloud = SafetyCheckModel(ref: ModelRef(providerID: "opencode", id: "big-pickle"), name: "Big Pickle",
                                            providerName: "OpenCode Zen")
    static let paid = SafetyCheckModel(ref: ModelRef(providerID: "openai", id: "gpt-5.5-mini"), name: "Mini", providerName: "OpenAI",
                                       inputCostPerMillion: 0.25, outputCostPerMillion: 2)

    private let helper = SafetyCheckStoreTests()

    // MARK: Price label

    @Test func aModelOnThisMacIsNotCalledFree() {
        var onThisMac = Self.local
        onThisMac.onThisMac = true
        #expect(onThisMac.priceLabel == "on this Mac")
        // A free cloud model costs the same nothing, but its data leaves the Mac: it keeps its own word.
        #expect(Self.freeCloud.priceLabel == "free")
        #expect(Self.paid.priceLabel == "$0.25 / $2 per million tokens")
        // Without the engine's word that it runs here, a model with no price is listed as before.
        #expect(Self.local.priceLabel == "free")
        // Still cheap enough to be used without turning the check on by hand.
        #expect(onThisMac.isCheap)
    }

    @Test func theEngineSaysWhichCheckModelsRunOnThisMac() async {
        let engine = SafetyCheckFakeEngine()
        engine.state.withLock { $0.models = [Self.paid, Self.local, Self.freeCloud] }
        let store = SessionStore(engine: engine)
        await store.loadSafetyCheckModels()
        #expect(store.safetyCheck.models.map(\.ref) == [Self.paid.ref, Self.local.ref, Self.freeCloud.ref])
        #expect(store.safetyCheck.models.map(\.onThisMac) == [false, true, false])
        #expect(store.safetyCheck.models.map(\.priceLabel) == ["$0.25 / $2 per million tokens", "on this Mac", "free"])
    }

    // MARK: Time to answer

    @Test func aModelOnThisMacGetsLongerToAnswer() {
        var onThisMac = Self.local
        onThisMac.onThisMac = true
        let settings = SafetyCheckSettings()
        #expect(settings.timeout == .seconds(5))
        #expect(settings.localTimeout == .seconds(30))
        #expect(settings.timeout(for: onThisMac) == .seconds(30))
        #expect(settings.timeout(for: Self.freeCloud) == .seconds(5))
        #expect(settings.timeout(for: Self.paid) == .seconds(5))
        #expect(settings.timeout(for: nil) == .seconds(5))
    }

    @Test func aSlowAnswerFromAModelOnThisMacStillCounts() async throws {
        var onThisMac = Self.local
        onThisMac.onThisMac = true
        let engine = SafetyCheckFakeEngine()
        // Slower than a cloud model may be, as a model that has to load first is. The cloud limit is a whole second
        // so that the steps before the model call, which keep that limit, have room on a busy Mac.
        engine.state.withLock {
            $0.models = [onThisMac]
            $0.delay = .seconds(2)
        }
        let settings = SafetyCheckSettings(enabled: true, model: onThisMac.ref, timeout: .seconds(1), localTimeout: .seconds(600))
        let store = helper.makeStore(engine, settings: settings)
        helper.ask(store, "npm test")
        try await pollUntil("the prompt answered") { engine.replies.count == 1 }
        #expect(engine.replies.first?.decision == .once)
        try await waitUntil("the check finished") { store.safetyCheck.checking.isEmpty }
        let decision = try #require(store.safetyCheckDecisions(for: SafetyCheckStoreTests.sessionID).first)
        #expect(decision.verdict == .allow)
        #expect(decision.basis == .model)
        #expect(decision.model == onThisMac.ref)
    }

    @Test func theSameSlowAnswerFromACloudModelAsks() async throws {
        let engine = SafetyCheckFakeEngine()
        engine.state.withLock {
            $0.models = [Self.freeCloud]
            $0.delay = .seconds(60)
        }
        let settings = SafetyCheckSettings(enabled: true, model: Self.freeCloud.ref, timeout: .seconds(1), localTimeout: .seconds(600))
        let store = helper.makeStore(engine, settings: settings)
        helper.ask(store, "npm test")
        try await waitUntil("the prompt shown") { helper.shown(store, "per_1") }
        #expect(engine.replies.isEmpty)
        let decision = try #require(store.safetyCheckDecisions(for: SafetyCheckStoreTests.sessionID).first)
        #expect(decision.verdict == .ask)
        #expect(decision.reason == "The safety check took longer than 1 second")
    }

    @Test func aModelOnThisMacThatNeverAnswersAsksAfterItsOwnLimit() async throws {
        var onThisMac = Self.local
        onThisMac.onThisMac = true
        let engine = SafetyCheckFakeEngine()
        engine.state.withLock {
            $0.models = [onThisMac]
            $0.delay = .seconds(600)
        }
        let settings = SafetyCheckSettings(enabled: true, model: onThisMac.ref, timeout: .seconds(600), localTimeout: .milliseconds(300))
        let store = helper.makeStore(engine, settings: settings)
        helper.ask(store, "npm test")
        try await waitUntil("the prompt shown") { helper.shown(store, "per_1") }
        #expect(engine.replies.isEmpty)
        let decision = try #require(store.safetyCheckDecisions(for: SafetyCheckStoreTests.sessionID).first)
        #expect(decision.verdict == .ask)
        #expect(decision.basis == .failed)
        // The reason names the limit that applied, not the cloud one.
        #expect(decision.reason == "The safety check took longer than 0.3 seconds")
    }

    // MARK: Plan ring

    @Test func aSessionOnThisMacShowsNoPlanRing() {
        // No plan of its own and a model that runs here: no ring.
        #expect(SubscriptionPlan.statusLine(for: nil, billing: .local) == nil)
        // Everything else is as before: API keys, free models and unknown billing show the Claude plan.
        #expect(SubscriptionPlan.statusLine(for: nil, billing: .apiKey) == .claude)
        #expect(SubscriptionPlan.statusLine(for: nil, billing: .free) == .claude)
        #expect(SubscriptionPlan.statusLine(for: nil, billing: nil) == .claude)
        #expect(SubscriptionPlan.statusLine(for: nil, billing: .subscription) == .claude)
        #expect(SubscriptionPlan.statusLine(for: .googleAI, billing: .subscription) == .googleAI)
        #expect(SubscriptionPlan.statusLine(for: .claude, billing: .subscription) == .claude)
        // A session that does count against a plan keeps its ring whatever the billing map says about its model.
        #expect(SubscriptionPlan.statusLine(for: .claude, billing: .local) == .claude)
        #expect(SubscriptionPlan.statusLine(for: .googleAI, billing: .local) == .googleAI)
    }
}

#if os(macOS)
/// The same limit for an agent whose Auto prompts Ensemble decides (Antigravity): its commands go to the model chosen
/// in Settings, and a model on this Mac gets its own time to answer there too.
@MainActor
@Suite(.serialized, .enabled(if: FakeACPHarness.pythonAvailable))
struct LocalModelAgentSafetyCheckTests {
    @Test func anAgentsCommandCheckedOnThisMacUsesTheLimitForThisMac() async throws {
        var onThisMac = LocalModelFixesTests.local
        onThisMac.onThisMac = true
        // The cloud limit is far away and the model never answers: only the limit for this Mac can end the check.
        let settings = SafetyCheckSettings(model: onThisMac.ref, timeout: .seconds(600), localTimeout: .milliseconds(300))
        let a = try await ACPAutoHarness(settings: settings)
        a.store.safetyCheck.setModels([onThisMac])
        a.openCode.state.withLock { $0.delay = .seconds(600) }
        let mark = try await a.ask(#"{"kind": "execute", "name": "run_command", "rawInput": {"CommandLine": "swift build"}}"#)
        let decision = try await a.decision()
        #expect(decision.verdict == .ask)
        #expect(decision.basis == .failed)
        #expect(decision.reason == "The safety check took longer than 0.3 seconds")
        #expect(decision.model == onThisMac.ref)
        _ = try await a.shownThenRejected(after: mark)
        await a.finish()
    }
}
#endif
