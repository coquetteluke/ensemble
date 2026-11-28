import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// A probe that answers from `answers`, except that questions to the server `heldID` wait until `gate` opens.
private final class OneServerHeldProbe: LocalRuntimeProbing, Sendable {
    let answers: FakeProbe
    let heldID: String
    let gate = TestGate()
    private let waitingCount = Mutex(0)

    init(_ answers: FakeProbe, holding heldID: String) {
        self.answers = answers
        self.heldID = heldID
    }

    /// True while a question to the held server waits.
    var isWaiting: Bool { waitingCount.withLock { $0 > 0 } }

    func answer(from server: LocalServer) async -> LocalProbeAnswer {
        if server.id == heldID {
            waitingCount.withLock { $0 += 1 }
            await gate.wait()
            waitingCount.withLock { $0 -= 1 }
        }
        return await answers.answer(from: server)
    }
}

/// Fixes from the bug hunt in the local models and the model picker's rules.
@MainActor @Suite struct BugHuntKitlocalTests {
    typealias Folder = OpenCodeProviderConfigTests.Folder

    private static func running(_ serverID: String, _ ids: String...) -> LocalProbeAnswer {
        .running(version: nil, models: ids.map { LocalModel(serverID: serverID, modelID: $0) }, defaultContext: nil)
    }

    // MARK: Ollama cloud models on an added Ollama

    @Test func anAddedOllamasCloudModelsAreNotOnThisMac() throws {
        #expect(LocalModel.runsElsewhere(providerID: "ensemble-studio", modelID: "gpt-oss:120b-cloud"))
        #expect(LocalModel.runsElsewhere(providerID: "ensemble-studio", modelID: "glm-4.6:cloud"))
        #expect(!LocalModel.runsElsewhere(providerID: "ensemble-studio", modelID: "qwen2.5-coder:7b"))
        // Still only for Ollama among the runtimes the engine finds by itself, and never for a provider of nobody's.
        #expect(!LocalModel.runsElsewhere(providerID: "lmstudio", modelID: "some/model:cloud"))
        #expect(!LocalModel.runsElsewhere(providerID: "ensemble-", modelID: "gpt-oss:120b-cloud"))
        #expect(!LocalModel.runsElsewhere(providerID: nil, modelID: "gpt-oss:120b-cloud"))

        let lan = "http://192.168.1.20:11434/v1"
        #expect(!ModelBillingRules.isLocal(baseURL: lan, providerID: "ensemble-studio", modelID: "gpt-oss:120b-cloud"))
        #expect(ModelBillingRules.isLocal(baseURL: lan, providerID: "ensemble-studio", modelID: "qwen2.5-coder:7b"))

        let cloud = ModelInfo(ref: ModelRef(providerID: "ensemble-studio", id: "gpt-oss:120b-cloud"), name: "gpt-oss:120b-cloud", providerName: "Studio")
        let coder = ModelInfo(ref: ModelRef(providerID: "ensemble-studio", id: "qwen2.5-coder:7b"), name: "qwen2.5-coder:7b", providerName: "Studio")
        #expect(ModelCatalog.defaultBilling(cloud.ref) == .apiKey)
        let folders = ModelCatalog.folders([coder, cloud], billing: nil)
        let local = try #require(folders.first { $0.maker == .local })
        #expect(local.all.flatMap(\.refs) == [coder.ref])
        #expect(ModelCatalog.choice(for: cloud.ref, in: folders)?.maker == .chatGPT)
    }

    // MARK: Ollama cloud models of one family

