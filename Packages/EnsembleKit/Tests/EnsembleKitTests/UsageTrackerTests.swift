import Foundation
import Testing
@testable import EnsembleKit

@Suite("Usage ledger")
struct UsageLedgerTests {
    let utc = ScheduleTestTime.calendar("UTC")
    let now = ScheduleTestTime.utc(2026, 11, 18, 15)

    func sample(_ id: String, root: String? = nil, provider: String = "openai", model: String = "gpt-5.5", agent: String = "GPT-5.5",
                input: Int, output: Int = 0, cost: Double = 0) -> UsageSample {
        UsageSample(sessionID: id, rootSessionID: root ?? id, title: "Session \(root ?? id)", directory: "/tmp/app",
                    providerID: provider, modelID: model, agentName: agent,
                    total: Usage(inputTokens: input, outputTokens: output, costUSD: cost), updated: now)
    }

    @Test func countsGrowthOnceAndRestartsFromALowerTotal() {
        var ledger = UsageLedger()
        let first = ledger.record(sample("a", input: 100, cost: 0.5), day: "2026-11-17")
        let same = ledger.record(sample("a", input: 100, cost: 0.5), day: "2026-11-18")
        let grown = ledger.record(sample("a", input: 250, output: 40, cost: 1.25), day: "2026-11-18")
        #expect(first)
        #expect(!same, "the same total adds nothing")
        #expect(grown)
        #expect(ledger.entries.count == 2)
        #expect(ledger.entries.first { $0.day == "2026-11-18" }?.usage == Usage(inputTokens: 150, outputTokens: 40, costUSD: 0.75))

        // A total that went down (a restarted engine process) is the new starting point.
        let lower = ledger.record(sample("a", input: 20, cost: 0.1), day: "2026-11-18")
        #expect(lower)
        #expect(ledger.entries.first { $0.day == "2026-11-18" }?.usage.inputTokens == 150)
        ledger.record(sample("a", input: 50, cost: 0.2), day: "2026-11-18")
        #expect(ledger.entries.first { $0.day == "2026-11-18" }?.usage.inputTokens == 180)
        #expect(abs(ledger.spent(providerID: "openai", day: "2026-11-18") - 0.85) < 0.0001)
    }

