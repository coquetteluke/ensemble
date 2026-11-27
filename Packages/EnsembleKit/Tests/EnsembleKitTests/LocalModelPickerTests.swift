import Foundation
import Testing
@testable import EnsembleKit

// The model picker's and Settings' view of models on this Mac: the catalog without a billing map, the runtime groups,
// the words, the row marks, and the iPhone's model list.

private func info(_ provider: String, _ id: String, _ name: String? = nil, providerName: String? = nil, context: Int? = nil,
                  available: Bool = true, tools: Bool? = nil) -> ModelInfo {
    ModelInfo(ref: ModelRef(providerID: provider, id: id), name: name ?? id, providerName: providerName ?? provider,
              contextLimit: context, available: available, supportsTools: tools)
}

/// The engine's list on the Mac the local captures come from: three Ollama tags, one LM Studio model, one Ollama cloud
/// model, and two models of other kinds.
private let opus = info("claude-code", "opus", "Opus 5.5", providerName: "Claude (your subscription)", context: 1_000_000, tools: true)
private let coder7b = info("ollama", "qwen2.5-coder:7b", providerName: "Ollama", context: 32768, tools: true)
private let coder3bBase = info("ollama", "qwen2.5-coder:3b-base", providerName: "Ollama", context: 32768, tools: false)
private let coder7bBase = info("ollama", "qwen2.5-coder:7b-base", providerName: "Ollama", context: 32768, tools: false)
private let gemma = info("lmstudio", "gemma-4-12b-it", "Gemma 4 12B Instruct", providerName: "LM Studio", context: 16384, tools: true)
private let cloud = info("ollama", "gpt-oss:120b-cloud", providerName: "Ollama", context: 131072, tools: true)
private let pickle = info("opencode", "big-pickle", "Big Pickle", providerName: "OpenCode Zen", context: 200_000, tools: true)
private let engineList = [opus, coder3bBase, coder7b, coder7bBase, gemma, cloud, pickle]

@Suite struct LocalModelCatalogTests {
    @Test func localRuntimesAreOnThisMacBeforeTheBillingMapArrives() throws {
        let folders = ModelCatalog.folders(engineList, billing: nil)
        let local = try #require(folders.first { $0.maker == .local })
        // Every tag is its own row, named as the runtime names it.
        #expect(Set(local.all.map(\.name)) == ["qwen2.5-coder:3b-base", "qwen2.5-coder:7b", "qwen2.5-coder:7b-base", "Gemma 4 12B Instruct"])
        #expect(local.all.allSatisfy { $0.routes.count == 1 && $0.routes[0].billing == .local })
        // Ollama's cloud model runs elsewhere, so it is not on this Mac.
        #expect(!local.all.contains { $0.contains(cloud.ref) })
        #expect(ModelCatalog.choice(for: cloud.ref, in: folders)?.routes.first?.billing == .apiKey)
    }

    @Test func aModelOnThisMacResolvesToItselfWithoutABillingMap() {
        let folders = ModelCatalog.folders(engineList, billing: nil)
        for model in [coder7b, coder3bBase, coder7bBase, gemma] {
            #expect(ModelCatalog.resolvedRef(for: model.ref, in: folders) == model.ref, "\(model.ref)")
        }
    }

    @Test func aBillingMapThatDoesNotNameARuntimeKeepsItOnThisMac() throws {
        // The map names only Claude: Ollama and LM Studio are still local, Claude's own subscription still first.
        let folders = ModelCatalog.folders(engineList, billing: ["claude-code": .subscription])
        let local = try #require(folders.first { $0.maker == .local })
        #expect(local.all.count == 4)
        #expect(ModelCatalog.choice(for: opus.ref, in: folders)?.routes.first?.billing == .subscription)
        #expect(ModelCatalog.choice(for: pickle.ref, in: folders)?.routes.first?.billing == .apiKey)
    }

