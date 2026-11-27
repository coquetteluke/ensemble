import Foundation
import Testing
@testable import EnsembleKit

/// The default model a new session starts on, where the folder defaults meet the local runtimes: a folder's model on
/// a runtime that is not running cannot run now, and with no default chosen the app takes a model a session can use,
/// the way the store chooses its own default (`chooseFallbackDefaultModel`).
@MainActor @Suite(.serialized) struct FolderDefaultUsabilityTests {
    private let gpt = ModelInfo(ref: ModelRef(providerID: "openai", id: "gpt-6"), name: "GPT-6", providerName: "OpenAI",
                                contextLimit: 400_000, supportsTools: true)
    private let coder = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"), name: "qwen2.5-coder:7b",
                                  providerName: "Ollama", contextLimit: 32_768, supportsTools: true)
    private let coderBase = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:3b-base"), name: "qwen2.5-coder:3b-base",
                                      providerName: "Ollama", contextLimit: 32_768, supportsTools: false)
    private let ollamaRunning = LocalProbeAnswer.running(version: "0.40.17", models: [.coder7b, .coder3bBase], defaultContext: nil)

    private func folder(_ name: String) -> String {
        "/tmp/ens-folder-default-\(UUID().uuidString.prefix(8))/\(name)"
    }

    private func makeStore(_ models: [ModelInfo]) -> (SessionStore, RouterFakeEngine) {
        let engine = RouterFakeEngine(name: "opencode")
        engine.state.withLock { $0.models = models }
        let store = SessionStore(engine: engine, threadLinksURL: nil)
        store.modelReloadDelay = .zero
        return (store, engine)
    }

    private func created(_ engine: RouterFakeEngine) -> [String] {
        engine.calls.filter { $0.hasPrefix("create:") }
    }

    @Test func aFolderDefaultOnARuntimeThatIsNotRunningFallsBackToTheAppDefault() async throws {
        let (store, engine) = makeStore([gpt, coder])
        await store.start()
        defer { store.stopListening() }
        store.defaultModel = gpt.ref
        let game = folder("game")
        store.folderRules.setDefaultModel(coder.ref, for: game)
        let probe = FakeProbe(["ollama": [ollamaRunning], "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe)
        store.watchLocalModels(center)
        await center.refresh()

        // Ollama answers: the folder's model is used.
        #expect(store.isFolderDefaultUsable(coder.ref))
        #expect(store.defaultModelChoice(forFolder: game).reason == .folderDefault(folder: FolderRules.key(game)!))

        // Ollama stops. The engine still lists the model, but it cannot run now: a new session there starts on the
        // app's default, says why, and Settings marks the entry.
        probe.set("ollama", .refused)
        await center.refresh(force: true)
        #expect(store.localProblem(for: coder.ref) == .runtimeNotRunning(runtime: "Ollama"))
        #expect(!store.isFolderDefaultUsable(coder.ref))
        let choice = store.defaultModelChoice(forFolder: game + "/levels")
        #expect(choice.model == gpt.ref)
        #expect(choice.reason == .folderDefaultUnavailable(folder: FolderRules.key(game)!, modelName: "qwen2.5-coder:7b"))
        _ = try await store.newSession(directory: game, model: nil, permissionMode: .ask)
        #expect(created(engine) == ["create:openai/gpt-6:nil"])
    }

    @Test func aFolderDefaultThatRunsWithoutToolsIsStillTheFoldersModel() async {
        // The user chose it for the folder; the new session page warns about it, the store does not swap it.
        let (store, _) = makeStore([gpt, coder, coderBase])
        await store.start()
        defer { store.stopListening() }
        store.defaultModel = gpt.ref
        let notes = folder("notes")
        store.folderRules.setDefaultModel(coderBase.ref, for: notes)
        let center = LocalModelsCenter.forTests(probe: FakeProbe(["ollama": [ollamaRunning], "lmstudio": [.refused]]))
        store.watchLocalModels(center)
        await center.refresh()
        #expect(store.localProblem(for: coderBase.ref) == .noToolCalling)
        #expect(store.isFolderDefaultUsable(coderBase.ref))
        #expect(store.defaultModel(forFolder: notes) == coderBase.ref)
    }

    @Test func withNoDefaultChosenANewSessionStartsOnAModelItCanUse() async throws {
        // The engine listed nothing at launch (it was still starting), so no default was chosen. Its list then comes
        // with a base model without tools first.
        let (store, engine) = makeStore([])
        await store.start()
        defer { store.stopListening() }
        engine.state.withLock { $0.models = [coderBase, coder, gpt] }
        await store.refreshProviders()
        #expect(store.models.map(\.ref) == [coderBase.ref, coder.ref, gpt.ref])

        #expect(store.appDefaultModel == coder.ref)
        let choice = store.defaultModelChoice(forFolder: folder("any"))
        #expect(choice.model == coder.ref)
        #expect(choice.reason == .appDefault)
        _ = try await store.newSession(directory: folder("any"), model: nil, permissionMode: .ask)
        #expect(created(engine) == ["create:ollama/qwen2.5-coder:7b:nil"])

        // Ollama is not running: the first usable model is the cloud one.
        let center = LocalModelsCenter.forTests(probe: FakeProbe(["ollama": [.refused], "lmstudio": [.refused]]))
        store.watchLocalModels(center)
        await center.refresh()
        #expect(store.appDefaultModel == gpt.ref)
        #expect(store.defaultModel(forFolder: folder("any")) == gpt.ref)

        // A default chosen in Settings is used as it is, even when it cannot run now.
        store.defaultModel = coder.ref
        #expect(store.appDefaultModel == coder.ref)
    }
}
