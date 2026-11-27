#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// One real agent turn on Ollama's qwen2.5-coder:7b through a private OpenCode server in a temporary folder: a short
/// turn that needs one tool call, approved once. It writes down what happened (how long the model took to load, the
/// context that applied, the tool call and its output, or the exact error) and checks that the transcript tells the
/// truth either way: the tool's output when the turn worked, the plain sentence of `EngineErrorText` when OpenCode
/// failed it for a context too small for its instructions.
///
/// Runs only with `ENSEMBLE_LIVE_OLLAMA=1`, against the Ollama on this Mac at its usual address, which OpenCode finds by
/// itself. It loads the model, which takes memory and time, and sends GET requests and this one turn; it pulls,
/// creates, copies or removes nothing and changes no setting. The person running it unloads the model afterwards
/// (`ollama stop qwen2.5-coder:7b`). `ENSEMBLE_OLLAMA_PROOF_ROOT` is the folder for the server's config and data (a
/// temporary folder by default) and `ENSEMBLE_OLLAMA_PROOF_OUT` where the raw transcript and notes are written.
@Suite("Ollama proof", .serialized, .enabled(if: ProcessInfo.processInfo.environment["ENSEMBLE_LIVE_OLLAMA"] == "1"))
struct OllamaProofTests {
    static let modelID = "qwen2.5-coder:7b"
    static let ollama = URL(string: "http://127.0.0.1:11434")!

