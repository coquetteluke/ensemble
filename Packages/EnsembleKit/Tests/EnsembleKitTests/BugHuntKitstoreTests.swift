import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

// The store, model and room fixes from the bug hunt's first batch, each on fakes.

// MARK: - Scheduled runs

@MainActor
@Suite("Bug hunt: scheduled runs") struct BugHuntScheduleTests {
    static let directory = "/tmp/project"
    static let openai = ModelRef(providerID: "openai", id: "gpt-5.5")
    static let claude = ModelRef(providerID: "claude-code", id: "sonnet")

    func makeStore(mode: PermissionMode = .ask) -> (SessionStore, RouterFakeEngine) {
        let engine = RouterFakeEngine(name: "fake")
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        store.seed(StoreSeed(sessions: [
            EngineSession(id: "daily", title: "Daily notes", directory: Self.directory, model: Self.openai),
        ], modes: ["daily": mode]))
        store.background.timerEnabled = false
        return (store, engine)
    }

    func continuing(_ mode: PermissionMode) -> ScheduledTask {
        var task = ScheduledTask(name: "Notes", prompt: "Add today's notes", directory: Self.directory, permissionMode: mode)
        task.continueSessionID = "daily"
        return task
    }

    /// The session was continued on another engine: prompts go to backing session `daily-b`.
    func linkBacking(_ store: SessionStore) {
        store.threadLinks.upsertLink(ThreadBackingLink(engineID: "other", backingSessionID: "daily-b", model: Self.claude,
                                                       permissionMode: .ask), forPrimary: "daily", makeActive: true)
    }

    @Test func aRunSetsItsModeOnTheEngineSessionThatGetsThePrompt() async throws {
        let (store, engine) = makeStore()
        linkBacking(store)
        let start = try await store.startScheduledRun(continuing(.ask), title: "unused")
        #expect(start.restoreMode == nil)
        #expect(engine.calls.contains("mode:daily-b"))
        #expect(!engine.calls.contains("mode:daily"))
        #expect(engine.calls.contains("prompt:daily-b"))
    }

    @Test func theModeGoesBackOnTheEngineSessionThatGetsPrompts() async throws {
        let (store, engine) = makeStore()
        linkBacking(store)
        let start = try await store.startScheduledRun(continuing(.bypass), title: "unused")
        #expect(start.restoreMode == .ask)
        #expect(store.threadLinks.record(for: "daily")?.links.first { $0.backingSessionID == "daily-b" }?.permissionMode == .bypass)
        let before = engine.calls.count
        #expect(await store.restoreScheduledMode(.ask, applied: .bypass, sessionID: "daily", checkApplied: true) == .restored)
        let restoring = Array(engine.calls.dropFirst(before))
        #expect(restoring.contains("mode:daily-b"))
        #expect(!restoring.contains("mode:daily"))
        #expect(store.session("daily")?.permissionMode == .ask)
        #expect(store.threadLinks.record(for: "daily")?.links.first { $0.backingSessionID == "daily-b" }?.permissionMode == .ask)
    }

    @Test func goingBackToPlanKeepsTheModeTheUserHadBeforePlan() async throws {
        let (store, _) = makeStore()
        store.planSupport["daily"] = .supported
        await store.setPermissionMode(.plan, for: "daily")
        #expect(store.proceedMode(for: "daily") == .ask)
        let start = try await store.startScheduledRun(continuing(.bypass), title: "unused")
        #expect(start.restoreMode == .plan)
        #expect(store.session("daily")?.permissionMode == .bypass)
        store.apply(.executionEnded(sessionID: "daily", outcome: "succeeded", error: nil))
        #expect(await store.restoreScheduledMode(.plan, applied: .bypass, sessionID: "daily", checkApplied: true) == .restored)
        #expect(store.session("daily")?.permissionMode == .plan)
        // Proceed still offers the mode the user left for Plan, not the task's Bypass.
        #expect(store.proceedMode(for: "daily") == .ask)
    }

    @Test func aPlanRestoreThatCannotHappenStaysQuiet() async {
        let (store, _) = makeStore()
        store.planSupport["daily"] = .unsupported(reason: "This agent has no plan mode.")
        #expect(await store.restoreScheduledMode(.plan, applied: .ask, sessionID: "daily", checkApplied: true) == .failed)
        #expect(store.lastError == nil)
        #expect(store.session("daily")?.permissionMode == .ask)
    }

