import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// An engine whose sessions report a scripted conversation length.
private final class FitFakeEngine: RouterFakeEngine, @unchecked Sendable {
    let usedTokens = Mutex(0)

    override func context(_ sessionID: String) async throws -> ContextBreakdown {
        ContextBreakdown(usedTokens: usedTokens.withLock { $0 }, limitTokens: 0, categories: [])
    }
}

/// The store's side of the default model per folder, the "First available" default, and the fit check before a
/// message, a model switch and a new session.
@MainActor
@Suite struct ModelChoiceStoreTests {
    private let qwenBase = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b-base"), name: "qwen2.5-coder:7b-base",
                                     providerName: "Ollama", contextLimit: 32_768, supportsTools: false, inputKinds: ["text"])
    private let qwen = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"), name: "qwen2.5-coder:7b",
                                 providerName: "Ollama", contextLimit: 32_768, supportsTools: true, inputKinds: ["text"])
    private let gpt = ModelInfo(ref: ModelRef(providerID: "openai", id: "gpt-6"), name: "GPT-6", providerName: "OpenAI",
                                contextLimit: 400_000, supportsTools: true, inputKinds: ["text", "image"])
    private let grok = ModelInfo(ref: ModelRef(providerID: "xai", id: "grok-5"), name: "Grok 5", providerName: "xAI",
                                 contextLimit: 256_000, available: false, supportsTools: true, inputKinds: ["text", "image"])
    private let opus = ModelInfo(ref: ModelRef(providerID: "claude-code", id: "opus"), name: "Opus 5.5", providerName: "Claude",
                                 contextLimit: 1_000_000, supportsTools: true, inputKinds: ["text", "image"])
    /// Not a real Claude model: a model on the other engine that cannot use tools, for the start-over case.
    private let chatOnly = ModelInfo(ref: ModelRef(providerID: "claude-code", id: "chat-only"), name: "Chat Only", providerName: "Claude",
                                     contextLimit: 16_000, supportsTools: false, inputKinds: ["text"])

    private let picture = URL(fileURLWithPath: "/tmp/ens-fit/screenshot.png")
    private let otherPicture = URL(fileURLWithPath: "/tmp/ens-fit/second.jpg")
    private let notes = URL(fileURLWithPath: "/tmp/ens-fit/notes.md")

    /// A folder path that is this test's own. Nothing is created on disk.
    private func folder(_ name: String = "proj") -> String {
        "/tmp/ens-fit-\(UUID().uuidString.prefix(8))/\(name)"
    }

    /// One OpenCode stand-in with the models on this Mac and a cloud model.
    private func makeStore(models: [ModelInfo]? = nil) async -> (SessionStore, FitFakeEngine) {
        let engine = FitFakeEngine(name: "opencode")
        let list = models ?? [grok, qwenBase, qwen, gpt]
        engine.state.withLock { $0.models = list }
        let store = SessionStore(engine: engine)
        await store.start()
        return (store, engine)
    }

    /// OpenCode and Claude stand-ins behind the router, as in the app.
    private func makeRoutedStore() async -> (SessionStore, FitFakeEngine, FitFakeEngine) {
        let openCode = FitFakeEngine(name: "opencode")
        let claude = FitFakeEngine(name: "claude")
        openCode.state.withLock { $0.models = [qwenBase, qwen, gpt] }
        claude.state.withLock { $0.models = [opus, chatOnly] }
        let router = EngineRouter(fallback: openCode)
        router.register(claude, providers: ["claude-code": .subscription], id: "claude", name: "Claude")
        let store = SessionStore(engine: router, threadLinksURL: nil)
        await store.start()
        return (store, openCode, claude)
    }

    private func created(_ engine: RouterFakeEngine) -> [String] {
        engine.calls.filter { $0.hasPrefix("create:") }
    }

    private func switched(_ engine: RouterFakeEngine) -> [String] {
        engine.calls.filter { $0.hasPrefix("switch:") }
    }

    // MARK: "First available" (the default model set to nothing)

    @Test func choosingFirstAvailableKeepsADefaultModelForNewSessions() async throws {
        let engine = FitFakeEngine(name: "opencode")
        engine.state.withLock { $0.models = [grok, qwen, gpt] }
        let store = SessionStore(engine: engine)
        // As the app does at launch from the saved setting.
        store.defaultModel = gpt.ref
        await store.start()
        defer { store.stopListening() }
        #expect(store.defaultModel == gpt.ref)

        // Settings, Default model, "First available": the app sets no model.
        store.defaultModel = nil
        // Grok is listed first but has no account, so the first model that can run is the default at once.
        #expect(store.defaultModel == qwen.ref)
        _ = try await store.newSession(directory: folder(), model: nil, permissionMode: .ask)
        #expect(created(engine) == ["create:ollama/qwen2.5-coder:7b:nil"])
        _ = try await store.createScheduledSession(directory: folder(), model: nil, permissionMode: .ask, title: "Nightly")
        #expect(created(engine).last == "create:ollama/qwen2.5-coder:7b:nil")
    }

    @Test func noDefaultBeforeTheModelsAreLoadedIsFilledInAtStart() async {
        let engine = FitFakeEngine(name: "opencode")
        engine.state.withLock { $0.models = [grok, gpt] }
        let store = SessionStore(engine: engine)
        store.defaultModel = nil
        #expect(store.defaultModel == nil)
        await store.start()
        defer { store.stopListening() }
        #expect(store.defaultModel == gpt.ref)
        // A chosen default is kept as it is.
        store.defaultModel = grok.ref
        #expect(store.defaultModel == grok.ref)
    }

    // MARK: The default model per folder

    @Test func aNewSessionInAFolderWithADefaultStartsOnIt() async throws {
        let (store, engine) = await makeStore()
        defer { store.stopListening() }
        store.defaultModel = gpt.ref
        let game = folder("game"), other = folder("other")
        store.folderRules.setDefaultModel(qwen.ref, for: game)

        #expect(store.defaultModel(forFolder: game) == qwen.ref)
        #expect(store.defaultModel(forFolder: game + "/levels/one") == qwen.ref)
        #expect(store.defaultModel(forFolder: other) == gpt.ref)

        _ = try await store.newSession(directory: game, model: nil, permissionMode: .ask)
        _ = try await store.newSession(directory: other, model: nil, permissionMode: .ask)
        // A model picked for the session wins over the folder's default.
        _ = try await store.newSession(directory: game, model: gpt.ref, permissionMode: .ask)
        #expect(created(engine) == ["create:ollama/qwen2.5-coder:7b:nil", "create:openai/gpt-6:nil", "create:openai/gpt-6:nil"])
    }

    @Test func aSessionCopyAndAScheduledRunUseTheProjectFoldersDefault() async throws {
        let (store, engine) = await makeStore()
        defer { store.stopListening() }
        store.defaultModel = gpt.ref
        let game = folder("game")
        store.folderRules.setDefaultModel(qwen.ref, for: game)

        let copy = SessionWorktreePaths.path(home: game, id: "abcd1234")
        #expect(store.defaultModel(forFolder: copy) == qwen.ref)
        // A rule on the copy's own folder would never be seen: the copy counts as its project folder.
        store.folderRules.setDefaultModel(gpt.ref, for: copy)
        #expect(store.defaultModel(forFolder: copy) == qwen.ref)

        _ = try await store.createScheduledSession(directory: game, model: nil, permissionMode: .ask, title: "Nightly")
        #expect(created(engine) == ["create:ollama/qwen2.5-coder:7b:nil"])
        // The spending cap of a scheduled run is checked against the model it will really start on.
        let task = ScheduledTask(name: "Nightly", prompt: "Run the tests", directory: game, model: nil, permissionMode: .ask)
        #expect(store.scheduleRefusal(for: task) == nil)
    }

    @Test func aFolderDefaultThatCannotRunFallsBackToTheAppDefaultAndSaysWhy() async {
        let (store, _) = await makeStore()
        defer { store.stopListening() }
        store.defaultModel = gpt.ref
        let game = folder("game")

        // Listed, but without an account.
        store.folderRules.setDefaultModel(grok.ref, for: game)
        var choice = store.defaultModelChoice(forFolder: game)
        #expect(choice.model == gpt.ref)
        #expect(choice.reason == .folderDefaultUnavailable(folder: FolderRules.key(game)!, modelName: "Grok 5"))
        #expect(!store.isFolderDefaultUsable(grok.ref))

        // Not listed any more (a model removed from Ollama).
        let gone = ModelRef(providerID: "ollama", id: "llama3.3:70b")
        store.folderRules.setDefaultModel(gone, for: game)
        choice = store.defaultModelChoice(forFolder: game)
        #expect(choice.model == gpt.ref)
        #expect(choice.reason == .folderDefaultUnavailable(folder: FolderRules.key(game)!, modelName: "llama3.3:70b"))

        // One that can run is taken, with the folder the rule is on.
        store.folderRules.setDefaultModel(qwen.ref, for: game)
        choice = store.defaultModelChoice(forFolder: game + "/levels")
        #expect(choice.model == qwen.ref)
        #expect(choice.reason == .folderDefault(folder: FolderRules.key(game)!))
        #expect(store.isFolderDefaultUsable(qwen.ref))
        #expect(store.defaultModelChoice(forFolder: folder("elsewhere")).reason == .appDefault)
    }

    @Test func beforeAnyModelIsListedTheFolderDefaultIsTakenAsItIs() {
        // Not started: no model list yet, so nothing says the folder's model is gone.
        let store = SessionStore(engine: FitFakeEngine(name: "opencode"))
        let game = folder("game")
        store.folderRules.setDefaultModel(qwen.ref, for: game)
        #expect(store.models.isEmpty)
        #expect(store.defaultModel(forFolder: game) == qwen.ref)
        #expect(store.defaultModel(forFolder: folder("other")) == nil)
    }

    // MARK: Why this model

    @Test func theReasonLinesAreShortSentences() {
        let lines: [(ModelPickReason, String)] = [
            (.folderDefault(folder: "/Users/me/notes"), "Default model for the folder notes."),
            (.appDefault, "The default model in Settings."),
            (.folderDefaultUnavailable(folder: "/Users/me/notes", modelName: "llama3.3:70b"),
             "The default model in Settings, because llama3.3:70b, the default for the folder notes, cannot run now."),
            (.stagedWhileWorking, "Picked while the agent was working, so it starts with your next message."),
            (.stagedForAnotherEngine, "Runs on another engine, so it starts with your next message from a summary of this conversation."),
        ]
        for (reason, expected) in lines {
            #expect(reason.line == expected)
            #expect(reason.line.hasSuffix(".") && !reason.line.contains("\u{2014}"), "\(reason.line)")
        }
    }

    @Test func aReasonIsKeptUntilTheModelIsPickedByHand() async throws {
        let (store, _) = await makeStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: qwen.ref, permissionMode: .ask)
        #expect(store.modelPickReason(for: session) == nil)
        store.noteModelPick(.folderDefault(folder: "/Users/me/notes"), for: session.id)
        #expect(store.modelPickReason(for: session) == .folderDefault(folder: "/Users/me/notes"))
        // The user picks another model: the app's reason for the old one is gone.
        #expect(await store.requestModelChange(gpt.ref, for: session.id) == .changed(.switched))
        #expect(store.modelPickReason(for: session) == nil)
    }

    @Test func aStagedModelSaysWhyItWaitsForTheNextMessage() async throws {
        let (store, _, _) = await makeRoutedStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: gpt.ref, permissionMode: .ask)
        await store.send("Fix the build", to: session.id)
        #expect(session.isWorking)
        // Same engine, but the agent is working.
        #expect(await store.requestModelChange(qwen.ref, for: session.id) == .changed(.stagedForNextMessage(qwen.ref)))
        #expect(store.modelPickReason(for: session) == .stagedWhileWorking)
        // A model on the Claude engine, in a conversation with history.
        #expect(await store.requestModelChange(opus.ref, for: session.id) == .changed(.stagedForNextMessage(opus.ref)))
        #expect(store.modelPickReason(for: session) == .stagedForAnotherEngine)
        store.clearStagedModel(for: session.id)
        #expect(store.modelPickReason(for: session) == nil)
    }

    // MARK: Fit: a new session

    @Test func aNewSessionOnAModelWithoutToolsIsWarnedAbout() async {
        let (store, _) = await makeStore()
        defer { store.stopListening() }
        store.defaultModel = gpt.ref
        let warnings = store.fitWarnings(forNewSessionOn: qwenBase.ref)
        #expect(warnings.map(\.problem) == [.noTools])
        #expect(warnings.first?.sentence == "qwen2.5-coder:7b-base cannot use tools, so it cannot work as an agent.")
        // The same maker on this Mac, before the app's default model.
        #expect(warnings.first?.alternative?.ref == qwen.ref)
        #expect(warnings.first?.canSendAnyway == false)
        #expect(store.fitWarnings(forNewSessionOn: qwen.ref).isEmpty)
        // A model the store does not list, and no model at all: nothing is known, nothing is said.
        #expect(store.fitWarnings(forNewSessionOn: ModelRef(providerID: "custom", id: "mystery")).isEmpty)
        #expect(store.fitWarnings(forNewSessionOn: nil).isEmpty)
    }

    @Test func aHelperOrARoomAgentIsJudgedByItsOwnUse() async throws {
        let (store, _) = await makeStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: qwenBase.ref, permissionMode: .ask)
        #expect(store.modelUse(for: session) == .agentSession)
        #expect(store.fitWarnings(forNextMessageIn: session.id).map(\.problem) == [.noTools])

        store.sessionAgentIDs[session.id] = [UUID()]
        #expect(store.modelUse(for: session) == .roomMember)
        #expect(store.fitWarnings(forNextMessageIn: session.id).first?.sentence
                == "qwen2.5-coder:7b-base cannot use tools, so it cannot work as an agent in a room.")

        // A hidden helper gives one answer: it needs no tools.
        store.sessionAgentIDs[session.id] = nil
        store.hiddenSessionIDs.insert(session.id)
        #expect(store.modelUse(for: session) == .helper)
        #expect(store.fitWarnings(forNextMessageIn: session.id).isEmpty)
    }

    // MARK: Fit: the next message

    @Test func anAttachedPictureWarnsOnAModelThatCannotReadIt() async throws {
        let (store, _) = await makeStore()
        defer { store.stopListening() }
        store.defaultModel = gpt.ref
        let session = try await store.newSession(directory: folder(), model: qwen.ref, permissionMode: .ask)
        #expect(store.fitWarnings(forNextMessageIn: session.id).isEmpty)
        // A file that is not a picture is no problem.
        #expect(store.fitWarnings(forNextMessageIn: session.id, files: [notes]).isEmpty)

        let warnings = store.fitWarnings(forNextMessageIn: session.id, files: [notes, picture])
        #expect(warnings.map(\.problem) == [.cannotReadPictures])
        #expect(warnings.first?.sentence == "qwen2.5-coder:7b cannot read pictures.")
        // No Qwen here reads pictures, so the app's default model is offered.
        #expect(warnings.first?.alternative?.ref == gpt.ref)
        #expect(warnings.first?.canSendAnyway == true)

        // "Send anyway" puts the warning away for these pictures only.
        store.acknowledgeFit(warnings, in: session.id, files: [notes, picture])
        #expect(store.fitWarnings(forNextMessageIn: session.id, files: [picture]).isEmpty)
        #expect(store.fitWarnings(forNextMessageIn: session.id, files: [picture, otherPicture]).map(\.problem) == [.cannotReadPictures])
        // Another session is not affected.
        let second = try await store.newSession(directory: folder(), model: qwen.ref, permissionMode: .ask)
        #expect(store.fitWarnings(forNextMessageIn: second.id, files: [picture]).map(\.problem) == [.cannotReadPictures])
    }

    @Test func aConversationLongerThanTheWindowWarnsOnceItsLengthIsKnown() async throws {
        let (store, engine) = await makeStore()
        defer { store.stopListening() }
        engine.usedTokens.withLock { $0 = 46_000 }
        let session = try await store.newSession(directory: folder(), model: qwen.ref, permissionMode: .ask)
        try await waitUntil("the conversation length read") { session.context?.usedTokens == 46_000 }
        let warnings = store.fitWarnings(forNextMessageIn: session.id)
        #expect(warnings.map(\.problem) == [.conversationTooLong(used: 46_000, window: 32_768)])
        #expect(warnings.first?.sentence == "This conversation is longer than qwen2.5-coder:7b can read (46k of 32.8k tokens).")
        #expect(warnings.first?.canSendAnyway == true)

        // Put away for this model in this session, and still shown for nothing else.
        store.acknowledgeFit(warnings, in: session.id)
        #expect(store.fitWarnings(forNextMessageIn: session.id).isEmpty)
        #expect(store.fitWarnings(forNextMessageIn: session.id, files: [picture]).map(\.problem) == [.cannotReadPictures])
    }

    @Test func anUnknownConversationLengthIsNoProblem() async throws {
        let (store, _) = await makeStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: qwen.ref, permissionMode: .ask)
        // The engine reports 0 used tokens here: not known yet.
        try await waitUntil("the panel data read") { session.context != nil }
        #expect(store.fitWarnings(forNextMessageIn: session.id).isEmpty)
        #expect(store.fitWarnings(forSwitching: session.id, to: qwenBase.ref).map(\.problem) == [.noTools])
    }

    @Test func theStagedModelIsTheOneJudgedForTheNextMessage() async throws {
        let (store, _) = await makeStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: gpt.ref, permissionMode: .ask)
        await store.send("Fix the build", to: session.id)
        // The agent is working, so the pick is staged for the next message.
        #expect(await store.changeModel(qwen.ref, for: session.id) == .stagedForNextMessage(qwen.ref))
        #expect(session.info.model == gpt.ref)
        #expect(store.fitWarnings(forNextMessageIn: session.id, files: [picture]).map(\.model) == [qwen.ref])
        store.clearStagedModel(for: session.id)
        #expect(store.fitWarnings(forNextMessageIn: session.id, files: [picture]).isEmpty)
    }

    // MARK: Fit: before a model switch

    @Test func pickingAModelWithoutToolsWarnsBeforeAnythingChanges() async throws {
        let (store, engine) = await makeStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: gpt.ref, permissionMode: .ask)

        let answer = await store.requestModelChange(qwenBase.ref, for: session.id)
        guard case .warned(let pending) = answer else {
            Issue.record("expected a warning, got \(answer)")
            return
        }
        #expect(pending.model == qwenBase.ref)
        #expect(pending.sessionID == session.id)
        #expect(pending.warnings.map(\.problem) == [.noTools])
        #expect(pending.warnings.first?.alternative?.ref == qwen.ref)
        #expect(store.pendingModelSwitch(for: session.id) == pending)
        // Nothing reached the engine and the session is where it was.
        #expect(switched(engine).isEmpty)
        #expect(session.info.model == gpt.ref)
        #expect(store.stagedModel(for: session.id) == nil)
    }

    @Test func switchAnywayMakesTheSwitchAndDoesNotWarnAgain() async throws {
        let (store, engine) = await makeStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: gpt.ref, permissionMode: .ask)
        _ = await store.requestModelChange(qwenBase.ref, for: session.id)

        #expect(await store.confirmModelChange(for: session.id) == .switched)
        #expect(switched(engine) == ["switch:\(session.id):ollama/qwen2.5-coder:7b-base"])
        #expect(session.info.model == qwenBase.ref)
        #expect(store.pendingModelSwitch(for: session.id) == nil)
        // The bar above the message box stays quiet about what was just agreed to.
        #expect(store.fitWarnings(forNextMessageIn: session.id).isEmpty)
        // Nothing waits any more.
        #expect(await store.confirmModelChange(for: session.id) == nil)

        // Back and forth: the answer given for this model in this session still holds.
        #expect(await store.requestModelChange(gpt.ref, for: session.id) == .changed(.switched))
        #expect(await store.requestModelChange(qwenBase.ref, for: session.id) == .changed(.switched))
    }

    @Test func keepingTheModelDropsTheSwitch() async throws {
        let (store, engine) = await makeStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: gpt.ref, permissionMode: .ask)
        _ = await store.requestModelChange(qwenBase.ref, for: session.id)
        store.cancelModelChange(for: session.id)
        #expect(store.pendingModelSwitch(for: session.id) == nil)
        #expect(switched(engine).isEmpty)
        #expect(session.info.model == gpt.ref)
        // Not agreed to, so the next try warns again.
        guard case .warned = await store.requestModelChange(qwenBase.ref, for: session.id) else {
            Issue.record("expected a warning the second time")
            return
        }
    }

    @Test func aModelThatFitsSwitchesAtOnceAndReplacesAWaitingWarning() async throws {
        let (store, engine) = await makeStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: gpt.ref, permissionMode: .ask)
        _ = await store.requestModelChange(qwenBase.ref, for: session.id)
        #expect(store.pendingModelSwitch(for: session.id) != nil)

        // The alternative the warning named.
        #expect(await store.requestModelChange(qwen.ref, for: session.id) == .changed(.switched))
        #expect(store.pendingModelSwitch(for: session.id) == nil)
        #expect(switched(engine) == ["switch:\(session.id):ollama/qwen2.5-coder:7b"])
    }

    @Test func aPictureInTheDraftWarnsBeforeSwitchingToAModelThatCannotReadIt() async throws {
        let (store, engine) = await makeStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: gpt.ref, permissionMode: .ask)
        guard case .warned(let pending) = await store.requestModelChange(qwen.ref, for: session.id, files: [picture]) else {
            Issue.record("expected a warning")
            return
        }
        #expect(pending.warnings.map(\.problem) == [.cannotReadPictures])
        // "Switch anyway" with the picture still attached: it is not said twice.
        #expect(await store.confirmModelChange(for: session.id, files: [picture]) == .switched)
        #expect(store.fitWarnings(forNextMessageIn: session.id, files: [picture]).isEmpty)
        #expect(store.fitWarnings(forNextMessageIn: session.id, files: [otherPicture]).map(\.problem) == [.cannotReadPictures])
        #expect(switched(engine).count == 1)
    }

    @Test func aLongConversationWarnsBeforeMovingToASmallerWindowOnTheSameEngine() async throws {
        let (store, openCode, _) = await makeRoutedStore()
        defer { store.stopListening() }
        openCode.usedTokens.withLock { $0 = 46_000 }
        store.defaultModel = gpt.ref
        let session = try await store.newSession(directory: folder(), model: gpt.ref, permissionMode: .ask)
        try await waitUntil("the conversation length read") { session.context?.usedTokens == 46_000 }
        // On GPT-6 the conversation fits.
        #expect(store.fitWarnings(forNextMessageIn: session.id).isEmpty)

        guard case .warned(let pending) = await store.requestModelChange(qwen.ref, for: session.id) else {
            Issue.record("expected a warning")
            return
        }
        #expect(pending.warnings.map(\.problem) == [.conversationTooLong(used: 46_000, window: 32_768)])
        // No Qwen has the room. The app's default has, but it is the model the session is on: keeping it is offered
        // as Keep, not as the model to switch to.
        #expect(store.defaultModel == gpt.ref)
        #expect(pending.warnings.first?.alternative == nil)
        #expect(switched(openCode).isEmpty)

        // With Opus as the app's default, that is the one offered.
        store.defaultModel = opus.ref
        guard case .warned(let again) = await store.requestModelChange(qwen.ref, for: session.id) else {
            Issue.record("expected a warning")
            return
        }
        #expect(again.warnings.first?.alternative?.ref == opus.ref)
    }

    @Test func aModelOnAnotherEngineIsNotJudgedByThisConversationsLength() async throws {
        let (store, openCode, _) = await makeRoutedStore()
        defer { store.stopListening() }
        openCode.usedTokens.withLock { $0 = 46_000 }
        let session = try await store.newSession(directory: folder(), model: gpt.ref, permissionMode: .ask)
        await store.send("Fix the build", to: session.id)
        openCode.send(.executionEnded(sessionID: session.id, outcome: "completed", error: nil))
        openCode.send(.activity(sessionID: session.id, .idle))
        try await waitUntil("the turn finished and the length read") { !session.isWorking && session.context?.usedTokens == 46_000 }

        // Chat Only has a 16k window, but it runs on Claude and would start from a summary: only its tools are named.
        #expect(store.fitWarnings(forSwitching: session.id, to: chatOnly.ref).map(\.problem) == [.noTools])
        // Opus fits, so the pick goes through: staged, because the other engine starts with the next message.
        #expect(await store.requestModelChange(opus.ref, for: session.id) == .changed(.stagedForNextMessage(opus.ref)))
    }

    @Test func pickingTheModelTheSessionIsOnNeverWarns() async throws {
        let (store, engine) = await makeStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: qwenBase.ref, permissionMode: .ask)
        // The session is already on the model without tools: picking it again only cancels a staged switch.
        #expect(store.fitWarnings(forSwitching: session.id, to: qwenBase.ref).isEmpty)
        #expect(await store.requestModelChange(qwenBase.ref, for: session.id) == .changed(.switched))
        // An effort level is a variant of the same model.
        #expect(store.fitWarnings(forSwitching: session.id, to: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b-base", variant: "high")).isEmpty)
        #expect(switched(engine).isEmpty)
        // The standing warning is the next message's.
        #expect(store.fitWarnings(forNextMessageIn: session.id).map(\.problem) == [.noTools])
    }

    @Test func anEmptySessionStartedOverKeepsTheAnswerOnItsReplacement() async throws {
        let (store, openCode, claude) = await makeRoutedStore()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: folder(), model: gpt.ref, permissionMode: .ask)
        guard case .warned = await store.requestModelChange(chatOnly.ref, for: session.id) else {
            Issue.record("expected a warning")
            return
        }
        #expect(created(claude).isEmpty)
        // An empty session moves to the other engine by starting over there.
        guard case .restarted(let from, let to)? = await store.confirmModelChange(for: session.id) else {
            Issue.record("expected the session to start over on the Claude engine")
            return
        }
        #expect(from == session.id)
        #expect(created(claude) == ["create:claude-code/chat-only:nil"])
        #expect(openCode.calls.contains("delete:\(session.id)"))
        // The answer went with it: the new session does not warn about what was agreed to a moment ago.
        #expect(store.session(to)?.info.model == chatOnly.ref)
        #expect(store.fitWarnings(forNextMessageIn: to).isEmpty)
        #expect(store.pendingModelSwitch(for: to) == nil)
    }

    @Test func aWarningForASessionThatIsGoneIsNoWarning() async {
        let (store, _) = await makeStore()
        defer { store.stopListening() }
        #expect(store.fitWarnings(forNextMessageIn: "missing", files: [picture]).isEmpty)
        #expect(store.fitWarnings(forSwitching: "missing", to: qwenBase.ref).isEmpty)
        #expect(await store.confirmModelChange(for: "missing") == nil)
        #expect(await store.requestModelChange(qwenBase.ref, for: "missing") == .changed(.failed))
    }
}
