import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// The center beyond Ollama and LM Studio: other runtimes found on their default addresses, servers the user adds,
/// their entries in OpenCode's config (a temporary file), tool calling tests and Ollama's copy with a larger context.
@MainActor @Suite(.serialized) struct LocalModelsServersTests {
    typealias Folder = OpenCodeProviderConfigTests.Folder

    private static let llama = LocalModel(serverID: "ensemble-llamacpp", modelID: "../models/Llama-3.1-8B-Instruct-Q4_K_M.gguf",
                                          name: "Llama-3.1-8B-Instruct-Q4_K_M", trainedContext: 131_072, runningContext: 16384, loaded: true)
    private static let bare = LocalModel(serverID: "ensemble-port8080", modelID: "mlx-community/Qwen2.5-7B-Instruct-4bit")

    private static func studioModels(_ id: String = "ensemble-studio") -> [LocalModel] {
        [LocalModel(serverID: id, modelID: "google/gemma-4-12b", name: "Gemma 4 12B", trainedContext: 131_072, tools: .yes, vision: .yes),
         LocalModel(serverID: id, modelID: "qwen3-4b-mlx", name: "Qwen3 4B", trainedContext: 40960),
         LocalModel(serverID: id, modelID: "nomic-embed", isChatModel: false)]
    }

    /// llama.cpp and the generic server on 8080, Jan on 1337: as `LocalServer.detectionGroups` has them.
    private static let groups: [[LocalServer]] = [[.detected(.llamaCpp), .detected(.openAICompatible8080)], [.detected(.jan)]]

    // MARK: Other runtimes on their default addresses