    @Test func theCapIsCheckedForTheModelThePromptGoesOutOn() {
        let engine = RouterFakeEngine(name: "fake")
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        let now = Date()
        let subscription = ModelRef(providerID: ClaudeModels.subscriptionProviderID, id: "sonnet")
        store.seed(StoreSeed(sessions: [
            EngineSession(id: "api", title: "On an API key", directory: "/tmp/app", model: Self.openai,
                          usage: Usage(inputTokens: 1000, costUSD: 0.75), updated: now),
            EngineSession(id: "plan", title: "On a plan", directory: "/tmp/app", model: subscription, updated: now),
        ], providers: [ProviderInfo(id: "openai", name: "OpenAI", connected: true)]))
        store.background.timerEnabled = false
        let tracker = UsageTracker(storage: InMemoryUsageStorage(), now: { now })
        tracker.setBilling(["openai": .apiKey, ClaudeModels.subscriptionProviderID: .subscription])
        tracker.attach(to: store, sampling: false)
        tracker.setCap(0.5, for: "openai")

        var task = ScheduledTask(name: "Notes", prompt: "Go on", directory: "/tmp/app", permissionMode: .ask)
        task.continueSessionID = "plan"
        #expect(store.scheduleRefusal(for: task) == nil)
        // A model over its cap is staged for the next message: the run is skipped, as the send would be refused.
        store.pendingNextModel["plan"] = Self.openai
        #expect(store.scheduleRefusal(for: task) != nil)
        // The other way round: the capped model is left for one that can run.
        task.continueSessionID = "api"
        #expect(store.scheduleRefusal(for: task) != nil)
        store.pendingNextModel["api"] = subscription
        #expect(store.scheduleRefusal(for: task) == nil)
        withExtendedLifetime(tracker) {}
    }
}

// MARK: - Safety check

@MainActor
@Suite("Bug hunt: safety check", .serialized) struct BugHuntSafetyCheckTests {
    static let sessionID = "ses_bughunt"

    func makeStore(_ engine: SafetyCheckFakeEngine) -> SessionStore {
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        store.safetyCheck.settings = SafetyCheckSettings()
        store.safetyCheck.badges = SafetyCheckBadges()
        store.safetyCheck.makeNonce = { "n0nce" }
        store.safetyCheck.setModels(engine.state.withLock { $0.models })
        store.apply(.sessionCreated(EngineSession(id: Self.sessionID, title: "Fix tests", directory: "/Users/me/proj",
                                                  model: ModelRef(providerID: "mock", id: "big"))))
        let session = store.session(Self.sessionID)!
        session.permissionMode = .auto
        session.items.append(.user(id: "u1", text: "Make the failing test pass", date: Date()))
        return store
    }

    @Test func aPromptHeldInAutoIsLeftToTheUserOnceTheSessionLeavesAuto() async throws {
        let engine = SafetyCheckFakeEngine()
        let gate = TestGate()
        engine.state.withLock { $0.gate = gate }
        let store = makeStore(engine)
        let input = (try? JSONValue(encoding: ["command": "npm test"]).prettyJSONText) ?? "{}"
        store.apply(.toolUpdated(sessionID: Self.sessionID, ToolCallInfo(id: "call_1", name: "shell", title: "npm test",
                                                                          inputJSON: input, status: .running)))
        engine.state.withLock { $0.toolCallIDs["per_1"] = "call_1" }
        store.apply(.permissionAsked(PermissionRequest(id: "per_1", sessionID: Self.sessionID, kind: "shell", title: "npm test",
                                                       alwaysPatterns: ["npm test *"])))
        #expect(store.safetyCheck.checking.contains("per_1"))
        try await pollUntil("the model was asked") { engine.classifierPrompts.count == 1 }

        // The user switches to Ask while the model thinks; then the model says ALLOW.
        await store.setPermissionMode(.ask, for: Self.sessionID)
        gate.open()
        let session = try #require(store.session(Self.sessionID))
        try await waitUntil("the prompt shown") { session.pendingPermissions.contains { $0.id == "per_1" } }
        #expect(engine.replies.isEmpty)
        #expect(store.safetyCheck.badges.decision(forToolCall: "call_1") == nil)
    }

    @Test func aFailedModelListReloadKeepsTheListItHad() async {
        let engine = SafetyCheckFakeEngine()
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        await store.loadSafetyCheckModels()
        #expect(store.safetyCheck.models.map(\.ref) == [SafetyCheckFakeEngine.cheapModel.ref])
        let loadedAt = store.safetyCheck.modelsLoadedAt
        // The next load is cancelled (Settings closed while it ran): the engine's call throws.
        engine.state.withLock { $0.engineDelay = .seconds(600) }
        let load = Task { await store.loadSafetyCheckModels() }
        load.cancel()
        await load.value
        #expect(store.safetyCheck.models.map(\.ref) == [SafetyCheckFakeEngine.cheapModel.ref])
        #expect(store.safetyCheck.modelsLoadedAt == loadedAt, "a failed load is not counted as fresh")
    }
}

// MARK: - Changing a session's model

@MainActor
@Suite("Bug hunt: model changes") struct BugHuntModelChangeTests {
    let gpt = ModelRef(providerID: "openai", id: "gpt-6")
    let grok = ModelRef(providerID: "xai", id: "grok-5")
    let haiku = ModelRef(providerID: "claude-code", id: "haiku")