    @Test func ollamaCloudModelsOfDifferentSizesAreDifferentRows() throws {
        let ids = ["gpt-oss:20b-cloud", "gpt-oss:120b-cloud", "qwen3-vl:235b-cloud", "qwen3-vl:235b-instruct-cloud"]
        let models = ids.map { ModelInfo(ref: ModelRef(providerID: "ollama", id: $0), name: $0, providerName: "Ollama") }
        let folders = ModelCatalog.folders(models, billing: nil)
        var rows = Set<String>()
        for model in models {
            let choice = try #require(ModelCatalog.choice(for: model.ref, in: folders), "\(model.ref)")
            #expect(choice.refs == [model.ref], "\(model.ref)")
            #expect(choice.routes.map(\.ref) == [model.ref], "\(model.ref)")
            #expect(ModelCatalog.resolvedRef(for: model.ref, in: folders) == model.ref, "\(model.ref)")
            rows.insert(choice.id)
        }
        #expect(rows.count == ids.count)
        // Each is the newest of its own kind, so none is filed under Older models.
        #expect(folders.allSatisfy { $0.older.isEmpty })
        #expect(ModelCatalog.choice(for: models[1].ref, in: folders)?.id == "chatgpt|oss-120b|")

        // `cloud` alone is a tag: `glm-4.6:cloud` is GLM 4.6.
        let glm = ModelCatalog.identity(of: ModelInfo(ref: ModelRef(providerID: "ollama", id: "glm-4.6:cloud"), name: "glm-4.6:cloud",
                                                      providerName: "Ollama"))
        #expect(glm.maker == .glm)
        #expect(glm.version == [4, 6])
        // OpenRouter's tag after a colon is still a tag of the same model.
        let free = ModelCatalog.identity(of: ModelInfo(ref: ModelRef(providerID: "openrouter", id: "deepseek/deepseek-v4.1-flash:free"),
                                                       name: "DeepSeek V4.1 Flash (free)", providerName: "OpenRouter"))
        #expect(free.tier == "flash")
        #expect(free.tagged)
    }

    // MARK: A model id listed twice

    @Test func aModelIDListedTwiceIsWrittenOnceAndTheFileReadsBack() throws {
        let folder = try Folder()
        defer { folder.done() }
        let server = LocalServer(.custom, root: URL(string: "http://192.168.1.20:8080")!, id: "ensemble-box", origin: .added)
        let models = [LocalModel(serverID: "ensemble-box", modelID: "llama-3.1-8b", name: "First"),
                      LocalModel(serverID: "ensemble-box", modelID: "llama-3.1-8b", name: "Second"),
                      LocalModel(serverID: "ensemble-box", modelID: "qwen3-4b")]
        let entry = ProviderEntry(server: server, models: models)
        #expect(entry.models.map(\.id) == ["llama-3.1-8b", "qwen3-4b"])
        #expect(entry.models.first?.name == "First")
        try folder.config.apply(entry)
        #expect(try folder.config.ensembleEntries() == ["ensemble-box": ["llama-3.1-8b", "qwen3-4b"]])
        // Written again the same way, nothing changes.
        #expect(try !folder.config.apply(entry))
    }

    // MARK: A failed save of an added server

    /// A store whose file cannot be written: its folder's place is taken by a file.
    private static func unsavableStore(in folder: Folder) throws -> LocalServerStore {
        let blocker = folder.url.appendingPathComponent("blocker")
        try Data().write(to: blocker)
        return LocalServerStore(fileURL: blocker.appendingPathComponent("local-servers.json"))
    }

    @Test func aServerThatCannotBeSavedIsNotKept() throws {
        let folder = try Folder()
        defer { folder.done() }
        let store = try Self.unsavableStore(in: folder)
        let studio = LocalServer(.custom, root: URL(string: "http://192.168.1.20:1234")!, id: "ensemble-studio", name: "Studio", origin: .added)
        #expect(!store.add(studio))
        #expect(store.servers.isEmpty)
        #expect(store.saveError?.hasPrefix("Could not save the added servers") == true)

        // A store that saves keeps it.
        let saving = LocalServerStore(fileURL: folder.url.appendingPathComponent("support/local-servers.json"))
        #expect(saving.add(studio))
        #expect(saving.servers.map(\.id) == ["ensemble-studio"])
        #expect(saving.add(studio))
    }

