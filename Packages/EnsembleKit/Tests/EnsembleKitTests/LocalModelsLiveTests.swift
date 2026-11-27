#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// Local models against the real `opencode` binary, with the mock posing as Ollama. Runs only with
/// `ENSEMBLE_LIVE_TESTS=1`. No real runtime is touched and no real config is written: the engine is a private server in
/// a temporary folder, told through a temporary `OPENCODE_CONFIG` file that Ollama is at the mock's address.
@Suite("Local models live", .serialized, .enabled(if: LiveConfig.enabled))
struct LocalModelsLiveTests {
    @MainActor
    @Test func aRuntimeStartedAfterTheEngineShowsUpAndOneThatStopsIsNotOfferedAsUsable() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ens-local-live-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // A port nothing listens on yet: where "Ollama" will be started later.
        let placeholder = try await StubHTTPServer.start()
        let port = Int(placeholder.port)
        placeholder.stop()
        let address = URL(string: "http://127.0.0.1:\(port)")!

        // The user's config, as a file only this server reads: Ollama is not on its usual port.
        let config: JSONValue = ["$schema": "https://opencode.ai/config.json",
                                 "providers": ["ollama": ["settings": ["baseURL": .string("\(address.absoluteString)/v1")]]]]
        let configFile = root.appendingPathComponent("user-opencode.json")
        try config.prettyJSONText.write(to: configFile, atomically: true, encoding: .utf8)

        let executable = try #require(EngineManager.locate(in: EngineManager.defaultSearchPaths()))
        let server = PrivateOpenCodeServer(configuration: .init(dataDirectory: root.appendingPathComponent("private"),
                                                                extraEnvironment: ["OPENCODE_CONFIG": configFile.path]))
        server.start(executable: executable)
        defer { server.stop() }
        try await waitUntil("the private server to start") { server.client != nil }
        let client = try #require(server.client)

        // Which of the engine's events arrive, for the report.
        let seen = Mutex<[String]>([])
        let listener = Task {
            for await event in client.events() {
                if case .other(let type) = event { seen.withLock { $0.append(type) } }
            }
        }
        defer { listener.cancel() }

        let store = SessionStore(engine: client, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        func ollamaModels() -> [ModelInfo] { store.models.filter { $0.ref.providerID == "ollama" } }
        #expect(ollamaModels().isEmpty, "the engine lists Ollama models before anything runs at \(address): \(ollamaModels().map(\.id))")

        let center = LocalModelsCenter(servers: [LocalServer(.ollama, root: address)], probe: LocalRuntimeProbe(timeout: 10),
                                       launcher: FakeLauncher(existing: ["/Applications/Ollama.app"]))
        store.watchLocalModels(center)
        await center.refresh()
        #expect(center.status(for: "ollama")?.state == .notRunning)

        // "Ollama" starts, after the engine and the store. Nothing is refreshed by hand from here: the engine has to
        // find it (it looks every 30 seconds) and say so, and the store has to follow its events.
        let started = Date()
        let mock = try await MockRuntime.start(flavor: "ollama", port: port)
        defer { mock.stop() }
        try await waitUntil("the engine's events to bring the Ollama models into the store") { ollamaModels().count == 3 }
        let took = Date().timeIntervalSince(started)
        let events = seen.withLock { $0 }
        print("local live: the store listed \(ollamaModels().map(\.id)) \(String(format: "%.1f", took)) s after the runtime started; events: \(Set(events).sorted())")
        #expect(!Set(events).isDisjoint(with: SessionStore.modelListEventTypes), "none of \(SessionStore.modelListEventTypes.sorted()) arrived: \(Set(events).sorted())")

        // The engine's list and the runtime's own, joined by provider and whole model id.
        #expect(Set(ollamaModels().map(\.ref.id)) == ["qwen2.5-coder:7b", "qwen2.5-coder:3b-base", "qwen2.5-coder:7b-base"])
        #expect(store.model(for: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"))?.supportsTools == true)
        #expect(store.model(for: ModelRef(providerID: "ollama", id: "qwen2.5-coder:3b-base"))?.supportsTools == false)
        await center.refresh(force: true)
        #expect(center.status(for: "ollama")?.state == .running(version: "0.40.17"))
        let entries = center.entries(forServer: "ollama", engineModels: store.models)
        #expect(entries.map(\.ref.id) == ["qwen2.5-coder:7b", "qwen2.5-coder:3b-base", "qwen2.5-coder:7b-base"])
        #expect(entries.allSatisfy { $0.runtime != nil && $0.engine != nil })
        #expect(entries.map(\.problem) == [nil, .noToolCalling, .noToolCalling])
        #expect(entries.first?.runtime?.sizeBytes == 4_683_087_561)
        #expect(store.models.filter { $0.ref.providerID == "ollama" }.map(store.isUsable).filter { $0 }.count == 1)

        // The engine's own billing list says they are on this Mac.
        let billing = try await client.modelBilling()
        for model in ollamaModels() {
            #expect(billing[ModelBilling.key(for: model.ref)] == .local, "\(model.id)")
        }

        // Reading the list does not make the engine announce it again, so following its events cannot go round in a
        // circle. Nothing announces that something did not happen, hence the fixed wait.
        let quietFrom = seen.withLock { $0.count }
        await store.refreshProviders()
        try await Task.sleep(for: .seconds(4))
        let after = seen.withLock { Array($0.dropFirst(quietFrom)) }.filter { SessionStore.modelListEventTypes.contains($0) }
        #expect(after.isEmpty, "the engine sent \(after) after its model list was only read")
        #expect(store.modelReloadTask == nil)

        // "Ollama" quits. The engine keeps listing its models; asked directly, it does not answer, and the model is
        // still in the list with its reason instead of being offered as usable.
        mock.stop()
        try await pollUntil("the stopped mock to refuse connections") {
            await center.refresh(force: true)
            return center.status(for: "ollama")?.isRunning == false
        }
        let coder = ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b")
        #expect(center.status(for: "ollama")?.state == .notRunning)
        #expect(store.model(for: coder) != nil, "the engine dropped the model at once; the stale list this guards against did not happen")
        #expect(store.localProblem(for: coder) == .runtimeNotRunning(runtime: "Ollama"))
        if let model = store.model(for: coder) { #expect(!store.isUsable(model)) }
        print("local live: after the runtime stopped the engine still lists \(ollamaModels().map(\.id)); the store says \(store.localProblem(for: coder)?.text ?? "nothing")")
    }
}
#endif