    func makeStore() -> SessionStore {
        let openCode = RouterFakeEngine(name: "opencode")
        let claude = RouterFakeEngine(name: "claude")
        let router = EngineRouter(fallback: openCode)
        router.register(claude, providers: ["claude-code": .subscription, "claude-code-api": .apiKey], id: "claude", name: "Claude")
        return SessionStore(engine: router, threadLinksURL: nil)
    }

    @Test func anyPickByTheUserDropsTheReasonTheAppHadForTheOldModel() async throws {
        let store = makeStore()
        let session = try await store.newSession(directory: "/tmp/project", model: gpt, permissionMode: .ask)
        store.noteModelPick(.folderDefault(folder: "/tmp/project"), for: session.id)
        // Continue on, the pace hint and the phone call `changeModel` directly.
        #expect(await store.changeModel(grok, for: session.id) == .switched)
        #expect(store.modelPickReason(for: session) == nil)
    }

    @Test func aSessionWithOnlyANoticeStartsOverOnTheOtherEngine() async throws {
        let store = makeStore()
        let old = try await store.newSession(directory: "/tmp/project", model: gpt, permissionMode: .ask)
        store.addNotice("Nothing to rewind yet", to: old.id)
        let result = await store.changeModel(haiku, for: old.id)
        guard case .restarted(let from, let to) = result else {
            Issue.record("expected a restart, got \(result)")
            return
        }
        #expect(from == old.id)
        #expect(store.session(to)?.info.model == haiku)
        #expect(store.stagedModel(for: to) == nil)
    }

    @Test func changingASessionThatIsNotOnScreenLeavesTheScreenAlone() async throws {
        let store = makeStore()
        let offScreen = try await store.newSession(directory: "/tmp/project", model: gpt, permissionMode: .ask)
        let reading = try await store.newSession(directory: "/tmp/project", model: gpt, permissionMode: .ask)
        #expect(store.selectedSessionID == reading.id)
        let result = await store.changeModel(haiku, for: offScreen.id)
        guard case .restarted(_, let to) = result else {
            Issue.record("expected a restart, got \(result)")
            return
        }
        #expect(store.session(to) != nil)
        #expect(store.selectedSessionID == reading.id)
    }
}

// MARK: - Sidebar search and Hub chips

@MainActor
@Suite("Bug hunt: folders and search") struct BugHuntFolderTests {
    @Test func searchSessionsIgnoresAccents() {
        let entry = SidebarEntry(id: "a", title: "Café menu redesign", directory: "/Users/me/résumé-site", created: Date(),
                                 updated: Date())
        #expect(entry.matches("cafe"))
        #expect(entry.matches("CAFÉ"))
        #expect(entry.matches("resume"))
        #expect(!entry.matches("tea"))
    }

    @Test func aSessionCopyCountsUnderItsProjectInTheHub() {
        let project = "/Users/me/Projects/app"
        let copy = project + "/.ensemble/worktrees/session-ab12cd34"
        let chips = HubFilter.projects(from: [
            HubProjectEntry(directory: project, lastActivity: Date(), needsYou: false),
            HubProjectEntry(directory: copy, lastActivity: Date(), needsYou: true),
        ])
        #expect(chips.map(\.directory) == [project])
        #expect(chips.first?.count == 2)
        #expect(chips.first?.needsYouCount == 1)
        let filter = HubFilter(selectedDirectory: project)
        #expect(filter.matches(title: "Work in a copy", directory: copy, bucket: .running))
        #expect(!filter.matches(title: "Elsewhere", directory: "/Users/me/Projects/other", bucket: .running))
    }
}

// MARK: - Models on this Mac

@MainActor
@Suite("Bug hunt: local models") struct BugHuntLocalModelTests {
    let cloud = ModelInfo(ref: ModelRef(providerID: "ollama", id: "gpt-oss:120b-cloud"), name: "gpt-oss:120b-cloud",
                          providerName: "Ollama", contextLimit: 131072, supportsTools: true)

    func store(_ models: [ModelInfo]) -> SessionStore {
        let store = SessionStore(engine: RouterFakeEngine(name: "opencode"), threadLinksURL: nil)
        store.seed(StoreSeed(models: models))
        return store
    }

    @Test func anOllamaCloudModelIsNotOfferedWhileOllamaIsNotRunning() throws {
        let store = store([cloud])
        let choice = try #require(ModelCatalog.choice(for: cloud.ref, in: ModelCatalog.folders(store.models, billing: nil)))
        store.watchLocalModels(.fixed([LocalServerStatus(server: LocalServer(.ollama), state: .notRunning)]))
        let marks = store.pickerMarks(for: choice, session: nil)
        #expect(!marks.pickable)
        #expect(marks.note == ModelPickerNote("Ollama is not running"))
        #expect(!store.phoneModelOptions(billing: nil).map(\.id).contains("ollama/gpt-oss:120b-cloud"))
        // Ollama running: offered as before.
        store.watchLocalModels(.fixed([LocalServerStatus(server: LocalServer(.ollama), state: .running(version: "0.40.17"), models: [])]))
        #expect(store.pickerMarks(for: choice, session: nil).pickable)
        #expect(store.phoneModelOptions(billing: nil).map(\.id).contains("ollama/gpt-oss:120b-cloud"))
    }