    @Test func dayKeysCoverTheRangeInTheLocalCalendar() {
        #expect(UsageLedger.dayKeys(.today, now: now, calendar: utc) == ["2026-11-18"])
        let week = UsageLedger.dayKeys(.week, now: now, calendar: utc)
        #expect(week.count == 7)
        #expect(week.last == "2026-11-12")
        #expect(UsageLedger.dayKeys(.month, now: now, calendar: utc).last == "2026-10-20")
        // 23:30 UTC on the 18th is already the 19th in Tokyo.
        #expect(UsageLedger.dayKey(ScheduleTestTime.utc(2026, 11, 18, 23, 30), calendar: ScheduleTestTime.calendar("Asia/Tokyo"))
            == "2026-11-19")
    }

    @Test func reportsGroupByProviderAgentAndSessionWithAPICostOnly() {
        var ledger = UsageLedger()
        ledger.record(sample("api", input: 1000, output: 200, cost: 2.0), day: "2026-11-18")
        ledger.record(sample("api-child", root: "api", provider: "anthropic", model: "claude-sonnet-5", agent: "Reviewer",
                             input: 500, output: 100, cost: 1.0), day: "2026-11-18")
        ledger.record(sample("plan", provider: "claude-code", model: "claude-opus-5-5", agent: "Claude Opus 5.5",
                             input: 9000, output: 900, cost: 4.0), day: "2026-11-15")
        ledger.record(sample("old", input: 10, cost: 0.01), day: "2026-10-25")
        ledger.record(sample("ancient", input: 10, cost: 9.0), day: "2026-09-01")

        let billing: (String, String) -> ModelBilling = { provider, _ in provider == "claude-code" ? .subscription : .apiKey }
        let names: (String) -> String = { ["openai": "OpenAI", "anthropic": "Anthropic", "claude-code": "Claude subscription"][$0] ?? $0 }

        let today = ledger.report(.today, now: now, calendar: utc, billing: billing, providerName: names)
        #expect(today.total.tokens == 1800)
        #expect(today.total.apiCostUSD == 3.0)
        #expect(today.providers.map(\.name) == ["OpenAI", "Anthropic"])
        #expect(today.sessions.count == 1, "the subagent counts toward its session")
        #expect(today.sessions.first?.tokens == 1800)
        #expect(today.sessions.first?.name == "Session api")
        #expect(today.agents.map(\.name) == ["GPT-5.5", "Reviewer"])
        #expect(today.agents.last?.detail == "Anthropic")

        let week = ledger.report(.week, now: now, calendar: utc, billing: billing, providerName: names)
        #expect(week.total.apiCostUSD == 3.0, "subscription use shows tokens, not cost")
        #expect(week.total.usage.costUSD == 7.0)
        let plan = week.providers.first { $0.id == "claude-code" }
        #expect(plan?.hasAPICost == false)
        #expect(plan?.billingLabel == "Plan")
        #expect(plan?.tokens == 9900)
        #expect(week.sessionCount == 2)

        let month = ledger.report(.month, now: now, calendar: utc, billing: billing, providerName: names)
        #expect(abs(month.total.apiCostUSD - 3.01) < 0.0001)
        #expect(month.sessionCount == 3)
    }

    @Test func aModelSwitchLeavesWhatTheFirstModelCostWithItsProvider() {
        var ledger = UsageLedger()
        let day = "2026-11-18"
        ledger.record(sample("a", input: 1000, cost: 5.0), day: day)
        // The session moves to another provider and spends two more dollars.
        ledger.record(sample("a", provider: "anthropic", model: "claude-sonnet-5", agent: "Claude Sonnet 5", input: 1400, cost: 7.0), day: day)
        #expect(ledger.spent(providerID: "openai", day: day) == 5.0, "the first provider keeps its spend, so its cap still holds")
        #expect(ledger.spent(providerID: "anthropic", day: day) == 2.0)
        #expect(ledger.entries.count == 2)
        #expect(ledger.entries.first { $0.providerID == "openai" }?.usage.inputTokens == 1000)
        #expect(ledger.entries.first { $0.providerID == "anthropic" }?.usage.inputTokens == 400)
        #expect(ledger.entries.first { $0.providerID == "openai" }?.agentName == "GPT-5.5")

        // Back on the first model: its own entry grows, no third entry.
        ledger.record(sample("a", input: 1500, cost: 8.0), day: day)
        #expect(ledger.entries.count == 2)
        #expect(ledger.spent(providerID: "openai", day: day) == 6.0)
        #expect(ledger.spent(providerID: "anthropic", day: day) == 2.0)

        // Another model of the same provider is its own entry too.
        ledger.record(sample("a", model: "gpt-5.5-mini", agent: "GPT-5.5 mini", input: 1600, cost: 8.5), day: day)
        #expect(ledger.entries.count == 3)
        #expect(ledger.spent(providerID: "openai", day: day) == 6.5)
    }

    @Test func everyEntryOfASessionThatDayCarriesItsNewestTitle() {
        var ledger = UsageLedger()
        var first = sample("a", input: 100)
        first.title = "New session"
        ledger.record(first, day: "2026-11-17")
        var second = sample("a", provider: "anthropic", model: "claude-sonnet-5", input: 300)
        second.title = "Fix the parser"
        ledger.record(second, day: "2026-11-18")
        #expect(ledger.entries.filter { $0.day == "2026-11-18" }.map(\.title) == ["Fix the parser"])
        var third = sample("a", input: 500)
        third.title = "Fix the parser and the lexer"
        ledger.record(third, day: "2026-11-18")
        #expect(ledger.entries.filter { $0.day == "2026-11-18" }.map(\.title)
            == ["Fix the parser and the lexer", "Fix the parser and the lexer"])
        #expect(ledger.entries.first { $0.day == "2026-11-17" }?.title == "New session", "earlier days are left as they were")
    }

    @Test func useBookedBeforeTheModelWasKnownGoesToTheModelOnceItIsKnown() {
        var ledger = UsageLedger()
        let day = "2026-11-18"
        ledger.record(sample("a", provider: "", model: "", agent: "Default model", input: 100, cost: 0.2), day: day)
        ledger.record(sample("a", input: 300, cost: 0.5), day: day)
        #expect(ledger.entries.count == 1)
        #expect(ledger.entries.first?.providerID == "openai")
        #expect(ledger.entries.first?.modelID == "gpt-5.5")
        #expect(ledger.entries.first?.agentName == "GPT-5.5")
        #expect(ledger.spent(providerID: "openai", day: day) == 0.5)
        // A named model is never renamed by a later one.
        ledger.record(sample("a", provider: "xai", model: "grok-5", agent: "Grok 5", input: 400, cost: 0.6), day: day)
        #expect(ledger.entries.map(\.providerID) == ["openai", "xai"])
    }

    @Test func aFileSavedWithOneEntryPerDayAndSessionStillReads() throws {
        // The file as written before entries were kept per model: version 1, one entry for the day and session.
        let saved = #"""
        {"caps":{"openai":5},"ledger":{"counted":{"a":{"cacheReadTokens":0,"cacheWriteTokens":0,"costUSD":5,"inputTokens":1000,
        "outputTokens":200,"reasoningTokens":0}},"entries":[{"agentName":"GPT-5.5","day":"2026-11-18","directory":"/tmp/app",
        "modelID":"gpt-5.5","providerID":"openai","rootSessionID":"a","sessionID":"a","title":"Session a",
        "usage":{"cacheReadTokens":0,"cacheWriteTokens":0,"costUSD":5,"inputTokens":1000,"outputTokens":200,"reasoningTokens":0}}]},
        "version":1}
        """#
        let contents = try JSONDecoder().decode(UsageFileContents.self, from: Data(saved.utf8))
        #expect(contents.version == 1)
        #expect(contents.caps == ["openai": 5])
        var ledger = contents.ledger
        #expect(ledger.spent(providerID: "openai", day: "2026-11-18") == 5)

        // The same session carries on with another model: the saved entry is left alone and a second one is added.
        let changed = ledger.record(sample("a", provider: "anthropic", model: "claude-sonnet-5", agent: "Claude Sonnet 5",
                                           input: 1300, output: 200, cost: 6.5), day: "2026-11-18")
        #expect(changed)
        #expect(ledger.spent(providerID: "openai", day: "2026-11-18") == 5)
        #expect(ledger.spent(providerID: "anthropic", day: "2026-11-18") == 1.5)

        // What is written now reads back the same, and through the storage type the app uses.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let storage = UsageFileStorage(url: folder.appendingPathComponent("usage.json"))
        try Data(saved.utf8).write(to: storage.url)
        #expect(try storage.load() == contents)
        try storage.save(UsageFileContents(ledger: ledger, caps: contents.caps))
        #expect(try storage.load()?.ledger == ledger)
    }

    @Test func reportsGroupByModelWithTheProviderAsDetail() {
        var ledger = UsageLedger()
        let day = "2026-11-18"
        ledger.record(sample("api", input: 1000, output: 200, cost: 2.0), day: day)
        ledger.record(sample("api", provider: "anthropic", model: "claude-opus-5-5", agent: "Claude Opus 5.5", input: 1500, output: 300,
                             cost: 6.0), day: day)
        ledger.record(sample("api-2", input: 300, cost: 0.5), day: day)
        ledger.record(sample("plan", provider: "claude-code", model: "claude-opus-5-5", agent: "Opus", input: 9000, output: 900, cost: 4.0),
                      day: day)
        ledger.record(sample("local", provider: "ollama", model: "qwen2.5-coder:7b", agent: "qwen2.5-coder:7b", input: 20_000), day: day)
        ledger.record(sample("unnamed", provider: "", model: "", agent: "Default model", input: 10), day: day)
        ledger.record(sample("yesterday", provider: "xai", model: "grok-5", agent: "Grok 5", input: 50, cost: 0.1), day: "2026-11-17")

        let billing: (String, String) -> ModelBilling = { provider, _ in
            switch provider {
            case "claude-code": .subscription
            case "ollama": .local
            default: .apiKey
            }
        }
        let providers: (String) -> String = {
            ["openai": "OpenAI", "anthropic": "Anthropic", "claude-code": "Claude subscription", "ollama": "Ollama", "": "Default model"][$0] ?? $0
        }
        let models: (String, String) -> String = { _, model in
            ["gpt-5.5": "GPT-5.5", "claude-opus-5-5": "Claude Opus 5.5", "": "Default model"][model] ?? model
        }
        let today = ledger.report(.today, now: now, calendar: utc, billing: billing, providerName: providers, modelName: models)

        // Most expensive first, then most tokens; rows that cost nothing on an API key say who pays instead.
        #expect(today.models.map(\.name) == ["Claude Opus 5.5", "GPT-5.5", "qwen2.5-coder:7b", "Claude Opus 5.5", "Default model"])
        #expect(today.models.map(\.detail) == ["Anthropic", "OpenAI", "Ollama", "Claude subscription", nil])
        #expect(today.models.map(\.id) == ["model:anthropic/claude-opus-5-5", "model:openai/gpt-5.5", "model:ollama/qwen2.5-coder:7b",
                                           "model:claude-code/claude-opus-5-5", "model:/"])
        let opus = today.models[0]
        #expect(opus.apiCostUSD == 4.0, "only what the session added after it moved to Opus")
        #expect(opus.usage.inputTokens == 500)
        let gpt = today.models[1]
        #expect(gpt.apiCostUSD == 2.5, "two sessions on the same model are one row")
        #expect(gpt.usage.inputTokens == 1300)
        #expect(today.models[2].billingLabel == "This Mac")
        #expect(today.models[2].hasAPICost == false)
        #expect(today.models[3].billingLabel == "Plan")
        #expect(today.models[3].apiCostUSD == 0)
        // The model rows add up to the total.
        #expect(today.models.reduce(0) { $0 + $1.tokens } == today.total.tokens)
        #expect(abs(today.models.reduce(0) { $0 + $1.apiCostUSD } - today.total.apiCostUSD) < 0.0001)

        let week = ledger.report(.week, now: now, calendar: utc, billing: billing, providerName: providers, modelName: models)
        #expect(week.models.contains { $0.id == "model:xai/grok-5" && $0.name == "grok-5" }, "a model with no name shows its id")
        #expect(week.models.count == 6)
    }

    @Test func pruningKeepsRecentEntriesAndLiveSessions() {
        var ledger = UsageLedger()
        ledger.record(sample("gone", input: 10), day: "2026-08-01")
        ledger.record(sample("live", input: 10), day: "2026-08-01")
        ledger.record(sample("recent", input: 10), day: "2026-11-01")
        ledger.prune(before: "2026-09-19", keepingSessions: ["live"])
        #expect(ledger.entries.map(\.sessionID) == ["recent"])
        #expect(Set(ledger.counted.keys) == ["live", "recent"])
    }
}

@MainActor
@Suite("Usage tracker and spending caps")
struct UsageTrackerTests {
    let utc = ScheduleTestTime.calendar("UTC")
    let now = ScheduleTestTime.utc(2026, 11, 18, 15)
    static let openai = ModelRef(providerID: "openai", id: "gpt-5.5")
    static let claude = ModelRef(providerID: ClaudeModels.subscriptionProviderID, id: "claude-opus-5-5")

    func makeStore() -> SessionStore {
        let store = SessionStore(engine: RouterFakeEngine(name: "fake"))
        let room = UUID()
        store.seed(StoreSeed(
            sessions: [
                EngineSession(id: "api", title: "Fix the parser", directory: "/tmp/app", model: Self.openai,
                              usage: Usage(inputTokens: 4000, outputTokens: 1000, costUSD: 0.75), updated: now),
                EngineSession(id: "api-old", title: "Old work", directory: "/tmp/app", model: Self.openai,
                              usage: Usage(inputTokens: 2000, costUSD: 3.0), updated: now.addingTimeInterval(-3 * 86_400)),
                EngineSession(id: "plan", title: "Design review", directory: "/tmp/app", model: Self.claude,
                              usage: Usage(inputTokens: 50_000, outputTokens: 5000, costUSD: 12.0), updated: now),
                EngineSession(id: "idle", title: "Nothing yet", directory: "/tmp/app", model: Self.openai, updated: now),
            ],
            providers: [ProviderInfo(id: "openai", name: "OpenAI", connected: true)],
            agents: [AgentSpec(id: room, name: "Opus", model: Self.claude, colorHex: "#D97757")],
            sessionAgentIDs: ["plan": [room]]
        ))
        store.background.timerEnabled = false
        return store
    }

    func makeTracker(_ store: SessionStore, storage: InMemoryUsageStorage = InMemoryUsageStorage()) -> UsageTracker {
        let fixed = now
        let tracker = UsageTracker(storage: storage, now: { fixed }, calendar: utc)
        tracker.setBilling(["openai": .apiKey, ClaudeModels.subscriptionProviderID: .subscription])
        tracker.attach(to: store, sampling: false)
        return tracker
    }

    @Test func firstLookCountsEachSessionOnItsLastActiveDayThenGrowthToday() {
        let store = makeStore()
        let tracker = makeTracker(store)
        #expect(store.usageTracker === tracker)
        let today = tracker.report(.today)
        #expect(today.sessions.map(\.name).sorted() == ["Design review", "Fix the parser"])
        #expect(today.total.apiCostUSD == 0.75)
        #expect(today.agents.contains { $0.name == "Opus" }, "room agents are named")
        #expect(tracker.report(.week).total.apiCostUSD == 3.75)

        // The old session grows now: the growth counts today.
        store.apply(.usageUpdated(sessionID: "api-old", Usage(inputTokens: 2500, costUSD: 3.5)))
        #expect(tracker.sample())
        #expect(abs(tracker.report(.today).total.apiCostUSD - 1.25) < 0.0001)
        #expect(!tracker.sample(), "nothing new")
    }

    @Test func capsRefuseNewTurnsOnlyForAPIKeyProviders() {
        let store = makeStore()
        let tracker = makeTracker(store)
        #expect(store.spendingCapRefusal(model: Self.openai) == nil)

        tracker.setCap(0.5, for: "openai")
        tracker.setCap(1.0, for: ClaudeModels.subscriptionProviderID)
        let refusal = store.spendingCapRefusal(model: Self.openai)
        #expect(refusal?.providerName == "OpenAI")
        #expect(refusal?.capUSD == 0.5)
        #expect(refusal?.spentUSD == 0.75)
        #expect(refusal?.message.contains("OpenAI reached its daily spending cap: $0.75 of $0.50 spent today.") == true)
        #expect(refusal?.message.contains("\u{2014}") == false)
        #expect(store.spendingCapRefusal(model: Self.claude) == nil, "subscriptions are never capped")
        #expect(store.spendingCapRefusal(for: "plan") == nil)

        // The status rows list API-key providers only.
        #expect(tracker.cappableProviders.map(\.providerID) == ["openai"])
        #expect(tracker.capStatus(providerID: "openai").isReached)

        // A raised cap lets turns through again.
        tracker.setCap(2, for: "openai")
        #expect(store.spendingCapRefusal(for: "api") == nil)
        tracker.setCap(nil, for: "openai")
        #expect(tracker.caps["openai"] == nil)
    }

    @Test func aRefusedMessageStaysVisibleAndIsNotSent() {
        let store = makeStore()
        let tracker = makeTracker(store)
        tracker.setCap(0.5, for: "openai")
        #expect(store.refuseOverSpendingCap("Try again", to: "idle"))
        let items = store.session("idle")?.items ?? []
        #expect(items.count == 2)
        if case .user(_, let text, _) = items.first { #expect(text == "Try again") } else { Issue.record("text not shown") }
        if case .error(_, let message) = items.last { #expect(message.hasPrefix("Not sent. OpenAI reached")) } else { Issue.record("no error") }
        #expect(!store.refuseOverSpendingCap("Hello", to: "plan"))

        // A scheduled run on that provider is skipped with the same reason.
        let task = ScheduledTask(name: "Nightly", prompt: "p", directory: "/tmp/app", model: Self.openai)
        #expect(store.scheduleRefusal(for: task)?.hasPrefix("OpenAI reached its daily spending cap") == true)
    }

    @Test func ledgerAndCapsAreSaved() throws {
        let storage = InMemoryUsageStorage()
        let store = makeStore()
        let tracker = makeTracker(store, storage: storage)
        tracker.setCap(5, for: "openai")
        tracker.saveNow()
        let saved = try #require(storage.saved)
        #expect(saved.caps == ["openai": 5])
        #expect(saved.ledger.entries.count == 3)

        let reopened = UsageTracker(storage: storage, now: { Date() }, calendar: utc)
        #expect(reopened.caps == ["openai": 5])
        #expect(reopened.ledger == tracker.ledger)
        tracker.detach()
        #expect(store.usageTracker == nil)
    }

    static let anthropic = ModelRef(providerID: "anthropic", id: "claude-sonnet-5")

    @Test func aSessionThatChangesModelKeepsTheFirstProvidersSpendAgainstItsCap() async {
        let store = makeStore()
        let tracker = makeTracker(store)
        tracker.setBilling(["openai": .apiKey, "anthropic": .apiKey, ClaudeModels.subscriptionProviderID: .subscription])
        tracker.setCap(0.5, for: "openai")
        #expect(tracker.spentToday(providerID: "openai") == 0.75)
        #expect(store.spendingCapRefusal(model: Self.openai) != nil)

        // The session moves to Anthropic and spends more there.
        await store.switchModel(Self.anthropic, for: "api")
        #expect(store.session("api")?.info.model == Self.anthropic)
        store.apply(.usageUpdated(sessionID: "api", Usage(inputTokens: 9000, outputTokens: 1500, costUSD: 2.75)))
        #expect(tracker.sample())

        #expect(tracker.spentToday(providerID: "openai") == 0.75, "what OpenAI was paid today did not move to Anthropic")
        #expect(tracker.spentToday(providerID: "anthropic") == 2.0)
        #expect(store.spendingCapRefusal(model: Self.openai) != nil, "the OpenAI cap still holds")
        let today = tracker.report(.today)
        #expect(today.providers.first { $0.id == "openai" }?.apiCostUSD == 0.75)
        #expect(today.providers.first { $0.id == "anthropic" }?.apiCostUSD == 2.0)
        #expect(today.sessions.first { $0.id == "api" }?.apiCostUSD == 2.75, "the session's own row has both")
    }

    @Test func useThatArrivedBeforeAModelSwitchIsCountedForTheModelItRanOn() async {
        let store = makeStore()
        let tracker = makeTracker(store)
        tracker.setBilling(["openai": .apiKey, "anthropic": .apiKey])
        // The last step's usage arrives, and the model is changed before the tracker's next look.
        store.apply(.usageUpdated(sessionID: "api", Usage(inputTokens: 6000, outputTokens: 1200, costUSD: 1.25)))
        await store.switchModel(Self.anthropic, for: "api")
        #expect(tracker.spentToday(providerID: "openai") == 1.25)
        #expect(tracker.spentToday(providerID: "anthropic") == 0)
        #expect(!tracker.sample(), "nothing is left to count")
    }

    @Test func modelRowsUseTheNamesTheStoreListsThemUnder() {
        let store = SessionStore(engine: RouterFakeEngine(name: "fake"))
        store.seed(StoreSeed(
            sessions: [
                EngineSession(id: "api", title: "Fix the parser", directory: "/tmp/app", model: Self.openai,
                              usage: Usage(inputTokens: 4000, costUSD: 0.75), updated: now),
                EngineSession(id: "plan", title: "Design review", directory: "/tmp/app", model: Self.claude,
                              usage: Usage(inputTokens: 50_000, costUSD: 12.0), updated: now),
                EngineSession(id: "gone", title: "Old model", directory: "/tmp/app", model: ModelRef(providerID: "xai", id: "grok-3"),
                              usage: Usage(inputTokens: 10), updated: now),
                EngineSession(id: "default", title: "No model yet", directory: "/tmp/app", model: nil,
                              usage: Usage(inputTokens: 5), updated: now),
            ],
            models: [
                ModelInfo(ref: Self.openai, name: "GPT-5.5", providerName: "OpenAI"),
                // The plan's Opus is listed by the API provider only: the same model id gives the name.
                ModelInfo(ref: ModelRef(providerID: "anthropic", id: "claude-opus-5-5"), name: "Claude Opus 5.5", providerName: "Anthropic"),
            ],
            providers: [ProviderInfo(id: "openai", name: "OpenAI", connected: true)]
        ))
        store.background.timerEnabled = false
        let tracker = makeTracker(store)
        let models = tracker.report(.today).models
        #expect(models.map(\.name) == ["GPT-5.5", "Claude Opus 5.5", "grok-3", "Default model"])
        #expect(models.map(\.detail) == ["OpenAI", "Claude subscription", "xai", nil])
        #expect(models.first?.apiCostUSD == 0.75)
        #expect(models[1].billingLabel == "Plan")
    }

    @Test func aSessionDeletedBeforeTheNextLookIsCountedFirst() async throws {
        let store = makeStore()
        let tracker = makeTracker(store)
        tracker.setBilling(["openai": .apiKey, "anthropic": .apiKey])
        let before = tracker.report(.today).total

        // A helper session (a second opinion, a commit message draft) is made, answers and is deleted between two looks.
        let helper = EngineSession(id: "helper", title: "Second opinion", directory: "/tmp/app", model: Self.anthropic, updated: now)
        store.apply(.sessionCreated(helper))
        store.apply(.usageUpdated(sessionID: "helper", Usage(inputTokens: 3000, outputTokens: 400, costUSD: 0.4)))
        store.apply(.sessionDeleted(sessionID: "helper"))
        #expect(store.session("helper") == nil)

        let after = tracker.report(.today)
        #expect(abs(after.total.apiCostUSD - before.apiCostUSD - 0.4) < 0.0001, "the helper's cost is in today's total")
        #expect(after.total.tokens - before.tokens == 3400)
        #expect(tracker.spentToday(providerID: "anthropic") == 0.4, "and counts toward its provider's cap")
        #expect(after.models.contains { $0.id == "model:anthropic/claude-sonnet-5" && $0.apiCostUSD == 0.4 })
        #expect(after.sessions.contains { $0.name == "Second opinion" })
        #expect(!tracker.sample(), "it is not counted twice")

        // The same through the store's own delete (a session the user deletes right after a turn).
        store.apply(.usageUpdated(sessionID: "api", Usage(inputTokens: 5000, outputTokens: 1000, costUSD: 1.0)))
        await store.delete("api")
        #expect(store.session("api") == nil)
        #expect(tracker.spentToday(providerID: "openai") == 1.0)
    }

    #if os(macOS)
    /// The real helper path: `OneShotPromptRunner` (second opinions, ask_agent) makes a session on the engine, sends one
    /// prompt and deletes the session as soon as the turn ends. The store only sees the engine's events.
    @Test func aOneShotHelperRunIsCountedAlthoughItsSessionIsDeletedAtOnce() async throws {
        let engine = HelperUsageFakeEngine(name: "fake")
        let store = SessionStore(engine: engine)
        store.background.timerEnabled = false
        await store.start()
        defer { store.stopListening() }
        let fixed = now
        let tracker = UsageTracker(storage: InMemoryUsageStorage(), now: { fixed }, calendar: utc)
        tracker.setBilling(["anthropic": .apiKey])
        tracker.attach(to: store, sampling: false)
        #expect(tracker.report(.today).total.usage == .zero)

        let result = await OneShotPromptRunner.run(api: engine, directory: "/tmp/app", model: Self.anthropic, prompt: "Is this right?")
        #expect(result == .answered("Looks right."))
        let helperID = try #require(engine.helperSessionID)
        #expect(engine.calls.contains("delete:\(helperID)"))
        // Events reach the store in order, so once it has a session announced after the delete, the delete was applied.
        engine.send(.sessionCreated(EngineSession(id: "after", title: "After", directory: "/tmp/app", model: Self.anthropic, updated: now)))
        try await waitUntil("the store caught up with the engine's events") { store.session("after") != nil }

        #expect(store.session(helperID) == nil)
        #expect(tracker.spentToday(providerID: "anthropic") == 0.3)
        #expect(tracker.report(.today).total.tokens == 2500)
    }
    #endif

    @Test func unknownProvidersCountAsAPIKeysExceptTheSubscriptionEngines() {
        let tracker = UsageTracker(storage: InMemoryUsageStorage(), now: { Date() }, calendar: utc)
        #expect(tracker.billing(providerID: "somewhere", modelID: "m") == .apiKey)
        #expect(tracker.billing(providerID: ClaudeModels.subscriptionProviderID, modelID: "m") == .subscription)
        #expect(tracker.billing(providerID: "antigravity", modelID: "gemini") == .subscription)
        tracker.setBilling(["github-copilot/gpt-5.5": .subscription])
        #expect(tracker.billing(providerID: "github-copilot") == .subscription)
        #expect(tracker.billing(providerID: "github-copilot", modelID: "gpt-5.5") == .subscription)
    }
}

/// An engine that behaves like a real one around a helper run: it announces the session it makes, answers a prompt
/// with one line and its usage, and announces the delete.
private final class HelperUsageFakeEngine: RouterFakeEngine, @unchecked Sendable {
    var helperSessionID: String? { state.withLock { $0.sessions.last?.id } }

    override func createSession(directory: String, model: ModelRef?, agent: String?, permissionMode: PermissionMode,
                                parentID: String?) async throws -> EngineSession {
        let session = try await super.createSession(directory: directory, model: model, agent: agent, permissionMode: permissionMode,
                                                    parentID: parentID)
        send(.sessionCreated(session))
        return session
    }

    override func prompt(_ sessionID: String, text: String, files: [URL]) async throws {
        try await super.prompt(sessionID, text: text, files: files)
        send(.activity(sessionID: sessionID, .working))
        send(.textEnded(sessionID: sessionID, itemID: "answer", text: "Looks right."))
        send(.usageUpdated(sessionID: sessionID, Usage(inputTokens: 2000, outputTokens: 500, costUSD: 0.3)))
        send(.activity(sessionID: sessionID, .idle))
        send(.executionEnded(sessionID: sessionID, outcome: "completed", error: nil))
    }

    override func deleteSession(_ sessionID: String) async throws {
        try await super.deleteSession(sessionID)
        send(.sessionDeleted(sessionID: sessionID))
    }
}