    @Test func otherRuntimesAreShownOnlyWhileTheyAnswerInTheirOwnShape() async {
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused], "ensemble-llamacpp": [.otherProgram("nginx/1.27.3")],
                               "ensemble-port8080": [.running(version: nil, models: [Self.bare], defaultContext: nil)],
                               "ensemble-jan": [.refused]])
        let clock = LocalTestClock()
        let center = LocalModelsCenter.forTests(lookFor: Self.groups, probe: probe, clock: clock)
        await center.refresh()
        // nginx holds 8080 in llama.cpp's place; the generic server behind it answers; nothing is on Jan's port.
        #expect(center.statuses.map(\.id) == ["ollama", "lmstudio", "ensemble-port8080"])
        let found = center.status(for: "ensemble-port8080")
        #expect(found?.server.origin == .detected)
        #expect(found?.server.name == "OpenAI-compatible server")
        #expect(found?.models == [Self.bare])
        #expect(probe.asked.filter { $0.hasPrefix("ensemble-") }.sorted() == ["ensemble-jan", "ensemble-llamacpp", "ensemble-port8080"])

        // A server found is asked at every check; empty addresses only every 30 seconds, or when asked to look.
        await center.refresh(force: true)
        #expect(probe.count("ensemble-port8080") == 2)
        #expect(probe.count("ensemble-jan") == 1)
        #expect(probe.count("ensemble-llamacpp") == 1)
        await center.refresh(force: true, lookForOthers: true)
        #expect(probe.count("ensemble-jan") == 2)
        clock.advance(31)
        await center.refresh(force: true)
        #expect(probe.count("ensemble-jan") == 3)

        // It stops, and is no longer shown.
        probe.set("ensemble-port8080", .refused)
        await center.refresh(force: true)
        #expect(center.statuses.map(\.id) == ["ollama", "lmstudio"])
        #expect(center.status(for: "ensemble-port8080") == nil)
    }

    @Test func aRuntimeFoundOnItsAddressIsOneTheEngineDoesNotKnowUntilAdded() async throws {
        let folder = try Folder()
        defer { folder.done() }
        try folder.write(OpenCodeProviderConfigTests.usersOwn)
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused],
                               "ensemble-llamacpp": [.running(version: "b6100", models: [Self.llama], defaultContext: nil)]])
        let store = LocalServerStore()
        let center = LocalModelsCenter.forTests(lookFor: Self.groups, probe: probe, serverStore: store, providerConfig: folder.config)
        var reloads = 0
        center.reloadEngineModels = { reloads += 1 }
        await center.refresh()

        #expect(center.canAddToEngine("ensemble-llamacpp"))
        #expect(!center.canAddToEngine("ollama"))
        #expect(center.entries(forServer: "ensemble-llamacpp", engineModels: []).map(\.problem) == [.serverNotAdded])
        // Only the user's click writes the file: looking wrote nothing.
        #expect(try folder.text() == OpenCodeProviderConfigTests.usersOwn)
        #expect(center.configEntries == [:])

        #expect(await center.addToEngine("ensemble-llamacpp"))
        #expect(try folder.config.ensembleEntries() == ["ensemble-llamacpp": [Self.llama.modelID]])
        #expect(center.configEntries == ["ensemble-llamacpp": [Self.llama.modelID]])
        #expect(store.servers.map(\.id) == ["ensemble-llamacpp"])
        #expect(store.servers.first?.root == "http://127.0.0.1:8080")
        #expect(center.servers.map(\.id) == ["ollama", "lmstudio", "ensemble-llamacpp"])
        #expect(center.status(for: "ensemble-llamacpp")?.server.origin == .added)
        #expect(!center.canAddToEngine("ensemble-llamacpp"))
        #expect(center.notices["ensemble-llamacpp"] == nil)
        // In the config now; the engine reads it again by itself, and lists the model a moment later.
        #expect(center.entries(forServer: "ensemble-llamacpp", engineModels: []).map(\.problem) == [.notListedByEngine])
        let listed = ModelInfo(ref: Self.llama.ref, name: Self.llama.name, providerName: "llama.cpp server", supportsTools: true)
        #expect(center.entries(forServer: "ensemble-llamacpp", engineModels: [listed]).map(\.problem) == [nil])
        try await waitUntil("the engine's list to be reloaded after the change") { reloads >= 1 }

        // Asked as an added server from now on, once per check, and no longer looked for on its address.
        let askedBefore = probe.count("ensemble-llamacpp")
        await center.refresh(force: true, lookForOthers: true)
        #expect(center.statuses.map(\.id) == ["ollama", "lmstudio", "ensemble-llamacpp"])
        #expect(probe.count("ensemble-llamacpp") == askedBefore + 1)
        #expect(probe.count("ensemble-port8080") == 0)
        // The next launch starts with it.
        let next = LocalModelsCenter.forTests(probe: probe, serverStore: store, providerConfig: folder.config)
        #expect(next.servers.map(\.id) == ["ollama", "lmstudio", "ensemble-llamacpp"])
    }

    // MARK: Adding a server by hand

    @Test func aTypedServerIsAddedOnlyWhenItAnswersWithModels() async throws {
        let folder = try Folder()
        defer { folder.done() }
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused],
                               "ensemble-keyed": [.needsKey], "ensemble-gone": [.refused], "ensemble-web": [.otherProgram("nginx")],
                               "ensemble-blocked": [.blockedByTransportSecurity],
                               "ensemble-empty": [.running(version: nil, models: [LocalModel(serverID: "ensemble-empty", modelID: "e", isChatModel: false)], defaultContext: nil)],
                               "ensemble-studio": [.running(version: nil, models: Self.studioModels(), defaultContext: nil)]])
        let store = LocalServerStore()
        let center = LocalModelsCenter.forTests(probe: probe, serverStore: store, providerConfig: folder.config)
        await center.refresh()
        let key = LocalModelsCenter.addKey

        let refusals: [(String, String, String)] = [
            ("http://my server", "X", "Type the server's address, for example http://192.168.1.20:8080."),
            ("ftp://192.168.1.20", "X", "Type the server's address, for example http://192.168.1.20:8080."),
            ("https://api.example.com/v1", "X", "Only servers on this Mac, a private network or Tailscale can be added."),
            ("localhost:11434", "X", "Ollama at 127.0.0.1:11434 is already on this page."),
            ("http://192.168.1.21:1337/v1", "Keyed", "192.168.1.21:1337 asks for a key. Ensemble cannot send keys to local servers yet, so it was not added."),
            ("192.168.1.22:8080", "Gone", "Nothing answers at 192.168.1.22:8080."),
            ("192.168.1.23:8080", "Web", "Something answers at 192.168.1.23:8080, and it is not a list of models (GET /v1/models)."),
            ("studio.home.arpa:8080", "Blocked", "macOS does not allow plain HTTP to studio.home.arpa. Use the server's IP address instead."),
            ("192.168.1.24:8080", "Empty", "192.168.1.24:8080 answers, and lists no chat models. Load a model in it, then add it again."),
        ]
        for (address, name, said) in refusals {
            #expect(await center.addServer(address: address, name: name) == nil, "\(address)")
            #expect(center.notices[key] == .problem(said), "\(address)")
        }
        // Nothing was saved, nothing was written.
        #expect(store.servers.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.file.path))
        #expect(center.servers.map(\.id) == ["ollama", "lmstudio"])

        let id = await center.addServer(address: " http://192.168.1.20:1234/v1/ ", name: " Studio ")
        #expect(id == "ensemble-studio")
        #expect(center.notices[key] == .done("Added Studio (llama.cpp server, 2 models) to OpenCode's config."))
        #expect(store.servers == [SavedLocalServer(id: "ensemble-studio", name: "Studio", runtime: "llamacpp", root: "http://192.168.1.20:1234")])
        #expect(center.servers.last?.origin == .added)
        #expect(center.status(for: "ensemble-studio")?.isRunning == true)
        // The entry lists the chat models only, at the root the engine sends requests to.
        #expect(try folder.config.ensembleEntries() == ["ensemble-studio": ["google/gemma-4-12b", "qwen3-4b-mlx"]])
        let written = try OrderedJSON.parse(Data(try folder.text().utf8))
        #expect(written["providers"]?["ensemble-studio"]?["settings"]?["baseURL"] == .string("http://192.168.1.20:1234/v1"))
        #expect(written["providers"]?["ensemble-studio"]?["name"] == .string("Studio"))
        #expect(!center.working.contains(key))

        // The same address again is already there.
        #expect(await center.addServer(address: "192.168.1.20:1234", name: "Again") == nil)
        #expect(center.notices[key] == .problem("Studio at 192.168.1.20:1234 is already on this page."))
    }

    @Test func aConfigEnsembleCannotChangeGetsTheTextToPasteAndTheServerIsStillAdded() async throws {
        let folder = try Folder()
        defer { folder.done() }
        try folder.write("{}")
        try "{ // the user's own\n}".write(to: folder.config.commentedFile, atomically: true, encoding: .utf8)
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused],
                               "ensemble-studio": [.running(version: nil, models: Self.studioModels(), defaultContext: nil)]])
        let center = LocalModelsCenter.forTests(probe: probe, providerConfig: folder.config)
        await center.refresh()

        let id = try #require(await center.addServer(address: "192.168.1.20:1234", name: "Studio"))
        #expect(center.notices[LocalModelsCenter.addKey]?.tone == .done)
        #expect(center.notices[LocalModelsCenter.addKey]?.text.hasSuffix("OpenCode's config was not changed: the entry to paste is under Studio.") == true)
        #expect(!center.hasEngineEntry(id, engineModels: []))
        let notice = try #require(center.notices[id])
        #expect(notice.tone == .problem)
        #expect(notice.text.hasPrefix("OpenCode reads "))
        let snippet = try #require(notice.snippet)
        #expect(snippet.hasPrefix("\"ensemble-studio\": {"))
        #expect(snippet.contains("\"baseURL\": \"http://192.168.1.20:1234/v1\""))
        // Untouched; the engine's list stands in for the file, and it does not know the server.
        #expect(try folder.text() == "{}")
        #expect(center.configEntries == nil)
        #expect(center.entries(forServer: id, engineModels: []).compactMap(\.problem).allSatisfy { $0 == .serverNotAdded || $0 == .notAChatModel })
        // Once the user pasted it and the engine lists the models, they can be used.
        let listed = Self.studioModels().filter(\.isChatModel).map { ModelInfo(ref: $0.ref, name: $0.name, providerName: "Studio") }
        #expect(center.entries(forServer: id, engineModels: listed).map(\.problem) == [nil, nil, .notAChatModel])
        #expect(center.hasEngineEntry(id, engineModels: listed))

        // Forgetting it changes nothing in a file Ensemble cannot change, and says which entry to remove by hand.
        center.removeServer(id)
        #expect(center.status(for: id) == nil)
        #expect(center.notices[LocalModelsCenter.addKey] == .problem("Ensemble forgot Studio and could not change OpenCode's config. If it has an entry, remove \"ensemble-studio\" under \"providers\" in \(OpenCodeProviderConfig.shownPath(folder.config.commentedFile)) yourself."))
        #expect(try folder.text() == "{}")
    }

    @Test func anAddedServerWhoseEntryWasNotWrittenCanBeAddedToTheConfigLater() async throws {
        let folder = try Folder()
        defer { folder.done() }
        try folder.write("{}")
        try "{ // the user's own\n}".write(to: folder.config.commentedFile, atomically: true, encoding: .utf8)
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused],
                               "ensemble-studio": [.running(version: nil, models: Self.studioModels(), defaultContext: nil)],
                               "ensemble-box": [.running(version: nil, models: Self.studioModels("ensemble-box"), defaultContext: nil)]])
        let store = LocalServerStore()
        let center = LocalModelsCenter.forTests(probe: probe, serverStore: store, providerConfig: folder.config)
        await center.refresh()
        let id = try #require(await center.addServer(address: "192.168.1.20:1234", name: "Studio"))
        #expect(await center.addServer(address: "192.168.1.21:1234", name: "Box") == "ensemble-box")
        #expect(try folder.text() == "{}")

        // The next launch: the notice with the entry to paste is gone, and the page says "Add it to OpenCode's config
        // to use its models". There is a button that does it.
        let later = LocalModelsCenter.forTests(probe: probe, serverStore: store, providerConfig: folder.config)
        await later.refresh()
        #expect(later.notices[id] == nil)
        #expect(later.entries(forServer: id, engineModels: []).first?.problem == .serverNotAdded)
        #expect(later.canAddToEngine(id))
        // While the file still cannot be changed, a click writes nothing and brings the entry to paste back.
        #expect(await later.addToEngine(id) == false)
        #expect(try folder.text() == "{}")
        #expect(later.notices[id]?.snippet?.hasPrefix("\"ensemble-studio\": {") == true)

        // The user moved the commented file away: the next click writes the entry, and the button goes.
        try FileManager.default.removeItem(at: folder.config.commentedFile)
        #expect(await later.addToEngine(id))
        #expect(try folder.config.ensembleEntries() == [id: ["google/gemma-4-12b", "qwen3-4b-mlx"]])
        #expect(later.notices[id] == nil)
        #expect(!later.canAddToEngine(id))
        #expect(later.hasEngineEntry(id, engineModels: []))
        // It stays where it was on the page, among the servers the user added.
        #expect(store.servers.map(\.id) == [id, "ensemble-box"])
        #expect(later.statuses.map(\.id) == ["ollama", "lmstudio", id, "ensemble-box"])
        #expect(later.canAddToEngine("ensemble-box"))

        // Not for a server that does not answer: there is nothing to write for it.
        try folder.config.remove(id: id)
        probe.set(id, .refused)
        await later.refresh(force: true)
        #expect(later.status(for: id)?.isRunning == false)
        #expect(!later.canAddToEngine(id))
    }

    @Test func removingAServerRemovesItsEntryAndNothingElse() async throws {
        let folder = try Folder()
        defer { folder.done() }
        try folder.write(OpenCodeProviderConfigTests.usersOwn)
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused],
                               "ensemble-studio": [.running(version: nil, models: Self.studioModels(), defaultContext: nil)]])
        let store = LocalServerStore()
        let center = LocalModelsCenter.forTests(probe: probe, serverStore: store, providerConfig: folder.config)
        await center.refresh()
        let id = try #require(await center.addServer(address: "192.168.1.20:1234", name: "Studio"))

        center.removeServer("ollama")
        #expect(center.servers.map(\.id) == ["ollama", "lmstudio", id])
        #expect(center.hasEngineEntry(id, engineModels: []))
        center.removeServer(id)
        #expect(center.servers.map(\.id) == ["ollama", "lmstudio"])
        #expect(center.status(for: id) == nil)
        #expect(store.servers.isEmpty)
        #expect(center.notices[LocalModelsCenter.addKey] == .done("Removed Studio and its entry in OpenCode's config."))
        let root = try OrderedJSON.parse(Data(try folder.text().utf8))
        #expect(root["providers"]?.members?.map(\.key) == ["mock", "ollama"])
        #expect(root == (try OrderedJSON.parse(Data(OpenCodeProviderConfigTests.usersOwn.utf8))))
    }

    @Test func anEntryThatNoLongerListsTheServersModelsSaysSoAndCanBeWrittenAgain() async throws {
        let folder = try Folder()
        defer { folder.done() }
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused],
                               "ensemble-studio": [.running(version: nil, models: Self.studioModels(), defaultContext: nil)]])
        let center = LocalModelsCenter.forTests(probe: probe, providerConfig: folder.config)
        await center.refresh()
        let id = try #require(await center.addServer(address: "192.168.1.20:1234", name: "Studio"))
        let engine = Self.studioModels().filter(\.isChatModel).map { ModelInfo(ref: $0.ref, name: $0.name, providerName: "Studio") }
        #expect(!center.entryIsOutOfDate(id, engineModels: engine))

        // A model was loaded into the server since.
        let newer = LocalModel(serverID: id, modelID: "mistral-small", name: "Mistral Small", tools: .yes)
        probe.set(id, .running(version: nil, models: Self.studioModels() + [newer], defaultContext: nil))
        await center.refresh(force: true)
        #expect(center.entryIsOutOfDate(id, engineModels: engine))
        #expect(center.entries(forServer: id, engineModels: engine).last?.problem == .notInConfig)
        #expect(center.updateEngineEntry(id))
        #expect(try folder.config.ensembleEntries()[id] == ["google/gemma-4-12b", "qwen3-4b-mlx", "mistral-small"])
        #expect(!center.entryIsOutOfDate(id, engineModels: engine))
        #expect(center.entries(forServer: id, engineModels: engine).last?.problem == .notListedByEngine)
        // Only added servers have an entry to write.
        #expect(!center.updateEngineEntry("ollama"))
    }

    // MARK: Tool calling

    @Test func aToolTestIsKeptAndStandsForToolCallingTheRuntimeDoesNotKnow() async throws {
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused],
                               "ensemble-llamacpp": [.running(version: nil, models: [Self.llama], defaultContext: nil)]])
        let requests = FakeRequests()
        let store = LocalServerStore()
        let clock = LocalTestClock()
        let center = LocalModelsCenter.forTests(lookFor: Self.groups, probe: probe, requests: requests, serverStore: store, clock: clock)
        await center.refresh()
        #expect(center.model(for: Self.llama.ref)?.tools == .unknown)

        await center.testToolCalling(Self.llama.ref)
        #expect(requests.tested == [Self.llama.ref])
        #expect(center.model(for: Self.llama.ref)?.tools == .yes)
        #expect(center.notices[ModelBilling.key(for: Self.llama.ref)] == .done("Called the test tool, so agents can use it."))
        #expect(store.toolTest(serverID: "ensemble-llamacpp", modelID: Self.llama.modelID)?.result == .yes)
        #expect(store.toolTest(serverID: "ensemble-llamacpp", modelID: Self.llama.modelID)?.checked == clock.now)
        // It holds through the next check, and the next launch.
        await center.refresh(force: true)
        #expect(center.model(for: Self.llama.ref)?.tools == .yes)
        let next = LocalModelsCenter.forTests(lookFor: Self.groups, probe: probe, serverStore: store)
        await next.refresh()
        #expect(next.model(for: Self.llama.ref)?.tools == .yes)

        // A no is kept too, and makes the model one sessions cannot use.
        requests.answerToolTests(with: .answeredWithoutTheTool)
        await center.testToolCalling(Self.llama.ref)
        #expect(center.model(for: Self.llama.ref)?.tools == .no)
        #expect(center.problem(for: Self.llama.ref) == .noToolCalling)
        #expect(center.notices[ModelBilling.key(for: Self.llama.ref)] == .problem("Answered in text instead of calling the test tool."))

        // A test that could not tell keeps what was known and says why.
        requests.answerToolTests(with: .failed("no answer in time."))
        await center.testToolCalling(Self.llama.ref)
        #expect(center.model(for: Self.llama.ref)?.tools == .no)
        #expect(store.toolTests.count == 1)
        #expect(center.notices[ModelBilling.key(for: Self.llama.ref)] == .problem("The test did not finish: no answer in time."))
    }

    @Test func aTestNeverOverridesWhatTheRuntimeItselfSays() async {
        let store = LocalServerStore()
        store.setToolTest(SavedToolTest(serverID: "ollama", modelID: LocalModel.coder3bBase.modelID, result: .yes, detail: "", checked: Date()))
        let probe = FakeProbe(["ollama": [.running(version: nil, models: [.coder3bBase], defaultContext: nil)], "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe, serverStore: store)
        await center.refresh()
        #expect(center.model(for: LocalModel.coder3bBase.ref)?.tools == .no)
    }

    // MARK: Ollama's copy with a larger context

    @Test func aCopyWithALargerContextIsOfferedOnlyWhereItHelps() async {
        func model(_ id: String, running: Int?, trained: Int?, tools: LocalCapability = .yes, chat: Bool = true, elsewhere: Bool = false) -> LocalModel {
            LocalModel(serverID: "ollama", modelID: id, trainedContext: trained, runningContext: running, tools: tools, isChatModel: chat,
                       runsElsewhere: elsewhere)
        }
        let small = model("qwen2.5-coder:7b", running: 8192, trained: 32768)
        let models = [small,
                      model("qwen2.5-coder:3b-base", running: 8192, trained: 32768, tools: .no),
                      model("tiny:1b", running: 8192, trained: 8192),
                      model("roomy:8b", running: 32768, trained: 131_072),
                      model("unknown:8b", running: nil, trained: 131_072),
                      model("glm-4.6:cloud", running: 8192, trained: 131_072, elsewhere: true),
                      model("nomic-embed-text:latest", running: 8192, trained: 32768, chat: false),
                      model("llama3.1:8b", running: 8192, trained: 131_072),
                      model("llama3.1:8b-32k", running: 32768, trained: 131_072)]
        let lmStudio = LocalModel(serverID: "lmstudio", modelID: "google/gemma-4-12b", trainedContext: 131_072, runningContext: 4096, tools: .yes)
        let probe = FakeProbe(["ollama": [.running(version: nil, models: models, defaultContext: 8192)],
                               "lmstudio": [.running(version: nil, models: [lmStudio], defaultContext: nil)]])
        let center = LocalModelsCenter.forTests(probe: probe)
        await center.refresh()
        let offered = models.filter(center.offersLongerContextCopy).map(\.modelID)
        // llama3.1:8b already has its copy (llama3.1:8b-32k): only the coder model is offered one.
        #expect(offered == ["qwen2.5-coder:7b"])
        #expect(!center.offersLongerContextCopy(of: lmStudio))
        #expect(LocalModelsCenter.copyName(for: "qwen2.5-coder:7b") == "qwen2.5-coder:7b-32k")
        #expect(LocalModelsCenter.copyName(for: "llama3.1:latest") == "llama3.1:32k")
        #expect(LocalModelsCenter.copyName(for: "llama3.1:8b") == "llama3.1:8b-32k")
        #expect(LocalModelsCenter.copyName(for: "mistral") == "mistral:32k")
        #expect(LocalModelsCenter.copyName(for: "hf.co/user/repo:Q4_K_M") == "hf.co/user/repo:Q4_K_M-32k")
    }

    @Test func makingTheCopyAsksOllamaOnceAndLooksAgain() async {
        let small = LocalModel(serverID: "ollama", modelID: "qwen2.5-coder:7b", trainedContext: 32768, runningContext: 8192, tools: .yes)
        let probe = FakeProbe(["ollama": [.running(version: nil, models: [small], defaultContext: 8192)], "lmstudio": [.refused]])
        let requests = FakeRequests()
        let center = LocalModelsCenter.forTests(probe: probe, requests: requests)
        await center.refresh()
        let key = ModelBilling.key(for: small.ref)

        requests.failCopies(with: "Ollama said: no space left on device")
        await center.makeLongerContextCopy(of: small.ref)
        #expect(center.notices[key] == .problem("Ollama said: no space left on device"))
        #expect(probe.count("ollama") == 1)

        requests.failCopies(with: nil)
        var copy = small
        copy.modelID = "qwen2.5-coder:7b-32k"
        copy.runningContext = 32768
        probe.set("ollama", .running(version: nil, models: [small, copy], defaultContext: 8192))
        await center.makeLongerContextCopy(of: small.ref)
        #expect(requests.copies.last == FakeRequests.Copy(serverID: "ollama", from: "qwen2.5-coder:7b", name: "qwen2.5-coder:7b-32k", context: 32768))
        #expect(center.notices[key] == .done("Made qwen2.5-coder:7b-32k, the same model with a 32k context. Pick it to use the larger context."))
        // It looked again, found the copy, and offers no second one.
        #expect(probe.count("ollama") == 2)
        #expect(center.model(for: copy.ref)?.runningContext == 32768)
        #expect(!center.offersLongerContextCopy(of: small))
        await center.makeLongerContextCopy(of: small.ref)
        #expect(requests.copies.count == 2)
        // Never for a model that is not on Ollama.
        await center.makeLongerContextCopy(of: ModelRef(providerID: "lmstudio", id: "x"))
        #expect(requests.copies.count == 2)
    }

    @Test func aServerAddedWhileACheckRunsStaysOnThePage() async throws {
        // The page asks every 5 seconds; the user adds a server while one of those checks waits for Ollama.
        let probe = GatedProbe(["ensemble-studio": .running(version: nil, models: Self.studioModels(), defaultContext: nil)], gated: "ollama")
        let center = LocalModelsCenter.forTests(probe: probe)
        let check = Task { await center.refresh(force: true) }
        try await waitUntil("the check to ask Ollama") { probe.waiting }
        let id = try #require(await center.addServer(address: "192.168.1.20:1234", name: "Studio"))
        #expect(center.status(for: id)?.isRunning == true)

        probe.open()
        await check.value
        // The check did not ask the new server, and does not take it off the page.
        #expect(center.status(for: id)?.models.map(\.modelID) == Self.studioModels().map(\.modelID))
        #expect(center.statuses.map(\.id) == ["ollama", "lmstudio", id])
        // The next check asks it like any other.
        await center.refresh(force: true)
        #expect(center.statuses.map(\.id) == ["ollama", "lmstudio", id])
    }

    @Test func checkAgainDuringOneOfThePagesChecksStillLooksForOtherRuntimes() async throws {
        let probe = GatedProbe([:], gated: "ollama")
        probe.open()
        let center = LocalModelsCenter.forTests(lookFor: Self.groups, probe: probe)
        await center.refresh()
        #expect(probe.count("ensemble-jan") == 1)

        // One of the page's checks every 5 seconds, which does not look again so soon, waits for Ollama...
        probe.close()
        let pageCheck = Task { await center.refresh(force: true) }
        try await waitUntil("the page's check to ask Ollama") { probe.waiting }
        // ...when the user presses Check again, whose help says it looks for other runtimes. Ollama answers once
        // Check again waits for the running check.
        Task { probe.open() }
        await center.refresh(force: true, lookForOthers: true)
        await pageCheck.value
        #expect(probe.count("ensemble-jan") == 2)
        #expect(probe.count("ollama") == 3)

        // A call that only wants the models waits for the running check and asks nothing more.
        probe.close()
        let another = Task { await center.refresh(force: true) }
        try await waitUntil("the check to ask Ollama") { probe.waiting }
        Task { probe.open() }
        await center.refresh(force: true)
        await another.value
        #expect(probe.count("ollama") == 4)
        #expect(probe.count("ensemble-jan") == 2)
    }

    // MARK: States

    @Test func aServerThatWantsAKeyOrThatMacOSBlocksHasItsOwnState() async {
        let probe = FakeProbe(["ollama": [.needsKey], "lmstudio": [.blockedByTransportSecurity]])
        let center = LocalModelsCenter.forTests(probe: probe)
        await center.refresh()
        #expect(center.statuses.map(\.state) == [.needsKey, .blockedByTransportSecurity])
        #expect(center.statuses.map(LocalModelText.status) == [
            "Asks for a key, which Ensemble cannot send to local servers yet",
            "macOS blocked the request: plain HTTP to this name is not allowed",
        ])
        #expect(center.problem(for: LocalModel.coder7b.ref) == .runtimeNotRunning(runtime: "Ollama"))
    }

    @Test func aFixedCenterChangesNothingWhenItsButtonsArePressed() async {
        let found = LocalServerStatus(server: .detected(.llamaCpp), state: .running(version: nil), models: [Self.llama])
        let center = LocalModelsCenter.fixed([found])
        #expect(center.canAddToEngine("ensemble-llamacpp"))
        #expect(center.configFilePath == nil)
        #expect(await center.addToEngine("ensemble-llamacpp") == false)
        #expect(center.notices["ensemble-llamacpp"] == .problem("This copy of Ensemble does not change OpenCode's config."))
        await center.testToolCalling(Self.llama.ref)
        #expect(center.model(for: Self.llama.ref)?.tools == .unknown)
        #expect(center.notices[ModelBilling.key(for: Self.llama.ref)]?.tone == .problem)
    }
}

