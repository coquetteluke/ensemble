import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// Counts how often the model list is read, and can hold a read open.
private final class ModelListFakeEngine: RouterFakeEngine, @unchecked Sendable {
    let reads = Mutex(0)
    let gate = Mutex<(held: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    var modelReads: Int { reads.withLock { $0 } }
    func setModels(_ models: [ModelInfo]) { state.withLock { $0.models = models } }

    func hold() { gate.withLock { $0.held = true } }
    func release() {
        let waiters = gate.withLock { gate -> [CheckedContinuation<Void, Never>] in
            gate.held = false
            defer { gate.waiters = [] }
            return gate.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    override func models() async throws -> [ModelInfo] {
        reads.withLock { $0 += 1 }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let held = gate.withLock { gate -> Bool in
                if gate.held { gate.waiters.append(continuation) }
                return gate.held
            }
            if !held { continuation.resume() }
        }
        return try await super.models()
    }
}

/// Its model list can be made to fail, as when the engine is restarting.
private final class FailingModelListEngine: RouterFakeEngine, @unchecked Sendable {
    let fail = Mutex(false)
    let reads = Mutex(0)

    override func models() async throws -> [ModelInfo] {
        reads.withLock { $0 += 1 }
        if fail.withLock({ $0 }) { throw URLError(.cannotConnectToHost) }
        return try await super.models()
    }
}

@MainActor @Suite(.serialized) struct SessionStoreLocalModelsTests {
    private let opus = ModelInfo(ref: ModelRef(providerID: "claude-code", id: "opus"), name: "Opus 5.5", providerName: "Claude", supportsTools: true)
    private let free = ModelInfo(ref: ModelRef(providerID: "opencode", id: "big-pickle"), name: "Big Pickle", providerName: "OpenCode", supportsTools: true)
    private let gemma = ModelInfo(ref: ModelRef(providerID: "lmstudio", id: "gemma-4-12b-it"), name: "Gemma 4 12B Instruct",
                                  providerName: "LM Studio", contextLimit: 16384, supportsTools: true)
    private let coder = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"), name: "qwen2.5-coder:7b",
                                  providerName: "Ollama", contextLimit: 32768, supportsTools: true)
    private let coderBase = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:3b-base"), name: "qwen2.5-coder:3b-base",
                                      providerName: "Ollama", contextLimit: 32768, supportsTools: false)
    private let ollamaRunning = LocalProbeAnswer.running(version: "0.40.17", models: [.coder7b, .coder3bBase], defaultContext: nil)

    private func makeStore(_ models: [ModelInfo]) -> (SessionStore, ModelListFakeEngine) {
        let engine = ModelListFakeEngine(name: "opencode")
        engine.setModels(models)
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        // The real wait is a second; the tests check the folding of a burst, not the length of the wait.
        store.modelReloadDelay = .zero
        return (store, engine)
    }

    // MARK: Freshness

    @Test func theEnginesModelEventsReloadTheList() async throws {
        #expect(SessionStore.modelListEventTypes == ["model.updated", "provider.updated", "config.updated"])
        for type in ["model.updated", "provider.updated", "config.updated"] {
            let (store, engine) = makeStore([opus])
            await store.start()
            #expect(store.models == [opus], "\(type)")
            let before = engine.modelReads
            // Ollama was started after launch: the engine found it and says so.
            engine.setModels([opus, coder])
            engine.send(.other(type: type))
            try await waitUntil("\(type) to reload the models") { store.models == [opus, coder] }
            #expect(engine.modelReads == before + 1, "\(type)")
            store.stopListening()
        }
    }

    @Test func otherEventsDoNotReloadTheList() async throws {
        let (store, engine) = makeStore([opus])
        await store.start()
        let before = engine.modelReads
        engine.setModels([opus, coder])
        for type in ["session.updated", "server.connected", "model.default", "shell.started", "integration.updated", "claude.rate_limit", ""] {
            store.apply(.other(type: type))
            #expect(store.modelReloadTask == nil, "\(type)")
        }
        #expect(engine.modelReads == before)
        #expect(store.models == [opus])
        store.stopListening()
    }