    @Test func aBillingMapStillDecides() throws {
        // The engines say LM Studio's model is billed to a key (a remote server, say): the map wins over the rule.
        let folders = ModelCatalog.folders(engineList, billing: ["lmstudio/gemma-4-12b-it": .apiKey])
        let local = try #require(folders.first { $0.maker == .local })
        #expect(!local.all.contains { $0.contains(gemma.ref) })
        #expect(local.all.count == 3)
    }

    @Test func onThisMacIsGroupedByRuntimeAndSortedByName() throws {
        let vllm = info("vllm", "mistral-small", "Mistral Small", providerName: "vLLM")
        let jan = info("jan", "llama3.2-3b", "Llama 3.2 3B", providerName: "Jan")
        let folders = ModelCatalog.folders([gemma, coder7bBase, vllm, coder7b, jan, coder3bBase],
                                           billing: ["ollama": .local, "lmstudio": .local, "vllm": .local, "jan": .local])
        let local = try #require(folders.first { $0.maker == .local })
        let groups = ModelCatalog.localGroups(local)
        #expect(groups.map(\.name) == ["Ollama", "LM Studio", "Jan", "vLLM"])
        #expect(groups.map(\.id) == ["ollama", "lmstudio", "jan", "vllm"])
        #expect(groups[0].choices.map(\.name) == ["qwen2.5-coder:3b-base", "qwen2.5-coder:7b", "qwen2.5-coder:7b-base"])
        #expect(groups.flatMap(\.choices).count == local.all.count)
    }
}

@Suite struct LocalModelTextTests {
    @Test func contextSizesReadAsTheRuntimesWriteThem() {
        #expect(LocalModelText.tokens(8192) == "8k")
        #expect(LocalModelText.tokens(32768) == "32k")
        #expect(LocalModelText.tokens(131_072) == "128k")
        #expect(LocalModelText.tokens(1_048_576) == "1M")
        #expect(LocalModelText.tokens(16384) == "16k")
        #expect(LocalModelText.tokens(200_000) == "200k")
        #expect(LocalModelText.tokens(500) == "500")
    }

    @Test func sizesReadAsFinderWritesThem() {
        #expect(LocalModelText.size(4_683_087_561) == "4.7 GB")
        #expect(LocalModelText.size(1_929_910_826) == "1.9 GB")
        #expect(LocalModelText.size(16_000_000_000) == "16 GB")
        #expect(LocalModelText.size(850_400_000) == "850 MB")
        #expect(LocalModelText.memory(17_179_869_184) == "16 GB")
        #expect(LocalModelText.memory(8_589_934_592) == "8 GB")
    }

    @Test func aModelsFactsAndContext() {
        var model = LocalModel.coder7b
        #expect(LocalModelText.facts(model) == "7.6B, Q4_K_M, 4.7 GB")
        #expect(LocalModelText.context(model) == "32k")
        #expect(LocalModelText.tooSmallContext(model) == nil)
        model.runningContext = 8192
        #expect(LocalModelText.context(model) == "8k of 32k")
        #expect(LocalModelText.shownContext(model) == 8192)
        #expect(LocalModelText.tooSmallContext(model) == 8192)
        model.runningContext = 16384
        #expect(LocalModelText.tooSmallContext(model) == nil)
        // A model trained with a small window is too small too, loaded or not.
        let small = LocalModel(serverID: "ollama", modelID: "tiny:1b", trainedContext: 4096)
        #expect(LocalModelText.tooSmallContext(small) == 4096)
        #expect(LocalModelText.facts(LocalModel(serverID: "ollama", modelID: "bare")) == nil)
    }