/// What the Local models page says about servers, entries and the buttons that write or send something.
@Suite struct LocalServersTextTests {
    @Test func theButtonsThatWriteSayWhatAndWhere() {
        let path = "~/.config/opencode/opencode.json"
        #expect(LocalModelText.addHelp(configPath: path) == "Adds an entry for this server to OpenCode's config file, ~/.config/opencode/opencode.json, so sessions can use its models.")
        #expect(LocalModelText.addServerHelp(configPath: nil) == "Asks the server for its models, then adds an entry for it to OpenCode's config file, ~/.config/opencode/opencode.json.")
        #expect(LocalModelText.updateHelp(configPath: "/Users/me/cfg/opencode/opencode.json").contains("OpenCode's config file, /Users/me/cfg/opencode/opencode.json, again"))
        #expect(LocalModelText.removeHelp(configPath: path) == "Forgets this server and removes its entry from OpenCode's config file, ~/.config/opencode/opencode.json.")
        // A server whose entry was never written has nothing in the file to remove.
        #expect(LocalModelText.removeHelp(configPath: path, hasEntry: false) == "Forgets this server. OpenCode's config file, ~/.config/opencode/opencode.json, has no entry for it.")
        #expect(LocalModelText.copyButton == "Make a copy with a 32k context")
        #expect(LocalModelText.copyHelp(.coder7b) == "Asks Ollama to make qwen2.5-coder:7b-32k from the same weights with a 32k context. Nothing is downloaded.")
        let server = LocalServer(.custom, root: URL(string: "http://192.168.1.30:8080")!, id: "ensemble-mac-mini", name: "Mac mini", origin: .added)
        #expect(LocalModelText.toolTestHelp(server) == "Sends one short request with a test tool straight to Mac mini, which loads the model. The answer is kept.")
        #expect(LocalModelText.unknownContextSentence == "The server does not say its context, so OpenCode is told 32k. If it runs with less, turns fail or lose text.")
    }