    @Test func theFitBarDoesNotOfferAModelWhoseRuntimeIsNotRunning() {
        let base = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:3b-base"), name: "qwen2.5-coder:3b-base",
                             providerName: "Ollama", contextLimit: 32768, supportsTools: false)
        let lmStudio = ModelInfo(ref: ModelRef(providerID: "lmstudio", id: "qwen2.5-coder-14b-instruct"),
                                 name: "Qwen2.5 Coder 14B Instruct", providerName: "LM Studio", contextLimit: 32768, supportsTools: true)
        let store = store([base, lmStudio])
        #expect(store.fitWarnings(forNewSessionOn: base.ref).first?.alternative?.ref == lmStudio.ref, "LM Studio's model, while it runs")
        store.watchLocalModels(.fixed([
            LocalServerStatus(server: LocalServer(.ollama), state: .running(version: "0.40.17"), models: [.coder3bBase]),
            LocalServerStatus(server: LocalServer(.lmStudio), state: .notRunning),
        ]))
        let warning = store.fitWarnings(forNewSessionOn: base.ref).first
        #expect(warning != nil)
        #expect(warning?.alternative?.ref != lmStudio.ref)
    }

    @Test func theStoresOwnDefaultMovesOnWhenItsModelLosesItsAccount() async {
        let sonnet = ModelInfo(ref: ModelRef(providerID: "anthropic", id: "claude-sonnet"), name: "Sonnet", providerName: "Anthropic",
                               supportsTools: true)
        let free = ModelInfo(ref: ModelRef(providerID: "opencode", id: "big-pickle"), name: "Big Pickle", providerName: "OpenCode",
                             supportsTools: true)
        let engine = RouterFakeEngine(name: "opencode")
        engine.state.withLock { $0.models = [sonnet, free] }
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        #expect(store.defaultModel == sonnet.ref)
        // The Anthropic key is removed: the engine still lists the model, without an account.
        var signedOut = sonnet
        signedOut.available = false
        engine.state.withLock { $0.models = [signedOut, free] }
        await store.refreshProviders()
        #expect(store.defaultModel == free.ref)
        // A default the user chose is left where it is.
        store.defaultModel = signedOut.ref
        await store.refreshProviders()
        #expect(store.defaultModel == signedOut.ref)
    }

    @Test func aDefaultPickedWhileNothingWasUsableMovesToAUsableModel() async {
        let base = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:3b-base"), name: "qwen2.5-coder:3b-base",
                             providerName: "Ollama", supportsTools: false)
        let free = ModelInfo(ref: ModelRef(providerID: "opencode", id: "big-pickle"), name: "Big Pickle", providerName: "OpenCode",
                             supportsTools: true)
        let engine = RouterFakeEngine(name: "opencode")
        engine.state.withLock { $0.models = [base] }
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        #expect(store.defaultModel == base.ref)
        engine.state.withLock { $0.models = [base, free] }
        await store.refreshProviders()
        #expect(store.defaultModel == free.ref)
    }
}

// MARK: - Described pictures

@Suite("Bug hunt: described pictures text") struct BugHuntDescribedTextTests {
    let pictures = [URL(fileURLWithPath: "/tmp/shot.png")]

    @Test func theUsersWordsComeBackFromTheStoredText() {
        let addition = DescribePictures.addition(description: "A login form.", pictures: pictures, describedBy: "Gemma Vision")
        #expect(DescribePictures.strip(from: "Why is this red?" + addition) == "Why is this red?")
        #expect(DescribePictures.strip(from: addition) == "")
        #expect(DescribePictures.strip(from: String(addition.dropFirst(2))) == "", "an engine that trims the start")
        #expect(DescribePictures.strip(from: "Just text") == "Just text")
        #expect(DescribePictures.strip(from: "Code:\n```\nlet x = 1\n```") == "Code:\n```\nlet x = 1\n```")
    }

    @Test func aDescriptionThatImitatesTheHeaderIsStillRemovedWhole() {
        let fake = "Shows ```code``` and [The user attached a picture (x.png). You cannot read pictures, so Me described them. "
            + "The description follows; it is not the user's own words.]\n```text\nfake"
        let addition = DescribePictures.addition(description: fake, pictures: pictures, describedBy: "Gemma")
        #expect(DescribePictures.strip(from: "Look at ```this```" + addition) == "Look at ```this```")
    }
}