    @Test func contextSentencesSayWhereToRaiseIt() throws {
        var ollama = LocalServerStatus(server: LocalServer(.ollama), state: .running(version: "0.40.17"), defaultContext: 8192)
        #expect(LocalModelText.runtimeContextSentence(ollama)
                == "Ollama runs models with a context of 8k tokens. Agents need about 16k: raise Context length in Ollama's settings.")
        var model = LocalModel.coder7b
        model.runningContext = 8192
        // The runtime's sentence already says it for a model that runs with the runtime's default.
        #expect(LocalModelText.modelContextSentence(model, in: ollama) == nil)
        model.runningContext = 4096
        #expect(LocalModelText.modelContextSentence(model, in: ollama)
                == "Runs with a context of 4k tokens. Agents need about 16k: raise Context length in Ollama's settings.")
        ollama.defaultContext = 32768
        #expect(LocalModelText.runtimeContextSentence(ollama) == nil)

        let lmStudio = LocalServerStatus(server: LocalServer(.lmStudio), state: .running(version: nil))
        var gemma = LocalModel(serverID: "lmstudio", modelID: "gemma-4-12b-it", trainedContext: 131_072, runningContext: 4096, loaded: true)
        #expect(LocalModelText.modelContextSentence(gemma, in: lmStudio)
                == "Loaded with a context of 4k tokens. Agents need about 16k: raise the model's context length in LM Studio.")
        gemma.runningContext = 32768
        #expect(LocalModelText.modelContextSentence(gemma, in: lmStudio) == nil)
        // The embedding model LM Studio comes with has a 2k context (captured from LM Studio): raising it would not
        // make it a model sessions can use, so nothing tells the user to.
        let captured = try Fixtures.decode(LMStudioWire.List.self, "local/lmstudio-captured-v1-models.json")
        let embedding = LocalRuntimeProbe.lmStudioModel(try #require(captured.models.first?.value), serverID: "lmstudio")
        #expect(!embedding.isChatModel)
        #expect(LocalModelText.tooSmallContext(embedding) == 2048)
        #expect(LocalModelText.modelContextSentence(embedding, in: lmStudio) == nil)
        // A runtime that is not running says nothing about context.
        #expect(LocalModelText.runtimeContextSentence(LocalServerStatus(server: LocalServer(.ollama), state: .notRunning, defaultContext: 8192)) == nil)
    }

    @Test func aMemoryHintOnlyForModelsCloseToThisMacsMemory() {
        let sixteen: UInt64 = 17_179_869_184
        #expect(LocalModelText.memoryHint(sizeBytes: 4_683_087_561, physicalMemory: sixteen) == nil)
        #expect(LocalModelText.memoryHint(sizeBytes: 8_000_000_000, physicalMemory: sixteen) == nil)
        #expect(LocalModelText.memoryHint(sizeBytes: 9_100_000_000, physicalMemory: sixteen)
                == "Takes 9.1 GB of this Mac's 16 GB of memory. Other apps may slow down while it is loaded.")
        #expect(LocalModelText.memoryHint(sizeBytes: 42_000_000_000, physicalMemory: sixteen)
                == "Larger than this Mac's 16 GB of memory, so it may not load.")
        #expect(LocalModelText.memoryHint(sizeBytes: nil, physicalMemory: sixteen) == nil)
    }

    @Test func statusLinesSayExactlyWhatIsTrue() {
        let ollama = LocalServer(.ollama)
        #expect(LocalModelText.status(LocalServerStatus(server: ollama, state: .running(version: "0.40.17"))) == "Running, version 0.40.17")
        #expect(LocalModelText.status(LocalServerStatus(server: ollama, state: .running(version: nil))) == "Running")
        #expect(LocalModelText.status(LocalServerStatus(server: ollama, state: .notRunning)) == "Installed, not running")
        #expect(LocalModelText.status(LocalServerStatus(server: ollama, state: .notInstalled)) == "Not installed")
        #expect(LocalModelText.status(LocalServerStatus(server: ollama, state: .otherProgram("nginx")))
                == "Another program (nginx) is using port 11434")
        let elsewhere = LocalServer(.ollama, root: URL(string: "http://192.168.1.20:11434"))
        #expect(LocalModelText.status(LocalServerStatus(server: elsewhere, state: .notRunning)) == "Not answering")
        #expect(LocalModelText.address(ollama) == "127.0.0.1:11434")
        #expect(LocalModelText.address(LocalServer(.lmStudio)) == "127.0.0.1:1234")
        #expect(LocalModelText.downloadSite(.ollama) == "ollama.com")
        #expect(LocalModelText.downloadSite(.lmStudio) == "lmstudio.ai")
    }
}