    @Test func aBurstOfEventsReloadsOnce() async throws {
        let (store, engine) = makeStore([opus])
        await store.start()
        let before = engine.modelReads
        engine.setModels([opus, coder, gemma])
        // The engine sends several when one runtime appears: its provider, then each of its models.
        for type in ["provider.updated", "model.updated", "model.updated", "config.updated", "model.updated"] {
            store.apply(.other(type: type))
        }
        #expect(store.modelReloadTask != nil)
        try await waitUntil("the reload") { store.models.count == 3 && store.modelReloadTask == nil }
        #expect(engine.modelReads == before + 1)
        store.stopListening()
    }

    @Test func anEventDuringAReloadReloadsAgain() async throws {
        let (store, engine) = makeStore([opus])
        await store.start()
        let before = engine.modelReads
        engine.hold()
        store.apply(.other(type: "provider.updated"))
        try await waitUntil("the first reload to read the list") { engine.modelReads == before + 1 }
        // The list changes while the first reload is still reading the old one.
        engine.setModels([opus, coder])
        store.apply(.other(type: "model.updated"))
        try await waitUntil("the second reload to read the list") { engine.modelReads == before + 2 }
        engine.release()
        try await waitUntil("both reloads to end") { store.models == [opus, coder] && store.modelReloadTask == nil }
        #expect(engine.modelReads == before + 2)
        store.stopListening()
    }

    @Test func theReloadWaitsASecondForTheBurstToEnd() {
        let store = SessionStore(engine: ModelListFakeEngine(name: "opencode"), threadLinksURL: nil)
        #expect(store.modelReloadDelay == .seconds(1))
    }

    @Test func aFailedReloadKeepsTheList() async throws {
        let engine = FailingModelListEngine(name: "opencode")
        engine.state.withLock { $0.models = [opus, coder] }
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        store.modelReloadDelay = .zero
        await store.start()
        let before = engine.reads.withLock { $0 }
        engine.fail.withLock { $0 = true }
        store.apply(.other(type: "model.updated"))
        try await waitUntil("the failed reload") { engine.reads.withLock { $0 } == before + 1 && store.modelReloadTask == nil }
        #expect(store.models == [opus, coder])
        store.stopListening()
    }

    // MARK: Usable or not