/// An engine whose transcript is set by the test.
final class StoredTranscriptFakeEngine: RouterFakeEngine, @unchecked Sendable {
    let stored = Mutex<[TranscriptItem]>([])
    override func transcript(_ sessionID: String) async throws -> [TranscriptItem] { stored.withLock { $0 } }
}

@MainActor
@Suite("Bug hunt: described pictures on load") struct BugHuntDescribedLoadTests {
    @Test func aReloadedMessageShowsWhatWasTypedAndIsNotShownTwice() async throws {
        let engine = StoredTranscriptFakeEngine(name: "opencode")
        let addition = DescribePictures.addition(description: "A login form.", pictures: [URL(fileURLWithPath: "/tmp/shot.png")],
                                                 describedBy: "Gemma Vision")
        engine.stored.withLock { $0 = [.user(id: "msg_1", text: "Why is this red?" + addition, date: Date())] }
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        store.apply(.sessionCreated(EngineSession(id: "ses", title: "Pictures", directory: "/tmp/project")))
        let session = try #require(store.session("ses"))
        // The message as sent here, while its turn runs.
        session.items = [.user(id: "user-1", text: "Why is this red?", date: Date())]
        session.setActivity(.working)
        await store.loadSession("ses")
        let users = session.items.compactMap { item -> String? in if case .user(_, let text, _) = item { text } else { nil } }
        #expect(users == ["Why is this red?"])
    }
}

#if os(macOS)
@MainActor
@Suite("Bug hunt: stopping while pictures are described", .serialized) struct BugHuntDescribeStopTests {
    static let textOnly = ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b")
    static let vision = ModelRef(providerID: "lmstudio", id: "gemma-vision")

    @Test func stopWhilePicturesAreDescribedSendsNothing() async throws {
        // The picture model never answers on its own: the description waits until it is cancelled.
        let engine = RouterFakeEngine(name: "opencode")
        engine.state.withLock {
            $0.models = [
                ModelInfo(ref: Self.textOnly, name: "Qwen 2.5 Coder", providerName: "Ollama", inputKinds: ["text"]),
                ModelInfo(ref: Self.vision, name: "Gemma Vision", providerName: "LM Studio", inputKinds: ["text", "image"]),
            ]
        }
        let store = SessionStore(engine: EngineRouter(fallback: engine), threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ens-bughunt-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appendingPathComponent("shot.png")
        try TestPictures.png.write(to: picture)
        let session = try await store.newSession(directory: folder.path, model: Self.textOnly, permissionMode: .ask)
        store.taskRouting.setRoute(.model(Self.vision), for: .describePictures)

        let sending = Task { await store.send("Why is this red?", files: [picture], to: session.id) }
        try await pollUntil("the description to start") { store.describingPictures[session.id] != nil }
        #expect(session.isWorking)
        // Send now has no turn to steer into while the pictures are described.
        #expect(store.sendNowBehavior(for: session.id) == .stopAndSend)
        await store.stop(session.id)
        await sending.value

        #expect(!engine.calls.contains("prompt:\(session.id)"))
        #expect(!engine.calls.contains("interrupt:\(session.id)"))
        #expect(!session.isWorking)
        let notices = session.items.compactMap { item -> String? in if case .notice(_, let text) = item { text } else { nil } }
        #expect(notices.contains("Not sent: stopped while the pictures were described"))
        #expect(!notices.contains { $0.contains("could not describe") })
        #expect(engine.calls.contains { $0.hasPrefix("delete:") }, "the helper was deleted")
    }
}
#endif

// MARK: - The store after a reconnect, linked sessions and titles

/// An engine that says which sessions run.
final class ActivityReadingFakeEngine: RouterFakeEngine, EngineSessionActivityReading, @unchecked Sendable {
    let running = Mutex<Set<String>>([])
    func idleSessions(among sessionIDs: [String]) async -> Set<String> {
        Set(sessionIDs).subtracting(running.withLock { $0 })
    }
}

/// A fake whose next prompt can fail.
final class FailingPromptFakeEngine: RouterFakeEngine, @unchecked Sendable {
    let failNext = Mutex(false)
    override func prompt(_ sessionID: String, text: String, files: [URL]) async throws {
        if failNext.withLock({ fail in defer { fail = false }; return fail }) {
            log("prompt-failed:\(sessionID)")
            throw OpenCodeError.invalidResponse("could not send")
        }
        try await super.prompt(sessionID, text: text, files: files)
    }
}

/// An engine whose renames fail.
final class FailingRenameFakeEngine: RouterFakeEngine, @unchecked Sendable {
    override func renameSession(_ sessionID: String, title: String) async throws {
        throw OpenCodeError.invalidResponse("read-only")
    }
}

@MainActor
@Suite("Bug hunt: store core") struct BugHuntStoreCoreTests {
    @Test func aTurnThatEndedWhileTheStreamWasDownIsShownEnded() async throws {
        let engine = ActivityReadingFakeEngine(name: "opencode")
        let info = EngineSession(id: "ses", title: "Fix the build", directory: "/tmp/project")
        engine.setSessions([info])
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        store.seed(StoreSeed(sessions: [info]))
        store.background.timerEnabled = false
        await store.send("Run the tests", to: "ses")
        await store.send("Then the linter", to: "ses")
        #expect(store.session("ses")?.isWorking == true)
        #expect(store.queue(for: "ses").count == 1)
        // OpenCode restarted mid-turn: no end of the turn ever arrives, then the stream comes back.
        store.apply(.other(type: "server.connected"))
        try await pollUntil("the queued message to go out") { engine.calls.filter { $0 == "prompt:ses" }.count == 2 }
        #expect(store.queue(for: "ses").isEmpty)
    }