    @Test func eachStateAndProblemSaysWhatIsTrue() {
        // A model only the engine lists, under a runtime that is not running, may be gone: the engine keeps its last list.
        #expect(LocalModelText.problemSentence(.runtimeNotRunning(runtime: "LM Studio"), runtime: "LM Studio", remembered: true)
            == "The engine remembers it from when LM Studio last ran. Start LM Studio to see whether it still has it.")
        #expect(LocalModelText.problemSentence(.runtimeNotRunning(runtime: "LM Studio"), runtime: "LM Studio") == "Start LM Studio to use it.")
        #expect(LocalModelText.problemSentence(.serverNotAdded, runtime: "llama.cpp server")
            == "OpenCode does not know this server yet. Add it to OpenCode's config to use its models.")
        #expect(LocalModelText.problemSentence(.notInConfig, runtime: "Mac mini")
            == "Mac mini has it, and its entry in OpenCode's config does not list it yet. Update the entry to use it.")
        // Only a runtime Ensemble knows can be called installed; a server the user added on this Mac is just not answering.
        let added = LocalServer(.custom, root: URL(string: "http://127.0.0.1:9000")!, id: "ensemble-box", origin: .added)
        #expect(LocalModelText.status(LocalServerStatus(server: added, state: .notRunning)) == "Not answering")
        #expect(LocalModelText.status(LocalServerStatus(server: LocalServer(.ollama), state: .notRunning)) == "Installed, not running")
        #expect(LocalModelText.contextAdvice(.llamaCpp) == "Agents need about 16k: start llama-server with a larger --ctx-size.")
        #expect(LocalModelText.noModelsSentence(.koboldCpp) == "KoboldCpp lists no models.")
        // LM Studio comes with an embedding model, which the page lists below: it has models, and no chat model.
        #expect(LocalModelText.noModelsSentence(.lmStudio, hasOtherModels: true) == "LM Studio has no chat models yet. Download one in LM Studio's Discover tab.")
        #expect(LocalModelText.noModelsSentence(.lmStudio) == "LM Studio has no models yet. Download one in LM Studio's Discover tab.")
        #expect(LocalModelText.noModelsSentence(.ollama, hasOtherModels: true) == "Ollama has no chat models yet. Download one in a terminal, for example:")
    }
}