@Suite struct ModelPickerMarksTests {
    private func marks(_ local: LocalModel?, problem: LocalModelProblem? = nil, fit: [ModelFitProblem] = [],
                       runtime: LocalRuntime? = .ollama) -> ModelPickerMarks {
        ModelPickerMarks.marks(name: local?.name ?? "Model", local: local, runtime: runtime, problem: problem, fit: fit, use: .agentSession)
    }

    @Test func aRuntimeThatIsNotRunningGreysItsModelsOut() {
        let found = marks(nil, problem: .runtimeNotRunning(runtime: "LM Studio"), runtime: .lmStudio)
        #expect(!found.pickable)
        #expect(found.note == ModelPickerNote("LM Studio is not running"))
        #expect(found.context == nil)
    }

    @Test func aModelWithoutToolCallingIsGreyedOut() {
        let found = marks(.coder3bBase, problem: .noToolCalling)
        #expect(!found.pickable)
        #expect(found.note == ModelPickerNote("No tool calling"))
        #expect(found.help.first == "3.1B, Q4_K_M, 1.9 GB")
    }

    @Test func aSmallContextIsAWarningAndTheRunningContextIsShown() {
        var model = LocalModel.coder7b
        model.runningContext = 8192
        let found = marks(model)
        #expect(found.pickable)
        #expect(found.note == ModelPickerNote("8k context", tone: .warning))
        #expect(found.context == 8192)
        #expect(found.help == ["7.6B, Q4_K_M, 4.7 GB", "8k of 32k context",
                               "Agents need about 16k: raise Context length in Ollama's settings."])
    }

    @Test func aModelThatFitsHasNoNote() {
        var model = LocalModel.coder7b
        model.runningContext = 32768
        let found = marks(model)
        #expect(found.pickable)
        #expect(found.note == nil)
        #expect(found.context == 32768)
    }

    @Test func whatTheJobNeedsIsMarkedForAnyModel() {
        // No tools: nothing to send for, so greyed out like a local model without tool calling.
        let noTools = marks(nil, fit: [.noTools], runtime: nil)
        #expect(!noTools.pickable)
        #expect(noTools.note == ModelPickerNote("No tool calling"))
        #expect(noTools.help == ["Model cannot use tools, so it cannot work as an agent."])
        // Too long: it can still be picked, with a warning.
        let tooLong = marks(nil, fit: [.conversationTooLong(used: 46_000, window: 32_768)], runtime: nil)
        #expect(tooLong.pickable)
        #expect(tooLong.note == ModelPickerNote("Too small for this conversation", tone: .warning))
        #expect(tooLong.help == ["This conversation is too long for Model (46k of 32.8k tokens)."])
    }

    @Test func theRuntimesProblemComesFirst() {
        var model = LocalModel.coder7b
        model.runningContext = 8192
        let found = marks(model, problem: .runtimeNotRunning(runtime: "Ollama"), fit: [.conversationTooLong(used: 46_000, window: 8192)])
        #expect(!found.pickable)
        #expect(found.note == ModelPickerNote("Ollama is not running"))
        let tooLong = marks(model, fit: [.conversationTooLong(used: 46_000, window: 8192)])
        #expect(tooLong.note == ModelPickerNote("Too small for this conversation", tone: .warning))
    }

    @Test func anOrdinaryModelHasNoMarks() {
        #expect(marks(nil, runtime: nil) == .none)
    }
}

@MainActor @Suite struct SessionStorePickerTests {
    private func store(_ models: [ModelInfo] = engineList, sessions: [EngineSession] = [],
                       contexts: [String: ContextBreakdown] = [:]) -> SessionStore {
        let store = SessionStore(engine: RouterFakeEngine(name: "opencode"), threadLinksURL: nil)
        store.seed(StoreSeed(sessions: sessions, contexts: contexts, models: models))
        return store
    }

    private func running(_ models: [LocalModel], defaultContext: Int? = nil) -> LocalServerStatus {
        LocalServerStatus(server: LocalServer(.ollama), state: .running(version: "0.40.17"), models: models, defaultContext: defaultContext)
    }