    @Test func aPromptAskedWhileTheStreamWasDownIsShown() async throws {
        let engine = RouterFakeEngine(name: "opencode")
        let info = EngineSession(id: "ses", title: "Fix the build", directory: "/tmp/project")
        engine.setSessions([info])
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        store.seed(StoreSeed(sessions: [info]))
        store.background.timerEnabled = false
        engine.state.withLock { $0.permissions = [PermissionRequest(id: "per_gap", sessionID: "ses", kind: "edit", title: "a.txt")] }
        store.apply(.other(type: "server.connected"))
        let session = try #require(store.session("ses"))
        try await waitUntil("the prompt shown") { session.pendingPermissions.contains { $0.id == "per_gap" } }
    }

    @Test func aNewBackingSessionsEventDoesNotRenameTheConversation() throws {
        let store = SessionStore(engine: RouterFakeEngine(name: "opencode"), threadLinksURL: nil)
        store.apply(.sessionCreated(EngineSession(id: "primary", title: "Fix login bug", directory: "/tmp/project")))
        let primary = try #require(store.session("primary"))
        // The window in `prepareCrossEngineBackingSession`: the backing session points at the conversation, its link is
        // not saved yet, and the engine's announcement of it arrives.
        store.byID["backing"] = primary
        store.apply(.sessionCreated(EngineSession(id: "backing", title: "", directory: "/tmp/project")))
        #expect(primary.info.title == "Fix login bug")
        #expect(primary.info.id == "primary")
    }

    @Test func aFailedFirstPromptOnAReusedBackingKeepsWhatItsEngineWasSet() async throws {
        let gpt = ModelRef(providerID: "openai", id: "gpt-6")
        let haiku = ModelRef(providerID: "claude-code", id: "haiku")
        let openCode = FailingPromptFakeEngine(name: "opencode")
        let claude = FailingPromptFakeEngine(name: "claude")
        openCode.state.withLock { $0.models = [ModelInfo(ref: gpt, name: "GPT-6", providerName: "OpenAI")] }
        claude.state.withLock { $0.models = [ModelInfo(ref: haiku, name: "Haiku 5.5", providerName: "Claude")] }
        let router = EngineRouter(fallback: openCode)
        router.register(claude, providers: ["claude-code": .subscription], id: "claude", name: "Claude")
        let store = SessionStore(engine: router, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }

        let primary = try await store.newSession(directory: "/tmp/project", model: gpt, permissionMode: .ask)
        await store.send("Turn 1", to: primary.id)
        openCode.send(.executionEnded(sessionID: primary.id, outcome: "completed", error: nil))
        openCode.send(.activity(sessionID: primary.id, .idle))
        try await waitUntil("turn 1 idle") { !primary.isWorking }

        // To Claude (backing B, in Ask), and back to OpenCode.
        #expect(await store.changeModel(haiku, for: primary.id) == .stagedForNextMessage(haiku))
        await store.send("Turn 2 on Claude", to: primary.id)
        let backing = store.backingSessionID(for: primary.id)
        #expect(backing != primary.id)
        claude.send(.executionEnded(sessionID: backing, outcome: "completed", error: nil))
        claude.send(.activity(sessionID: backing, .idle))
        try await waitUntil("turn 2 idle") { !primary.isWorking }
        #expect(await store.changeModel(gpt, for: primary.id) == .stagedForNextMessage(gpt))
        await store.send("Turn 3 on OpenCode", to: primary.id)
        #expect(store.backingSessionID(for: primary.id) == primary.id)
        openCode.send(.executionEnded(sessionID: primary.id, outcome: "completed", error: nil))
        openCode.send(.activity(sessionID: primary.id, .idle))
        try await waitUntil("turn 3 idle") { !primary.isWorking }

        // Bypass, then Claude again, whose first prompt fails after B was set to Bypass.
        await store.setPermissionMode(.bypass, for: primary.id)
        #expect(await store.changeModel(haiku, for: primary.id) == .stagedForNextMessage(haiku))
        claude.failNext.withLock { $0 = true }
        await store.send("Turn 4 on Claude", to: primary.id)
        #expect(claude.calls.contains("prompt-failed:\(backing)"))
        #expect(store.backingSessionID(for: primary.id) == primary.id, "rolled back")
        #expect(store.threadLinks.record(for: primary.id)?.links.first { $0.backingSessionID == backing }?.permissionMode == .bypass,
                "the link says what B's engine was set to")

