import Foundation
import Testing
@testable import EnsembleKit

/// The lighter model named under a plan limit that will run out before it resets.
@MainActor
@Suite struct PlanPaceAdviceTests {
    static func model(_ provider: String, _ id: String, _ name: String, available: Bool = true) -> ModelInfo {
        ModelInfo(ref: ModelRef(providerID: provider, id: id), name: name, providerName: provider, available: available)
    }

    /// The Claude engine's list on the subscription, the same models on an API key, and others.
    static let models: [ModelInfo] = [
        model("claude-code", "opus", "Opus 5.5"),
        model("claude-code", "claude-fable-5-2", "Fable 5.2"),
        model("claude-code", "sonnet", "Sonnet 5.5"),
        model("claude-code", "haiku", "Haiku 5.5"),
        model("claude-code", "fable", "Fable 5.1"),
        model("anthropic", "claude-opus-5-5", "Claude Opus 5.5"),
        model("anthropic", "claude-haiku-5-5", "Claude Haiku 5.5"),
        model("antigravity", "gemini-3-pro", "Gemini 3 Pro"),
        model("antigravity", "gemini-2.5-flash", "Gemini 2.5 Flash"),
        model("antigravity", "gemini-3-flash-preview", "Gemini 3 Flash (Preview)"),
        model("antigravity", "gemini-3-flash", "Gemini 3 Flash"),
        model("antigravity", "gemini-4-carbon", "Gemini 4 Carbon"),
        model("ollama", "qwen2.5-coder:7b", "qwen2.5-coder:7b"),
        model("xai", "grok-5", "Grok 5"),
        model("xai", "grok-5-mini", "Grok 5 mini"),
    ]

    func advice(_ provider: String, _ id: String, models: [ModelInfo] = PlanPaceAdviceTests.models) -> PlanPaceAdvice? {
        PlanPaceAdvice.lighter(than: ModelRef(providerID: provider, id: id), models: models)
    }