    /// GET only.
    static func get(_ path: String) async -> (status: Int, body: Data)? {
        var request = URLRequest(url: ollama.appendingPathComponent(path))
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    /// The names in `GET /api/tags`: the models Ollama has on disk.
    static func installedModels() async -> [String] {
        guard let answer = await get("api/tags"),
              let object = try? JSONSerialization.jsonObject(with: answer.body) as? [String: Any],
              let models = object["models"] as? [[String: Any]] else { return [] }
        return models.compactMap { $0["name"] as? String }
    }

    /// The model's entry in `GET /api/ps` while it is in memory, as a line: its context, size and size in video memory.
    static func loadedLine() async -> String? {
        guard let answer = await get("api/ps"),
              let object = try? JSONSerialization.jsonObject(with: answer.body) as? [String: Any],
              let models = object["models"] as? [[String: Any]],
              let entry = models.first(where: { ($0["name"] as? String) == modelID || ($0["model"] as? String) == modelID })
        else { return nil }
        func field(_ key: String) -> String { entry[key].map { "\($0)" } ?? "not reported" }
        return "context_length=\(field("context_length")) size=\(field("size")) size_vram=\(field("size_vram"))"
    }

    @MainActor
    @Test func oneAgentTurnOnQwenCoderSaysWhatHappened() async throws {
        let environment = ProcessInfo.processInfo.environment
        let fm = FileManager.default
        var lines: [String] = []
        func note(_ text: String) {
            print("ollama proof: \(text)")
            lines.append(text)
        }

        let base = URL(fileURLWithPath: WorkspaceTrust.resolvedPath(fm.temporaryDirectory.path) ?? fm.temporaryDirectory.path)
        let root = environment["ENSEMBLE_OLLAMA_PROOF_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? base.appendingPathComponent("ens-ollama-proof-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let out = environment["ENSEMBLE_OLLAMA_PROOF_OUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? root.appendingPathComponent("out", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? lines.joined(separator: "\n").write(to: out.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8) }

        // Ollama answers and has the model (GET only). Nothing is loaded yet.
        let version = await Self.get("api/version")
        note("GET /api/version: \(version.map { String(decoding: $0.body, as: UTF8.self) } ?? "no answer")")
        try #require(version?.status == 200, "Ollama does not answer at its usual address")
        let installed = await Self.installedModels()
        note("GET /api/tags lists \(installed.isEmpty ? "no models" : installed.joined(separator: ", "))")
        try #require(installed.contains(Self.modelID),
                     "\(Self.modelID) is not on disk in Ollama, and this test never pulls a model")
        let loadedBefore = await Self.loadedLine()
        note("loaded before the turn: \(loadedBefore ?? "no")")

        // The server's own config folder with an empty config: no user config, no keys. Its data and state folders
        // are under the same root (`PrivateOpenCodeServer`).
        let configHome = root.appendingPathComponent("config", isDirectory: true)
        let configFile = OpenCodeProviderConfig.globalFile(environment: ["XDG_CONFIG_HOME": configHome.path])
        try fm.createDirectory(at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let config: JSONValue = ["$schema": "https://opencode.ai/config.json"]
        try config.prettyJSONText.write(to: configFile, atomically: true, encoding: .utf8)

        let executable = try #require(EngineManager.locate(in: EngineManager.defaultSearchPaths()))
        let server = PrivateOpenCodeServer(configuration: .init(dataDirectory: root.appendingPathComponent("private"),
                                                                extraEnvironment: ["XDG_CONFIG_HOME": configHome.path]))
        server.start(executable: executable)
        defer { server.stop() }
        try await waitUntil("the private server to start", timeout: .seconds(60)) { server.client != nil }
        let client = try #require(server.client)
        note("private OpenCode: \(server.status)")
        let recorder = EventRecorder()
        let listener = Task { for await event in client.events() { await recorder.append(event) } }
        defer { listener.cancel() }

        let store = SessionStore(engine: client, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        let ref = ModelRef(providerID: "ollama", id: Self.modelID)
        try await pollUntil("the engine to list \(ref)", timeout: .seconds(60)) {
            if store.model(for: ref) == nil { await store.refreshProviders() }
            return store.model(for: ref) != nil
        }
        let info = try #require(store.model(for: ref))
        note("engine lists \(ref): context=\(info.contextLimit.map(String.init) ?? "nil") tools=\(info.supportsTools.map(String.init) ?? "nil") input=\(info.inputKinds ?? [])")
        if let raw = try? await client.send("GET", "/api/model", query: OpenCodeClient.location(project.path)) as JSONValue {
            try? raw.prettyJSONText.write(to: out.appendingPathComponent("engine-models.json"), atomically: true, encoding: .utf8)
        }

        // Watch Ollama load the model (GET /api/ps once a second) while the turn runs.
        let started = Date()
        let loadWatch = Task { () -> (seconds: Double, line: String)? in
            while !Task.isCancelled {
                if let line = await Self.loadedLine() { return (Date().timeIntervalSince(started), line) }
                try? await Task.sleep(for: .seconds(1))
            }
            return nil
        }

        // One short turn that needs one tool call.
        let session = try await client.createSession(directory: project.path, model: ref, agent: nil, permissionMode: .ask, parentID: nil)
        let mark = await recorder.mark()
        try await client.prompt(session.id, text: "Run the shell command `echo ensemble-ok` with your tool, then tell me what it printed.", files: [])
        let first = try await recorder.waitFor("a permission prompt or the end of the turn", after: mark, timeout: 900) { event in
            switch event {
            case .permissionAsked(let request): request.sessionID == session.id
            case .executionEnded(let id, _, _): id == session.id
            default: false
            }
        }
        var outcome = "none"
        var error: String?
        var asked = false
        if case .permissionAsked(let request) = first {
            asked = true
            note("asked to run \(request.kind): \(request.title) after \(String(format: "%.1f", Date().timeIntervalSince(started))) s; approved once")
            let replied = await recorder.mark()
            try await client.replyPermission(sessionID: session.id, requestID: request.id, decision: .once, message: nil)
            let ended = try await recorder.waitFor("the turn to end", after: replied, timeout: 900) { event in
                if case .executionEnded(let id, _, _) = event { return id == session.id }
                return false
            }
            if case .executionEnded(_, let result, let message) = ended { outcome = result; error = message }
        } else if case .executionEnded(_, let result, let message) = first {
            note("the turn ended without asking to run anything after \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
            outcome = result
            error = message
        }
        let total = Date().timeIntervalSince(started)
        loadWatch.cancel()
        if let load = await loadWatch.value {
            note("Ollama had the model in memory \(String(format: "%.0f", load.seconds)) s after the prompt (polled once a second): \(load.line)")
        } else if let line = await Self.loadedLine() {
            note("Ollama has the model in memory after the turn: \(line)")
        } else {
            note("Ollama never showed the model in memory")
        }

        let events = await recorder.all().dropFirst(mark)
        let tools = events.compactMap { event -> ToolCallInfo? in
            if case .toolUpdated(let id, let tool) = event, id == session.id { return tool }
            return nil
        }
        for tool in tools.filter({ $0.status == .succeeded || $0.status == .failed }) {
            note("tool \(tool.name) \(tool.status) input=\(tool.inputJSON.replacingOccurrences(of: "\n", with: " ")) output=\(tool.outputPreview?.prefix(200) ?? "nil")")
        }

        // The raw transcript as the engine keeps it, and as Ensemble shows it.
        let request = try client.makeRequest("GET", "/api/session/\(session.id)/message", query: [URLQueryItem(name: "order", value: "asc")])
        let (raw, _) = try await URLSession.shared.data(for: request)
        try raw.write(to: out.appendingPathComponent("messages.json"))
        let transcript = (try? await client.transcript(session.id)) ?? []
        var shownErrors: [String] = []
        for item in transcript {
            switch item {
            case .agentText(_, let text, _, _): note("agent said: \(text.prefix(400))")
            case .error(_, let message):
                shownErrors.append(message)
                note("transcript error: \(message)")
            case .notice(_, let text): note("transcript notice: \(text)")
            default: break
            }
        }
        note("outcome \(outcome) error=\(error ?? "nil") asked=\(asked) total \(String(format: "%.1f", total)) s")
        try? await client.deleteSession(session.id)

        // Whatever happened, the transcript says it truthfully.
        #expect(outcome == "succeeded" || outcome == "failed", "the turn ended")
        if outcome == "succeeded" {
            #expect(tools.contains { $0.status == .succeeded && ($0.outputPreview ?? "").contains("ensemble-ok") })
        } else if let error, error.localizedCaseInsensitiveContains("Compaction summary did not match") || error == EngineErrorText.contextTooSmall {
            #expect(error == EngineErrorText.contextTooSmall, "the live error is the plain sentence")
            #expect(shownErrors.allSatisfy { !$0.localizedCaseInsensitiveContains("Compaction summary did not match") })
        }
    }
}
#endif