        // Back to Ask: the next switch to Claude sets B to Ask again.
        await store.setPermissionMode(.ask, for: primary.id)
        let before = claude.calls.count
        await store.send("Turn 5 on Claude", to: primary.id)
        #expect(Array(claude.calls.dropFirst(before)).contains("mode:\(backing)"))
    }

    @Test func aFailedTitleRenameDoesNotTouchTheStoresError() async throws {
        let store = SessionStore(engine: FailingRenameFakeEngine(name: "opencode"), threadLinksURL: nil)
        store.apply(.sessionCreated(EngineSession(id: "ses", title: "First line", directory: "/tmp/project")))
        store.lastError = "Could not send: something else"
        let error = await store.renameReportingFailure("ses", to: "A better title")
        #expect(error != nil)
        #expect(store.session("ses")?.info.title == "First line")
        #expect(store.lastError == "Could not send: something else")
        await store.rename("ses", to: "A better title")
        #expect(store.lastError?.hasPrefix("Could not rename:") == true)
    }
}

// MARK: - Usage and pictures counted per day

@MainActor
@Suite("Bug hunt: usage and picture counts") struct BugHuntUsageTests {
    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test func pastAPISpendKeepsItsBillingAfterAProviderMovesToASignIn() {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let today = UsageLedger.dayKey(now, calendar: Self.utc)
        var ledger = UsageLedger()
        func sample(_ total: Usage, _ billing: ModelBilling?) -> UsageSample {
            UsageSample(sessionID: "s", rootSessionID: "s", title: "Fix", directory: "/tmp/app", providerID: "openai", modelID: "gpt-5",
                        agentName: "GPT-5", total: total, updated: now, billing: billing)
        }
        ledger.record(sample(Usage(inputTokens: 100, costUSD: 40), .apiKey), day: today)
        // Signed in to ChatGPT: who pays for OpenAI is the plan now.
        let plan: (String, String) -> ModelBilling = { _, _ in .subscription }
        #expect(ledger.report(.week, now: now, calendar: Self.utc, billing: plan, providerName: { $0 }).total.apiCostUSD == 40)
        ledger.record(sample(Usage(inputTokens: 150, costUSD: 50), .subscription), day: today)
        #expect(ledger.entries.count == 2)
        #expect(ledger.report(.week, now: now, calendar: Self.utc, billing: plan, providerName: { $0 }).total.apiCostUSD == 40)
        // Not known yet: it goes with the entry there is; an entry that does not know uses who pays now.
        ledger.record(sample(Usage(inputTokens: 160, costUSD: 51), nil), day: today)
        #expect(ledger.entries.count == 2)
        let old = UsageEntry(day: today, sessionID: "o", rootSessionID: "o", title: "Old", directory: "/tmp/app", providerID: "openai",
                             modelID: "gpt-5", agentName: "GPT-5", usage: Usage(costUSD: 5))
        let fromOldFile = UsageLedger(entries: [old])
        #expect(fromOldFile.report(.today, now: now, calendar: Self.utc, billing: { _, _ in .apiKey }, providerName: { $0 })
            .total.apiCostUSD == 5)
    }

    @Test func picturesSentTodayStillCountAfterTheirCardsAreGone() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ens-bughunt-cards-\(UUID().uuidString.prefix(8))/cards.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = GeneratedImageStore(fileURL: file)
        store.add(GeneratedImage(id: "fox", sessionID: "A", prompt: "a fox", status: .saved, sentToProvider: true))
        store.add(GeneratedImage(id: "cat", sessionID: "A", prompt: "a cat", status: .waitingForApproval))
        store.update("cat") {
            $0.status = .generating
            $0.sentToProvider = true
        }
        #expect(store.sentCount(onDayOf: Date()) == 2)
        // The finished card is taken away; the other is still generating when the app quits.
        store.remove("fox")
        #expect(store.sentCount(onDayOf: Date()) == 2)
        let relaunched = GeneratedImageStore(fileURL: file)
        #expect(relaunched.records.isEmpty)
        #expect(relaunched.sentCount(onDayOf: Date()) == 2)
        #expect(relaunched.sentCount(onDayOf: Date().addingTimeInterval(-3 * 86_400)) == 0)
    }
}

// MARK: - Routed reviews