    @Test func aTypedServerThatCannotBeSavedIsNotAddedAndNothingIsWritten() async throws {
        let folder = try Folder()
        defer { folder.done() }
        let store = try Self.unsavableStore(in: folder)
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused], "ensemble-studio": [Self.running("ensemble-studio", "llama-3.3-70b")]])
        let center = LocalModelsCenter.forTests(probe: probe, serverStore: store, providerConfig: folder.config)
        await center.refresh()
        #expect(await center.addServer(address: "192.168.1.20:1234", name: "Studio") == nil)
        let notice = try #require(center.notices[LocalModelsCenter.addKey])
        #expect(notice.tone == .problem)
        #expect(notice.text.hasPrefix("Studio was not added. Could not save the added servers"))
        #expect(center.servers.map(\.id) == ["ollama", "lmstudio"])
        #expect(center.status(for: "ensemble-studio") == nil)
        #expect(try folder.config.ensembleEntries() == [:])
    }

    @Test func aFoundRuntimeThatCannotBeSavedStaysFoundAndNothingIsWritten() async throws {
        let folder = try Folder()
        defer { folder.done() }
        let store = try Self.unsavableStore(in: folder)
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused], "ensemble-llamacpp": [Self.running("ensemble-llamacpp", "llama")]])
        let center = LocalModelsCenter.forTests(lookFor: [[.detected(.llamaCpp)]], probe: probe, serverStore: store, providerConfig: folder.config)
        await center.refresh()
        #expect(center.canAddToEngine("ensemble-llamacpp"))
        #expect(await center.addToEngine("ensemble-llamacpp") == false)
        #expect(center.notices["ensemble-llamacpp"]?.tone == .problem)
        #expect(center.notices["ensemble-llamacpp"]?.text.hasPrefix("llama.cpp server was not added.") == true)
        #expect(center.status(for: "ensemble-llamacpp")?.server.origin == .detected)
        #expect(center.servers.map(\.id) == ["ollama", "lmstudio"])
        #expect(try folder.config.ensembleEntries() == [:])
    }

    // MARK: A start during a check

    @Test func aRuntimeStartedWhileACheckWaitsStaysRunning() async throws {
        let answers = FakeProbe(["ollama": [.refused, .running(version: "0.40.17", models: [.coder7b], defaultContext: nil)],
                                 "lmstudio": [.refused]])
        let probe = OneServerHeldProbe(answers, holding: "lmstudio")
        let center = LocalModelsCenter.forTests(probe: probe)
        // The check got Ollama's refusal and waits for LM Studio...
        let check = Task { await center.refresh(force: true) }
        try await waitUntil("the check to ask both runtimes") { probe.isWaiting && answers.count("ollama") == 1 }
        // ...when the user starts Ollama, which answers at once.
        #expect(await center.start("ollama"))
        #expect(center.status(for: "ollama")?.isRunning == true)

        probe.gate.open()
        await check.value
        // The check's older refusal does not put Ollama back to not running.
        #expect(center.status(for: "ollama")?.isRunning == true)
        #expect(center.problem(for: LocalModel.coder7b.ref) == nil)
        #expect(center.status(for: "lmstudio")?.isRunning == false)
        // The next check takes what it is told again.
        answers.set("ollama", .refused)
        await center.refresh(force: true)
        #expect(center.status(for: "ollama")?.isRunning == false)
    }

    // MARK: Ollama and LM Studio where the engine reaches them

    @Test func ollamaIsLookedAtWhereTheEngineReachesIt() async throws {
        let probe = FakeProbe(["ollama": [.running(version: nil, models: [.coder7b], defaultContext: nil)], "lmstudio": [.refused],
                               "ensemble-box": [Self.running("ensemble-box", "llama")]])
        let center = LocalModelsCenter.forTests(probe: probe)
        center.followEngineAddresses(["ollama": "http://192.168.1.50:11434/v1", "lmstudio": "http://127.0.0.1:1234/v1"])
        #expect(center.servers.map(\.root.absoluteString) == ["http://192.168.1.50:11434", "http://127.0.0.1:1234"])
        #expect(center.servers.map(\.id) == ["ollama", "lmstudio"])
        await center.refresh()
        #expect(center.status(for: "ollama")?.server.root.absoluteString == "http://192.168.1.50:11434")
        #expect(center.problem(for: LocalModel.coder7b.ref) == nil)
        // Not on this Mac: Ensemble cannot start it.
        #expect(center.startMethod(for: "ollama") == nil)

        // Adding a server keeps the address the engine uses.
        #expect(await center.addServer(address: "192.168.1.21:1234", name: "Box") == "ensemble-box")
        #expect(center.servers.map(\.root.absoluteString) == ["http://192.168.1.50:11434", "http://127.0.0.1:1234", "http://192.168.1.21:1234"])

        // At a public address it is not looked at, so nothing is said against its models.
        center.followEngineAddresses(["ollama": "https://ollama.example.com/v1"])
        #expect(center.servers.map(\.id) == ["lmstudio", "ensemble-box"])
        await center.refresh()
        #expect(center.status(for: "ollama") == nil)
        #expect(center.problem(for: LocalModel.coder7b.ref) == nil)

        // Without an address from the engine, the default ones.
        center.followEngineAddresses([:])
        #expect(Array(center.servers.prefix(2)) == LocalServer.defaults)
    }

    // MARK: Tool calling in an entry

    @Test func aToolTestThatChangesWhatTheEntrySaysMakesItOutOfDate() async throws {
        let folder = try Folder()
        defer { folder.done() }
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused], "ensemble-box": [Self.running("ensemble-box", "llama-3.1-8b")]])
        let requests = FakeRequests()
        let center = LocalModelsCenter.forTests(probe: probe, requests: requests, providerConfig: folder.config)
        await center.refresh()
        let id = try #require(await center.addServer(address: "192.168.1.21:1234", name: "Box"))
        let ref = ModelRef(providerID: id, id: "llama-3.1-8b")
        func engine(tools: Bool?) -> [ModelInfo] { [ModelInfo(ref: ref, name: ref.id, providerName: "Box", supportsTools: tools)] }
        func writtenTools() throws -> OrderedJSON? {
            try OrderedJSON.parse(Data(contentsOf: folder.file))["providers"]?[id]?["models"]?[ref.id]?["capabilities"]?["tools"]
        }
        #expect(try writtenTools() == .bool(true))
        #expect(!center.entryIsOutOfDate(id, engineModels: engine(tools: true)))
        // The engine says nothing about tools: nothing to compare.
        #expect(!center.entryIsOutOfDate(id, engineModels: engine(tools: nil)))

        // The model answers in text: the entry would now say no tool calling.
        requests.answerToolTests(with: .answeredWithoutTheTool)
        await center.testToolCalling(ref)
        #expect(center.entryIsOutOfDate(id, engineModels: engine(tools: true)))
        #expect(center.updateEngineEntry(id))
        #expect(try writtenTools() == .bool(false))
        #expect(!center.entryIsOutOfDate(id, engineModels: engine(tools: false)))

        // The server is started again with tool calling, and the test passes: the entry is out of date again.
        requests.answerToolTests(with: .calledTheTool)
        await center.testToolCalling(ref)
        #expect(center.entries(forServer: id, engineModels: engine(tools: false)).first?.problem == .noToolCalling)
        #expect(center.entryIsOutOfDate(id, engineModels: engine(tools: false)))
        #expect(center.updateEngineEntry(id))
        #expect(try writtenTools() == .bool(true))
        #expect(center.entries(forServer: id, engineModels: engine(tools: true)).first?.problem == nil)
        #expect(!center.entryIsOutOfDate(id, engineModels: engine(tools: true)))
    }

    // MARK: Ids of other runtimes

    @Test func aServerNamedAfterARuntimeDoesNotHideThatRuntimeOnThisMac() async throws {
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused], "ensemble-jan": [.refused],
                               "ensemble-jan-2": [Self.running("ensemble-jan-2", "llama")]])
        let center = LocalModelsCenter.forTests(lookFor: [[.detected(.jan)]], probe: probe)
        await center.refresh()
        // Jan on another Mac, named Jan, while Jan on this Mac is off.
        let id = await center.addServer(address: "192.168.1.30:1337", name: "Jan")
        #expect(id == "ensemble-jan-2")
        // Jan on this Mac starts, and is shown beside the added one.
        probe.set("ensemble-jan", Self.running("ensemble-jan", "llama"))
        await center.refresh(force: true, lookForOthers: true)
        #expect(center.statuses.map(\.id) == ["ollama", "lmstudio", "ensemble-jan", "ensemble-jan-2"])
        #expect(center.status(for: "ensemble-jan")?.server.origin == .detected)
        #expect(center.canAddToEngine("ensemble-jan"))
    }
}
