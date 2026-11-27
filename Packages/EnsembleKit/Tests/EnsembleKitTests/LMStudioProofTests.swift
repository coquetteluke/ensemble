#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// The proof on a real LM Studio: Ensemble's probe and center read it, then one short agent turn that needs one tool
/// call runs on its biggest chat model that can call tools, through a private OpenCode server in a temporary folder.
///
/// Runs only with `ENSEMBLE_LIVE_LMSTUDIO=1`, against the LM Studio server on this Mac, which the person running it
/// starts and stops (`lms server start`, `lms unload --all`, `lms server stop`). It loads a model, which takes memory
/// and time; it downloads nothing and changes no setting. Ollama is never asked: the engine is told it is on a port
/// nothing listens on, and the center looks at LM Studio alone.
@Suite("LM Studio proof", .serialized, .enabled(if: ProcessInfo.processInfo.environment["ENSEMBLE_LIVE_LMSTUDIO"] == "1"))
struct LMStudioProofTests {
    @MainActor
    @Test func ensembleReadsLMStudioAndOneAgentTurnRunsOnItsBiggestToolModel() async throws {
        func note(_ text: String) { print("lmstudio proof: \(text)") }

        // Ensemble's own view, straight from LM Studio.
        let probe = LocalRuntimeProbe(timeout: 15)
        let center = LocalModelsCenter(servers: [LocalServer(.lmStudio)], probe: probe, launcher: FakeLauncher())
        await center.refresh()
        let status = try #require(center.status(for: "lmstudio"))
        note("center state \(status.state), \(status.models.count) models")
        for model in status.models {
            note("model \(model.modelID) name=\(model.name) size=\(model.sizeBytes.map(String.init) ?? "nil") params=\(model.parameterSize ?? "nil") quant=\(model.quantization ?? "nil") format=\(model.format ?? "nil") trained=\(model.trainedContext.map(String.init) ?? "nil") running=\(model.runningContext.map(String.init) ?? "nil") loaded=\(model.loaded) tools=\(model.tools) vision=\(model.vision) chat=\(model.isChatModel)")
        }
        #expect(status.isRunning)
        let candidates = status.models.filter { $0.isChatModel && $0.tools == .yes }
        let chosen = try #require(candidates.max { ($0.sizeBytes ?? 0) < ($1.sizeBytes ?? 0) }, "no chat model that can call tools")
        note("chosen \(chosen.modelID) (\(chosen.sizeBytes.map(LocalModelText.size) ?? "size unknown"))")

        let fm = FileManager.default
        let base = URL(fileURLWithPath: WorkspaceTrust.resolvedPath(fm.temporaryDirectory.path) ?? fm.temporaryDirectory.path)
        let root = base.appendingPathComponent("ens-lmstudio-proof-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // The engine's config for this server alone: Ollama on a port nothing listens on, LM Studio where it is.
        let placeholder = try await StubHTTPServer.start()
        let deadPort = Int(placeholder.port)
        placeholder.stop()
        let configHome = root.appendingPathComponent("config", isDirectory: true)
        let configFile = OpenCodeProviderConfig.globalFile(environment: ["XDG_CONFIG_HOME": configHome.path])
        try fm.createDirectory(at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let config: JSONValue = ["$schema": "https://opencode.ai/config.json",
                                 "providers": ["ollama": ["settings": ["baseURL": .string("http://127.0.0.1:\(deadPort)/v1")]]]]
        try config.prettyJSONText.write(to: configFile, atomically: true, encoding: .utf8)

        let executable = try #require(EngineManager.locate(in: EngineManager.defaultSearchPaths()))
        let server = PrivateOpenCodeServer(configuration: .init(dataDirectory: root.appendingPathComponent("private"),
                                                                extraEnvironment: ["XDG_CONFIG_HOME": configHome.path]))
        server.start(executable: executable)
        defer { server.stop() }
        try await waitUntil("the private server to start") { server.client != nil }
        let client = try #require(server.client)
        let recorder = EventRecorder()
        let listener = Task { for await event in client.events() { await recorder.append(event) } }
        defer { listener.cancel() }

        let store = SessionStore(engine: client, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        store.watchLocalModels(center)
        let ref = ModelRef(providerID: "lmstudio", id: chosen.modelID)
        try await pollUntil("the engine to list \(ref)") {
            if store.model(for: ref) == nil { await store.refreshProviders() }
            return store.model(for: ref) != nil
        }
        let info = try #require(store.model(for: ref))
        note("engine lists \(ref): context=\(info.contextLimit.map(String.init) ?? "nil") tools=\(info.supportsTools.map(String.init) ?? "nil") input=\(info.inputKinds ?? [])")
        let entries = center.entries(forServer: "lmstudio", engineModels: store.models)
        note("center entries: " + entries.map { "\($0.ref.id)=\($0.problem?.text ?? "usable")" }.joined(separator: ", "))
        #expect(store.isUsable(info))

        // One short turn that needs one tool call.
        let session = try await client.createSession(directory: project.path, model: ref, agent: nil, permissionMode: .ask, parentID: nil)
        defer { Task { try? await client.deleteSession(session.id) } }
        let mark = await recorder.mark()
        let started = Date()
        try await client.prompt(session.id, text: "Run the shell command `echo ensemble-lm-ok` with your tool, then tell me what it printed.", files: [])
        let first = try await recorder.waitFor("a permission prompt or the end of the turn", after: mark, timeout: 900) { event in
            switch event {
            case .permissionAsked(let request): request.sessionID == session.id
            case .executionEnded(let id, _, _): id == session.id
            default: false
            }
        }
        let firstAfter = Date().timeIntervalSince(started)
        var outcome = "none"
        var error: String?
        if case .permissionAsked(let request) = first {
            note("asked to run \(request.kind): \(request.title) after \(String(format: "%.1f", firstAfter)) s")
            let replied = await recorder.mark()
            try await client.replyPermission(sessionID: session.id, requestID: request.id, decision: .once, message: nil)
            let ended = try await recorder.waitFor("the turn to end", after: replied, timeout: 900) { event in
                if case .executionEnded(let id, _, _) = event { return id == session.id }
                return false
            }
            if case .executionEnded(_, let result, let message) = ended { outcome = result; error = message }
        } else if case .executionEnded(_, let result, let message) = first {
            note("the turn ended without asking to run anything after \(String(format: "%.1f", firstAfter)) s")
            outcome = result
            error = message
        }
        let total = Date().timeIntervalSince(started)
        let events = await recorder.all().dropFirst(mark)
        let tools = events.compactMap { event -> ToolCallInfo? in
            if case .toolUpdated(let id, let tool) = event, id == session.id { return tool }
            return nil
        }
        for tool in tools.filter({ $0.status == .succeeded || $0.status == .failed }) {
            note("tool \(tool.name) \(tool.status) output=\(tool.outputPreview?.prefix(200) ?? "nil")")
        }
        let transcript = (try? await client.transcript(session.id)) ?? []
        for item in transcript {
            if case .agentText(_, let text, _, _) = item { note("agent said: \(text.prefix(400))") }
        }
        note("outcome \(outcome) error=\(error ?? "nil") total \(String(format: "%.1f", total)) s")

        // What LM Studio loaded the model with.
        await center.refresh(force: true)
        if let loaded = center.model(for: ref) {
            note("after the turn: loaded=\(loaded.loaded) running context=\(loaded.runningContext.map(String.init) ?? "nil") of \(loaded.trainedContext.map(String.init) ?? "nil")")
        }
        #expect(outcome == "succeeded", "\(error ?? "")")
        #expect(tools.contains { $0.status == .succeeded && ($0.outputPreview ?? "").contains("ensemble-lm-ok") })
    }
}
#endif