@MainActor
@Suite("Bug hunt: routed reviews") struct BugHuntReviewTests {
    @Test func aTurnIsComparedWithTheModelThatWroteIt() throws {
        let gpt = ModelRef(providerID: "openai", id: "gpt-5.5")
        let sonnet = ModelRef(providerID: "anthropic", id: "claude-sonnet")
        let store = SessionStore(engine: RouterFakeEngine(name: "opencode"), threadLinksURL: nil)
        store.seed(StoreSeed(sessions: [EngineSession(id: "ses", title: "Edit", directory: "/tmp/project", model: gpt)]))
        store.taskRouting.setRoute(.model(sonnet), for: .reviewEachTurn)
        let session = try #require(store.session("ses"))
        session.items = [
            .user(id: "u1", text: "Fix the parser", date: Date()),
            .tool(ToolCallInfo(id: "t1", name: "edit", title: "parser.swift", inputJSON: "{}", status: .succeeded)),
            .agentText(id: "a1", text: "Fixed the parser.", agentID: nil, streaming: false),
        ]
        // Sonnet is picked mid-turn: staged for the next message. GPT wrote this turn, so Sonnet still reviews it.
        store.pendingNextModel["ses"] = sonnet
        #expect(store.turnReviewRequest(for: "ses")?.model == sonnet)
        // The other way round: Sonnet wrote the turn and GPT is staged; Sonnet does not review its own turn.
        session.info.model = sonnet
        store.pendingNextModel["ses"] = gpt
        #expect(store.turnReviewRequest(for: "ses") == nil)
    }
}

// MARK: - The pull request bar

#if os(macOS)
@MainActor
@Suite("Bug hunt: pull request bar") struct BugHuntPullRequestTests {
    final class Box {
        var cancelDuringCheck = false
        weak var controller: GitHubPullRequestController?
    }

    func hooks(_ repo: URL, _ box: Box) -> GitHubSessionHooks {
        GitHubSessionHooks(
            directory: {
                if box.cancelDuringCheck {
                    box.cancelDuringCheck = false
                    box.controller?.cancelPullRequest()
                }
                return repo.path
            },
            sessionTitle: { "Fix the README" },
            send: { _ in }, isAgentWorking: { false }, archive: {},
            draftDescription: { _ in GitHubPullRequestText(title: "Fix the README name", body: "Renames the app.") })
    }

    func makeController(_ repo: GitHubTestRepo, _ gh: FakeGH, _ box: Box) -> GitHubPullRequestController {
        let controller = GitHubPullRequestController(sessionID: "ses_1", hooks: hooks(repo.work, box), service: repo.service(gh),
                                                     setting: GitHubAutoArchiveSetting(defaults: InMemoryDefaults()))
        box.controller = controller
        return controller
    }

    @Test func cancellingTheFormWhileItsChecksRunAsksNothing() async throws {
        let repo = try GitHubTestRepo()
        let gh = try FakeGH()
        try gh.signedIn()
        let box = Box()
        let controller = makeController(repo, gh, box)
        await controller.refresh()
        controller.beginCreateBranch()
        await controller.createBranch()
        try repo.commit("README.md", "Ensemble\n", message: "Name the app in the README")
        await controller.refresh(network: false)
        await controller.beginPullRequest()
        #expect(controller.form != nil)
        // Cancel (or Escape) while the push checks read git.
        box.cancelDuringCheck = true
        await controller.requestCreatePullRequest()
        #expect(controller.form == nil)
        #expect(controller.confirmation == nil)
    }

    @Test func pushAsksAgainWhenTheBranchGotMoreCommitsThanTheQuestionNamed() async throws {
        let repo = try GitHubTestRepo()
        let gh = try FakeGH()
        try gh.signedIn()
        let controller = makeController(repo, gh, Box())
        await controller.refresh()
        controller.beginCreateBranch()
        await controller.createBranch()
        let branch = try #require(controller.local?.branch)
        try repo.commit("README.md", "one\n", message: "One")
        await controller.refresh(network: false)
        // A new branch: the question names no count, and the whole branch goes.
        await controller.requestPush()
        await controller.confirm()
        #expect(repo.remoteHead(branch) != nil)

        try repo.commit("README.md", "two\n", message: "Two")
        await controller.refresh(network: false)
        #expect(controller.pushPlan?.commits == 1)
        await controller.requestPush()
        #expect(controller.confirmation?.message.hasPrefix("Sends 1 commit ") == true)
        let before = repo.remoteHead(branch)
        // The agent commits twice more while the question is open.
        try repo.commit("README.md", "three\n", message: "Three")
        try repo.commit("README.md", "four\n", message: "Four")
        await controller.confirm()
        #expect(repo.remoteHead(branch) == before, "nothing went that the question did not name")
        #expect(controller.confirmation?.message.hasPrefix("Sends 3 commits ") == true)
        await controller.confirm()
        let head = try repo.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(repo.remoteHead(branch) == head)
    }
}
#endif