    @Test func itIsTheNextTierDownOnTheSameProvider() {
        let fromOpus = advice("claude-code", "opus")
        #expect(fromOpus?.model == ModelRef(providerID: "claude-code", id: "sonnet"))
        #expect(fromOpus?.name == "Sonnet 5.5")
        #expect(fromOpus?.line == "Lighter model: Sonnet 5.5")
        #expect(advice("claude-code", "sonnet")?.model.id == "haiku", "one tier down, not the lightest of all")
        #expect(advice("claude-code", "claude-fable-5-2")?.model.id == "opus")
        #expect(advice("claude-code", "fable")?.model.id == "opus")
        // The session's model as the engine resolved it, which the list does not have under that id.
        #expect(advice("claude-code", "claude-opus-5-5")?.model.id == "sonnet")
        // An effort variant is the same model.
        #expect(PlanPaceAdvice.lighter(than: ModelRef(providerID: "claude-code", id: "opus", variant: "max"), models: Self.models)?
            .model.id == "sonnet")
    }

    @Test func theLightestTierHasNoAdvice() {
        #expect(advice("claude-code", "haiku") == nil)
        #expect(advice("anthropic", "claude-haiku-5-5") == nil)
    }

    @Test func itNeverLeavesTheSessionsProvider() {
        // Anthropic's API lists no Sonnet here: the subscription's Sonnet is another provider and is not offered.
        #expect(advice("anthropic", "claude-opus-5-5")?.model == ModelRef(providerID: "anthropic", id: "claude-haiku-5-5"))
        let onlyOpus = Self.models.filter { $0.ref.providerID != "claude-code" || $0.ref.id == "opus" }
        #expect(advice("claude-code", "opus", models: onlyOpus) == nil, "lighter Claude models exist, but not on this plan")
        // A model on this Mac or a free one is never the answer.
        let withLocal = onlyOpus + [Self.model("opencode", "big-pickle", "Big Pickle")]
        #expect(advice("claude-code", "opus", models: withLocal) == nil)
    }

    @Test func aModelThatCannotRunNowIsSkipped() throws {
        var models = Self.models
        let sonnet = try #require(models.firstIndex { $0.ref.providerID == "claude-code" && $0.ref.id == "sonnet" })
        models[sonnet].available = false
        #expect(advice("claude-code", "opus", models: models)?.model.id == "haiku")
        models = models.map { var copy = $0; copy.available = false; return copy }
        #expect(advice("claude-code", "opus", models: models) == nil)
    }

    @Test func withinATierTheNewestPlainModelWins() {
        // Flash: 3 beats 2.5, and the plain 3 beats its preview, wherever they stand in the list.
        #expect(advice("antigravity", "gemini-3-pro")?.model.id == "gemini-3-flash")
        #expect(advice("antigravity", "gemini-3-pro", models: Self.models.reversed())?.model.id == "gemini-3-flash")
        let withoutPlain = Self.models.filter { $0.ref.id != "gemini-3-flash" }
        #expect(advice("antigravity", "gemini-3-pro", models: withoutPlain)?.model.id == "gemini-3-flash-preview")
    }

    @Test func nothingIsSuggestedWhenTheTierIsNotKnown() {
        #expect(PlanPaceAdvice.lighter(than: nil, models: Self.models) == nil)
        #expect(advice("antigravity", "gemini-4-carbon") == nil, "a name the catalog has no tier for")
        #expect(advice("xai", "grok-5") == nil, "a maker without ranked tiers")
        #expect(advice("ollama", "qwen2.5-coder:7b") == nil)
        #expect(advice("claude-code", "opus", models: []) == nil)
    }

    @Test func theHintShowsOnlyWhileAWindowWillRunOutBeforeItResets() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // An hour into the five-hour window with 60% used: it runs out long before the reset.
        let fast = [(name: "five_hour", utilization: 0.6, resetsAt: Date?.some(now.addingTimeInterval(4 * 3600)))]
        #expect(PlanPaceAdvice.paceWarns(fast, now: now))
        // Half used at half time lasts; so does a window with no reset time, and no windows at all.
        let steady = [(name: "five_hour", utilization: 0.5, resetsAt: Date?.some(now.addingTimeInterval(2.5 * 3600)))]
        #expect(!PlanPaceAdvice.paceWarns(steady, now: now))
        #expect(!PlanPaceAdvice.paceWarns([(name: "five_hour", utilization: 0.6, resetsAt: nil)], now: now))
        #expect(!PlanPaceAdvice.paceWarns([], now: now))
        #expect(PlanPaceAdvice.paceWarns(steady + fast, now: now), "one window is enough")
    }

    // MARK: Limits kept for one tier

    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A weekly limit three days into its week. 80% used runs out long before the reset; 30% lasts.
    static func weekly(_ name: String, used: Double) -> PlanPaceAdvice.Window {
        (name: name, utilization: used, resetsAt: now.addingTimeInterval(4 * 86_400))
    }

    func hint(_ id: String, _ windows: [PlanPaceAdvice.Window], models: [ModelInfo] = PlanPaceAdviceTests.models) -> String? {
        PlanPaceAdvice.advice(for: ModelRef(providerID: "claude-code", id: id), models: models, windows: windows, now: Self.now)?.model.id
    }

    @Test func aLimitEveryModelCountsAgainstBringsTheHint() {
        let fiveHour: PlanPaceAdvice.Window = (name: "five_hour", utilization: 0.6, resetsAt: Self.now.addingTimeInterval(4 * 3600))
        #expect(hint("opus", [fiveHour, Self.weekly("seven_day", used: 0.3)]) == "sonnet")
        #expect(hint("opus", [Self.weekly("seven_day", used: 0.8)]) == "sonnet")
        #expect(hint("sonnet", [Self.weekly("seven_day", used: 0.8)]) == "haiku")
        // Nothing runs out: nothing is said, whatever lighter models there are.
        #expect(hint("opus", [Self.weekly("seven_day", used: 0.3)]) == nil)
        #expect(hint("opus", []) == nil)
        #expect(PlanPaceAdvice.advice(for: nil, models: Self.models, windows: [Self.weekly("seven_day", used: 0.8)], now: Self.now) == nil)
        // A limit that is running out is no reason to speak when no lighter model can be named.
        #expect(hint("haiku", [Self.weekly("seven_day", used: 0.8)]) == nil)
    }

    @Test func aLimitKeptForAnotherTierSaysNothingToThisSession() {
        // Only the Weekly Opus limit is running out: that is news for a session on Opus, not for one on Sonnet.
        let opusOnly = [Self.weekly("seven_day", used: 0.3), Self.weekly("seven_day_opus", used: 0.8)]
        #expect(hint("opus", opusOnly) == "sonnet")
        #expect(hint("claude-opus-5-5", opusOnly) == "sonnet", "the id the engine resolved the alias to")
        #expect(hint("sonnet", opusOnly) == nil)
        #expect(hint("claude-fable-5-2", opusOnly) == nil)
        // Only the Weekly Sonnet limit is running out: a session on Opus is not sent to the limit that is running out.
        let sonnetOnly = [Self.weekly("seven_day", used: 0.3), Self.weekly("seven_day_sonnet", used: 0.8)]
        #expect(hint("opus", sonnetOnly) == nil)
        #expect(hint("sonnet", sonnetOnly) == "haiku")
    }

    @Test func aTierWhoseOwnLimitIsRunningOutOrUsedUpIsPassedOver() {
        let weekly = Self.weekly("seven_day", used: 0.8)
        #expect(hint("opus", [weekly, Self.weekly("seven_day_sonnet", used: 0.3)]) == "sonnet", "Sonnet's own limit lasts")
        #expect(hint("opus", [weekly, Self.weekly("seven_day_sonnet", used: 0.8)]) == "haiku", "running out")
        #expect(hint("opus", [weekly, Self.weekly("seven_day_sonnet", used: 1)]) == "haiku", "used up")
        #expect(hint("claude-fable-5-2", [weekly, Self.weekly("seven_day_opus", used: 1)]) == "sonnet")
        // Every lighter tier is spent: nothing to offer.
        let onlySonnetBelow = Self.models.filter { $0.ref.id != "haiku" }
        #expect(hint("opus", [weekly, Self.weekly("seven_day_sonnet", used: 0.8)], models: onlySonnetBelow) == nil)
    }

    @Test func onlyATiersNameAtTheEndOfALimitsNameMakesItThatTiers() {
        #expect(PlanPaceAdvice.tier(ofWindow: "seven_day_opus", maker: .claude) == "opus")
        #expect(PlanPaceAdvice.tier(ofWindow: "seven_day_sonnet", maker: .claude) == "sonnet")
        #expect(PlanPaceAdvice.tier(ofWindow: "seven_day", maker: .claude) == nil)
        #expect(PlanPaceAdvice.tier(ofWindow: "five_hour", maker: .claude) == nil)
        #expect(PlanPaceAdvice.tier(ofWindow: "seven_day_oauth_apps", maker: .claude) == nil, "not a tier: it counts for every model")
        #expect(PlanPaceAdvice.tier(ofWindow: "seven_day_opus", maker: .gemini) == nil, "another maker's tier")
        // So a limit with a name this version does not know still brings the hint.
        #expect(hint("opus", [Self.weekly("seven_day_oauth_apps", used: 0.8)]) == "sonnet")
    }

    // MARK: The button

    static let opus = ModelRef(providerID: "claude-code", id: "opus")
    static let sonnet = ModelRef(providerID: "claude-code", id: "sonnet")
    static let haiku = ModelRef(providerID: "claude-code", id: "haiku")

    func makeStore(working: Bool) -> (SessionStore, RouterFakeEngine) {
        let engine = RouterFakeEngine(name: "fake")
        let store = SessionStore(engine: engine)
        store.seed(StoreSeed(
            sessions: [EngineSession(id: "s", title: "Build the context panel", directory: "/tmp/app", model: Self.opus)],
            transcripts: ["s": [.user(id: "u1", text: "Hello", date: Date()), .agentText(id: "a1", text: "Hi", agentID: nil, streaming: false)]],
            activities: working ? ["s": .working] : [:],
            models: Self.models
        ))
        store.background.timerEnabled = false
        return (store, engine)
    }

    @Test func anIdleSessionSwitchesNowThroughTheModelChangePath() async throws {
        let (store, engine) = makeStore(working: false)
        let session = try #require(store.session("s"))
        let advice = try #require(store.paceAdvice(for: session))
        #expect(advice.model == Self.sonnet)

        #expect(await store.usePaceAdvice(advice, for: "s") == .nextMessageUses("Sonnet 5.5"))
        #expect(session.info.model == Self.sonnet)
        #expect(engine.calls.contains("switch:s:claude-code/sonnet"), "the engine was told, as for a pick in the model picker")
        #expect(store.stagedModel(for: "s") == nil)
        #expect(store.sessions.map(\.id) == ["s"], "the session is the same one")
        // The next hint is lighter still.
        #expect(store.paceAdvice(for: session)?.model == Self.haiku)
    }

    @Test func aWorkingSessionGetsTheModelWithItsNextMessage() async throws {
        let (store, engine) = makeStore(working: true)
        let session = try #require(store.session("s"))
        #expect(session.isWorking)
        let advice = try #require(store.paceAdvice(for: session))

        #expect(await store.usePaceAdvice(advice, for: "s") == .nextMessageUses("Sonnet 5.5"))
        #expect(session.info.model == Self.opus, "the turn that is running keeps its model")
        #expect(store.stagedModel(for: "s") == Self.sonnet)
        #expect(!engine.calls.contains { $0.hasPrefix("switch:") })
        // The hint follows what the next message will use.
        #expect(store.paceAdvice(for: session)?.model == Self.haiku)
    }

    @Test func theHintCountsTheLimitsOfTheModelTheNextMessageWillUse() async throws {
        let (store, _) = makeStore(working: true)
        let session = try #require(store.session("s"))
        let opusOnly = [Self.weekly("seven_day", used: 0.3), Self.weekly("seven_day_opus", used: 0.8)]
        #expect(store.paceAdvice(for: session, windows: opusOnly, now: Self.now)?.model == Self.sonnet)
        // Sonnet is staged for the next message: the Opus limit no longer counts for it.
        #expect(await store.usePaceAdvice(PlanPaceAdvice(model: Self.sonnet, name: "Sonnet 5.5"), for: "s") == .nextMessageUses("Sonnet 5.5"))
        #expect(store.stagedModel(for: "s") == Self.sonnet)
        #expect(store.paceAdvice(for: session, windows: opusOnly, now: Self.now) == nil)
        #expect(store.paceAdvice(for: session, windows: [Self.weekly("seven_day", used: 0.8)], now: Self.now)?.model == Self.haiku)
    }

    @Test func aSessionThatIsGoneFails() async {
        let (store, engine) = makeStore(working: false)
        let advice = PlanPaceAdvice(model: Self.sonnet, name: "Sonnet 5.5")
        #expect(await store.usePaceAdvice(advice, for: "missing") == .failed)
        #expect(engine.calls.isEmpty)
    }
}