    @Test func aLocalModelWhoseRuntimeDoesNotAnswerStaysListedAndIsNotUsable() async throws {
        let (store, _) = makeStore([opus, gemma, coder, coderBase])
        await store.start()
        // Nothing looks at the runtimes yet: every listed model that can call tools counts as usable, as before.
        #expect(store.localModels == nil)
        #expect(store.localProblem(for: gemma.ref) == nil)
        #expect(store.models.map(store.isUsable) == [true, true, true, false])

        let probe = FakeProbe(["ollama": [ollamaRunning], "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe, launcher: FakeLauncher(existing: ["/Applications/LM Studio.app"]))
        store.watchLocalModels(center)
        #expect(store.localModels === center)
        // Not checked yet: nothing is held against a model.
        #expect(store.models.map(store.isUsable) == [true, true, true, false])
        await center.refresh()

        // The engine still lists LM Studio's model. It stays in the list, with the reason it cannot be used.
        #expect(store.models == [opus, gemma, coder, coderBase])
        #expect(store.localProblem(for: gemma.ref) == .runtimeNotRunning(runtime: "LM Studio"))
        #expect(store.localProblem(for: gemma.ref)?.text == "LM Studio is not running")
        #expect(store.localProblem(for: coder.ref) == nil)
        #expect(store.localProblem(for: coderBase.ref) == .noToolCalling)
        #expect(store.localProblem(for: opus.ref) == nil)
        #expect(store.localProblem(for: nil) == nil)
        #expect(store.models.map(store.isUsable) == [true, false, true, false])

        // Ollama is quit, LM Studio's server is started.
        probe.set("ollama", .refused)
        probe.set("lmstudio", .running(version: nil, models: [LocalModel(serverID: "lmstudio", modelID: "gemma-4-12b-it", tools: .yes)], defaultContext: nil))
        await center.refresh(force: true)
        #expect(store.localProblem(for: gemma.ref) == nil)
        #expect(store.localProblem(for: coder.ref) == .runtimeNotRunning(runtime: "Ollama"))
        #expect(store.localProblem(for: coderBase.ref) == .runtimeNotRunning(runtime: "Ollama"))
        #expect(store.models.map(store.isUsable) == [true, true, false, false])
        #expect(store.models.count == 4)

        store.watchLocalModels(nil)
        #expect(store.localProblem(for: coder.ref) == nil)
        store.stopListening()
    }

    @Test func aModelWhoseProviderIsNotSignedInIsNotUsable() async {
        var signedOut = free
        signedOut.available = false
        var unknownTools = free
        unknownTools.supportsTools = nil
        let (store, _) = makeStore([])
        #expect(!store.isUsable(signedOut))
        #expect(store.isUsable(free))
        // Unknown is not "no".
        #expect(store.isUsable(unknownTools))
        #expect(!store.isUsable(coderBase))
    }

    @Test func theCenterReadsAndReloadsTheStoresList() async throws {
        let (store, engine) = makeStore([opus])
        await store.start()
        let probe = FakeProbe(["ollama": [ollamaRunning], "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe)
        store.watchLocalModels(center)
        // Ollama runs and has two models the store's list does not show: the event was missed. The center notices
        // and has the store read the engine's list again.
        engine.setModels([opus, coder, coderBase])
        let before = engine.modelReads
        await center.refresh()
        #expect(engine.modelReads == before + 1)
        #expect(store.models == [opus, coder, coderBase])
        #expect(center.entries(forServer: "ollama", engineModels: store.models).map(\.problem) == [nil, .noToolCalling])
        // In step now: nothing more is reloaded.
        await center.refresh(force: true)
        #expect(engine.modelReads == before + 1)
        store.stopListening()
    }

    // MARK: The default model

    @Test func theDefaultModelTheStoreChoosesSkipsModelsThatCannotBeUsed() async {
        // The engine lists LM Studio first, though its server is off, then a base model that cannot call tools.
        let (store, _) = makeStore([gemma, coderBase, coder, free])
        let probe = FakeProbe(["ollama": [ollamaRunning], "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe)
        store.watchLocalModels(center)
        await center.refresh()
        await store.start()
        #expect(store.defaultModel == coder.ref)
        store.stopListening()
    }

    @Test func theChosenDefaultIsChosenAgainWhenItsRuntimeTurnsOutNotToAnswer() async {
        let (store, _) = makeStore([gemma, coderBase, coder, free])
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe)
        store.watchLocalModels(center)
        // The store starts before the runtimes were looked at, as at launch.
        await store.start()
        #expect(store.defaultModel == gemma.ref)
        await center.refresh()
        // Neither runtime answers: the first model that can be used is the free one.
        #expect(store.defaultModel == free.ref)
        // A runtime coming back does not move the default again.
        probe.set("lmstudio", .running(version: nil, models: [LocalModel(serverID: "lmstudio", modelID: "gemma-4-12b-it", tools: .yes)], defaultContext: nil))
        await center.refresh(force: true)
        #expect(store.defaultModel == free.ref)
        store.stopListening()
    }

    @Test func aDefaultTheUserChoseIsNeverChanged() async {
        let (store, _) = makeStore([gemma, coder, free])
        store.defaultModel = coder.ref
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe)
        store.watchLocalModels(center)
        await store.start()
        await center.refresh()
        // Ollama does not answer, and this is still the model the user asked for: it is shown with its reason.
        #expect(store.defaultModel == coder.ref)
        #expect(store.localProblem(for: store.defaultModel) == .runtimeNotRunning(runtime: "Ollama"))

        // The same when the user picks a model after the store had chosen one itself.
        let (other, _) = makeStore([gemma, coder, free])
        let otherProbe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused]])
        let otherCenter = LocalModelsCenter.forTests(probe: otherProbe)
        other.watchLocalModels(otherCenter)
        await other.start()
        #expect(other.defaultModel == gemma.ref)
        other.defaultModel = coder.ref
        await otherCenter.refresh()
        #expect(other.defaultModel == coder.ref)
        // Even the model the store had chosen first is the user's choice once the user picks it: LM Studio still does
        // not answer, Ollama comes up, and the default stays where the user put it.
        other.defaultModel = gemma.ref
        otherProbe.set("ollama", ollamaRunning)
        await otherCenter.refresh(force: true)
        #expect(otherCenter.status(for: "ollama")?.isRunning == true)
        #expect(other.defaultModel == gemma.ref)
        store.stopListening()
        other.stopListening()
    }

    @Test func pickingExactlyTheModelTheStoreHadChosenMakesItTheUsersChoice() async {
        // The store chose qwen on Ollama itself; the user then picks that same model in Settings.
        let (store, _) = makeStore([coder, free])
        let probe = FakeProbe(["ollama": [ollamaRunning], "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe)
        store.watchLocalModels(center)
        await center.refresh()
        await store.start()
        #expect(store.defaultModel == coder.ref)
        store.defaultModel = coder.ref
        // Ollama stops: the default stays where the user put it, shown with its reason.
        probe.set("ollama", .refused)
        await center.refresh(force: true)
        #expect(store.localProblem(for: coder.ref) == .runtimeNotRunning(runtime: "Ollama"))
        #expect(store.defaultModel == coder.ref)
        store.stopListening()

        // Without the user's pick the store's own choice moves on, as before.
        let (other, _) = makeStore([coder, free])
        let otherProbe = FakeProbe(["ollama": [ollamaRunning], "lmstudio": [.refused]])
        let otherCenter = LocalModelsCenter.forTests(probe: otherProbe)
        other.watchLocalModels(otherCenter)
        await otherCenter.refresh()
        await other.start()
        #expect(other.defaultModel == coder.ref)
        otherProbe.set("ollama", .refused)
        await otherCenter.refresh(force: true)
        #expect(other.defaultModel == free.ref)
        other.stopListening()
    }

    @Test func modelsThatArriveAfterTheLoadFillInTheDefault() async {
        // The engine listed nothing at launch (it was still starting), so no default could be chosen.
        let (store, engine) = makeStore([])
        await store.start()
        defer { store.stopListening() }
        #expect(store.defaultModel == nil)
        // Its list comes later, with a base model that cannot call tools first.
        engine.setModels([coderBase, coder, free])
        await store.refreshProviders()
        #expect(store.defaultModel == coder.ref)
        // That default is the store's own choice: it moves on when Ollama turns out not to answer.
        let center = LocalModelsCenter.forTests(probe: FakeProbe(["ollama": [.refused], "lmstudio": [.refused]]))
        store.watchLocalModels(center)
        await center.refresh()
        #expect(store.defaultModel == free.ref)
    }

    @Test func withNothingUsableTheFirstSignedInModelIsStillTheDefault() async {
        let (store, _) = makeStore([coderBase, gemma])
        let center = LocalModelsCenter.forTests(probe: FakeProbe(["ollama": [.refused], "lmstudio": [.refused]]))
        store.watchLocalModels(center)
        await center.refresh()
        await store.start()
        #expect(store.defaultModel == coderBase.ref)
        store.stopListening()
    }

    @Test func aSeededStoreChoosesItsDefaultTheSameWay() {
        let store = SessionStore(engine: PreviewEngine(), threadLinksURL: nil)
        store.seed(StoreSeed(models: [coderBase, coder, free]))
        #expect(store.defaultModel == coder.ref)
        let empty = SessionStore(engine: PreviewEngine(), threadLinksURL: nil)
        empty.defaultModel = coder.ref
        empty.seed(StoreSeed())
        #expect(empty.defaultModel == nil)
    }
}