/// Models of servers Ensemble wrote into OpenCode's config, in the model picker.
@Suite struct AddedServerCatalogTests {
    @Test func theirModelsAreOnThisMacGroupedUnderTheServersName() throws {
        let models = [
            ModelInfo(ref: ModelRef(providerID: "ensemble-studio", id: "google/gemma-4-12b"), name: "Gemma 4 12B", providerName: "Studio"),
            ModelInfo(ref: ModelRef(providerID: "ensemble-llamacpp", id: "../models/Llama-3.1-8B-Instruct-Q4_K_M.gguf"),
                      name: "Llama-3.1-8B-Instruct-Q4_K_M", providerName: "llama.cpp server"),
            ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"), name: "qwen2.5-coder:7b", providerName: "Ollama"),
            ModelInfo(ref: ModelRef(providerID: "vllm", id: "Qwen/Qwen2.5-7B-Instruct"), name: "Qwen2.5 7B Instruct", providerName: "vLLM"),
        ]
        // Before the engine's billing map arrives, and with a map that does not name them.
        for billing in [nil, ["claude-code": ModelBilling.subscription]] as [[String: ModelBilling]?] {
            let folders = ModelCatalog.folders(models, billing: billing)
            let local = try #require(folders.first { $0.maker == .local })
            #expect(local.all.count == 4)
            // Ollama first, then the others by the name the engine gives their provider (the entry's name).
            #expect(ModelCatalog.localGroups(local).map(\.name) == ["Ollama", "llama.cpp server", "Studio", "vLLM"])
        }
        // An id that only looks like Ensemble's is not one.
        let other = ModelInfo(ref: ModelRef(providerID: "ensemble", id: "x"), name: "X", providerName: "Someone")
        #expect(ModelCatalog.folders([other], billing: nil).first { $0.maker == .local } == nil)
    }
}

/// Answers at once, except for one server, whose question waits until `open()`.
private final class GatedProbe: LocalRuntimeProbing, @unchecked Sendable {
    private struct State {
        var answers: [String: LocalProbeAnswer]
        var gated: String
        var waiter: CheckedContinuation<Void, Never>?
        var isOpen = false
        var asked: [String] = []
    }

    private let state: Mutex<State>

    init(_ answers: [String: LocalProbeAnswer], gated: String) {
        state = Mutex(State(answers: answers, gated: gated))
    }

    /// True while the gated server's question waits.
    var waiting: Bool { state.withLock { $0.waiter != nil } }
    /// How often the server `id` was asked.
    func count(_ id: String) -> Int { state.withLock { $0.asked.filter { $0 == id }.count } }
    /// Questions to the gated server wait again.
    func close() { state.withLock { $0.isOpen = false } }

    func open() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.isOpen = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }

    func answer(from server: LocalServer) async -> LocalProbeAnswer {
        let gated = state.withLock { state -> Bool in
            state.asked.append(server.id)
            return state.gated == server.id && !state.isOpen
        }
        if gated {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    if state.isOpen { return true }
                    state.waiter = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
        return state.withLock { $0.answers[server.id] ?? .refused }
    }
}