    private func choice(_ ref: ModelRef, in store: SessionStore) throws -> ModelChoice {
        try #require(ModelCatalog.choice(for: ref, in: ModelCatalog.folders(store.models, billing: nil)))
    }

    @Test func rowsAreMarkedFromTheRuntimesAnswer() throws {
        let store = store()
        var small = LocalModel.coder7b
        small.runningContext = 8192
        store.watchLocalModels(.fixed([running([small, .coder3bBase, .coder7bBase]),
                                       LocalServerStatus(server: LocalServer(.lmStudio), state: .notRunning)]))
        let coder = store.pickerMarks(for: try choice(coder7b.ref, in: store), session: nil)
        #expect(coder.pickable)
        #expect(coder.note == ModelPickerNote("8k context", tone: .warning))
        #expect(coder.context == 8192)
        let base = store.pickerMarks(for: try choice(coder3bBase.ref, in: store), session: nil)
        #expect(!base.pickable)
        #expect(base.note == ModelPickerNote("No tool calling"))
        let gemmaMarks = store.pickerMarks(for: try choice(gemma.ref, in: store), session: nil)
        #expect(!gemmaMarks.pickable)
        #expect(gemmaMarks.note == ModelPickerNote("LM Studio is not running"))
        // Not a local model: only the job is judged.
        #expect(store.pickerMarks(for: try choice(opus.ref, in: store), session: nil) == .none)
    }

    @Test func withoutACenterOnlyTheJobIsJudged() throws {
        let store = store()
        #expect(store.pickerMarks(for: try choice(coder7b.ref, in: store), session: nil) == .none)
        // The engine says the base model cannot call tools: a new agent session cannot use it.
        let base = store.pickerMarks(for: try choice(coder3bBase.ref, in: store), session: nil)
        #expect(!base.pickable)
        #expect(base.note == ModelPickerNote("No tool calling"))
        #expect(base.context == nil)
    }

    @Test func theSessionsConversationIsTheJob() throws {
        let session = EngineSession(id: "ses_long", title: "Long", directory: "/tmp/ensemble-picker", model: opus.ref)
        let store = store(sessions: [session], contexts: ["ses_long": ContextBreakdown(usedTokens: 46_000, limitTokens: 1_000_000, categories: [])])
        let model = try #require(store.session("ses_long"))
        let coder = store.pickerMarks(for: try choice(coder7b.ref, in: store), session: model)
        #expect(coder.pickable)
        #expect(coder.note == ModelPickerNote("Too small for this conversation", tone: .warning))
        #expect(store.pickerMarks(for: try choice(opus.ref, in: store), session: model) == .none)
    }

    @Test func aLocalModelIsJudgedByTheContextItRunsWith() throws {
        let session = EngineSession(id: "ses_mid", title: "Mid", directory: "/tmp/ensemble-picker", model: opus.ref)
        // 12k tokens fit the 32k the engine lists, not the 8k Ollama runs the model with.
        let store = store(sessions: [session], contexts: ["ses_mid": ContextBreakdown(usedTokens: 12_000, limitTokens: 1_000_000, categories: [])])
        let model = try #require(store.session("ses_mid"))
        #expect(store.pickerMarks(for: try choice(coder7b.ref, in: store), session: model) == .none)
        var small = LocalModel.coder7b
        small.runningContext = 8192
        store.watchLocalModels(.fixed([running([small])]))
        let marks = store.pickerMarks(for: try choice(coder7b.ref, in: store), session: model)
        #expect(marks.pickable)
        #expect(marks.note == ModelPickerNote("Too small for this conversation", tone: .warning))
        #expect(marks.help.contains("This conversation is too long for qwen2.5-coder:7b (12k of 8.2k tokens)."))
    }

    @Test func thePhoneGetsUsableModelsWithWhoPays() {
        let store = store()
        store.watchLocalModels(.fixed([running([.coder7b, .coder3bBase, .coder7bBase]),
                                       LocalServerStatus(server: LocalServer(.lmStudio), state: .notRunning)]))
        let options = store.phoneModelOptions(billing: nil)
        let ids = options.map(\.id)
        // Every Ollama tag is its own model; the base tags cannot call tools and LM Studio is not running.
        #expect(ids.contains("ollama/qwen2.5-coder:7b"))
        #expect(!ids.contains("ollama/qwen2.5-coder:3b-base"))
        #expect(!ids.contains("ollama/qwen2.5-coder:7b-base"))
        #expect(!ids.contains("lmstudio/gemma-4-12b-it"))
        #expect(ids.contains("ollama/gpt-oss:120b-cloud"))
        #expect(Set(ids).count == ids.count)
        let coder = options.first { $0.id == "ollama/qwen2.5-coder:7b" }
        #expect(coder?.makerName == "On this Mac")
        #expect(coder?.billing == "local")
        #expect(options.first { $0.id == "claude-code/opus" }?.billing == "subscription")
    }

    @Test func thePhoneGetsEveryLocalModelWhenNothingLooksAtTheRuntimes() {
        let store = store([opus, coder7b, gemma])
        let ids = store.phoneModelOptions(billing: ["claude-code": .subscription, "ollama": .local, "lmstudio": .local]).map(\.id)
        #expect(ids == ["claude-code/opus", "ollama/qwen2.5-coder:7b", "lmstudio/gemma-4-12b-it"])
    }
}

@Suite struct PreviewFallbackModelTests {
    @Test func aSessionWithoutAModelGetsOneThatCanCallTools() {
        #expect(PreviewEngine.fallbackModel(in: [coder3bBase, coder7b, opus]) == coder7b.ref)
        // Unknown is not known to lack tools.
        #expect(PreviewEngine.fallbackModel(in: [info("x", "unknown"), coder7b]) == ModelRef(providerID: "x", id: "unknown"))
        // Nothing can call tools: the first that is set up, as before.
        #expect(PreviewEngine.fallbackModel(in: [info("y", "off", available: false), coder3bBase]) == coder3bBase.ref)
        #expect(PreviewEngine.fallbackModel(in: []) == nil)
    }
}

@Suite struct RemoteModelOptionBillingTests {
    /// `RemoteModelOption` as phones before the billing field decode it.
    private struct OldOption: Codable, Equatable {
        var providerID: String
        var modelID: String
        var name: String
        var makerName: String
        var engineLabel: String
    }

    @Test func aPayloadWithoutBillingStillDecodes() throws {
        let old = #"{"providerID":"ollama","modelID":"qwen2.5-coder:7b","name":"qwen2.5-coder:7b","makerName":"Qwen","engineLabel":"Ollama"}"#
        let option = try JSONDecoder().decode(RemoteModelOption.self, from: Data(old.utf8))
        #expect(option.billing == nil)
        #expect(option.id == "ollama/qwen2.5-coder:7b")
        let hub = #"{"sessions":[],"availableModels":[\#(old)]}"#
        let snapshot = try JSONDecoder().decode(RemoteHubSnapshot.self, from: Data(hub.utf8))
        #expect(snapshot.availableModels == [option])
    }

    @Test func anOlderPhoneReadsANewPayload() throws {
        let option = RemoteModelOption(providerID: "ollama", modelID: "qwen2.5-coder:7b", name: "qwen2.5-coder:7b",
                                       makerName: "On this Mac", engineLabel: "Ollama", billing: "local")
        let data = try JSONEncoder().encode(option)
        #expect(String(decoding: data, as: UTF8.self).contains(#""billing":"local""#))
        let old = try JSONDecoder().decode(OldOption.self, from: data)
        #expect(old == OldOption(providerID: "ollama", modelID: "qwen2.5-coder:7b", name: "qwen2.5-coder:7b",
                                 makerName: "On this Mac", engineLabel: "Ollama"))
        #expect(try JSONDecoder().decode(RemoteModelOption.self, from: data) == option)
        // Without a billing the key is left out, as before.
        let plain = RemoteModelOption(providerID: "a", modelID: "b", name: "B", makerName: "Other", engineLabel: "A")
        #expect(!String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("billing"))
    }
}
