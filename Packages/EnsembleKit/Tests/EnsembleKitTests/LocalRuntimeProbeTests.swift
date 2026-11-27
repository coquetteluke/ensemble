import Foundation
import Network
import Synchronization
import Testing
@testable import EnsembleKit

/// The probe against stubbed HTTP. The Ollama answers are captures from Ollama 0.40.17 (`Fixtures/local/ollama-*.json`);
/// the LM Studio ones follow the fields the engine decodes and LM Studio's documentation.
@Suite struct LocalRuntimeProbeTests {
    // MARK: Ollama

    @Test func readsTheCapturedOllamaAnswers() async throws {
        let stub = LocalStub(.ollama, OllamaAnswers.server())
        let answer = await stub.answer()
        guard case .running(let version, let models, let defaultContext) = answer else {
            Issue.record("not running: \(answer)")
            return
        }
        #expect(version == "0.40.17")
        #expect(defaultContext == nil)
        // The whole id is the model: the tag is never cut off.
        #expect(models.map(\.modelID) == ["qwen2.5-coder:7b", "qwen2.5-coder:3b-base", "qwen2.5-coder:7b-base"])
        #expect(models == [.coder7b, .coder3bBase, .coder7bBase])

        let coder = try #require(models.first)
        #expect(coder.ref == ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"))
        #expect(coder.id == "ollama/qwen2.5-coder:7b")
        #expect(coder.name == "qwen2.5-coder:7b")
        // More than 32 bits.
        #expect(coder.sizeBytes == 4_683_087_561)
        #expect(coder.parameterSize == "7.6B")
        #expect(coder.quantization == "Q4_K_M")
        #expect(coder.format == "gguf")
        #expect(coder.trainedContext == 32768)
        // Nothing is loaded, no model sets `num_ctx`, and no log was read: the running context is not known.
        #expect(coder.runningContext == nil)
        #expect(!coder.loaded)
        #expect(models.map(\.tools) == [.yes, .no, .no])
        #expect(models.allSatisfy { $0.vision == .no && $0.isChatModel && !$0.runsElsewhere })
    }

    @Test func asksOnlyTheRuntimesOwnPathsAndSendsNoKey() async throws {
        let stub = LocalStub(.ollama, OllamaAnswers.server())
        _ = await stub.answer()
        #expect(Set(stub.asked) == ["GET /api/tags", "GET /api/version", "GET /api/ps", "POST /api/show"])
        #expect(stub.asked.filter { $0 == "POST /api/show" }.count == 3)
        for request in stub.requests {
            #expect(request.url.host == stub.host)
            #expect(request.url.port == 11434)
            #expect(request.headers.keys.allSatisfy { $0.caseInsensitiveCompare("Authorization") != .orderedSame }, "\(request.url.path)")
            #expect(request.headers["Accept"] == "application/json")
        }
        let asked = try stub.requests.filter { $0.method == "POST" }.map { request -> [String: String] in
            try JSONDecoder().decode([String: String].self, from: try #require(request.body))
        }
        // Newer versions read `model`, older ones `name`; both carry the whole id.
        #expect(Set(asked.compactMap { $0["model"] }) == ["qwen2.5-coder:7b", "qwen2.5-coder:3b-base", "qwen2.5-coder:7b-base"])
        #expect(asked.allSatisfy { $0["model"] == $0["name"] })
    }

    @Test func theRunningContextIsTheModelsOwnThenTheLoadedCopysThenOllamasSetting() async throws {
        // What `~/.ollama/logs/server.log` starts with on the Mac the fixtures come from, shortened.
        let log = #"time=2026-11-23T20:00:49.510-05:00 level=INFO source=routes.go:2484 msg="server config" env="map[HTTP_PROXY: OLLAMA_CONTEXT_LENGTH:8192 OLLAMA_CREATE_REMOTE:false OLLAMA_HOST:http://127.0.0.1:11434]""#
        let loaded = #"{"models":[{"name":"qwen2.5-coder:3b-base","model":"qwen2.5-coder:3b-base","size":2400000000,"digest":"b71a","expires_at":"2026-11-27T03:00:00-05:00","size_vram":2400000000,"context_length":4096}]}"#
        let stub = LocalStub(.ollama, ollamaServerLog: { log }, OllamaAnswers.server(loaded: loaded) { request in
            let (status, text) = OllamaAnswers.show(request)
            // `qwen2.5-coder:7b` was made with its own context length.
            guard String(decoding: request.body ?? Data(), as: UTF8.self).contains(#""qwen2.5-coder:7b""#) else { return (status, text) }
            return (status, text.replacingOccurrences(of: #""modified_at""#, with: #""parameters": "num_ctx                        16384\nstop                           \"<|im_end|>\"", "modified_at""#))
        })
        let answer = await stub.answer()
        guard case .running(_, let models, let defaultContext) = answer else {
            Issue.record("not running: \(answer)")
            return
        }
        #expect(defaultContext == 8192)
        let byID = Dictionary(models.map { ($0.modelID, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(byID["qwen2.5-coder:7b"]?.runningContext == 16384)
        #expect(byID["qwen2.5-coder:3b-base"]?.runningContext == 4096)
        #expect(byID["qwen2.5-coder:7b-base"]?.runningContext == 8192)
        #expect(models.map(\.loaded) == [false, true, false])
        #expect(models.allSatisfy { $0.trainedContext == 32768 })
    }

    @Test func theRunningContextIsNeverMoreThanTheModelWasTrainedFor() async {
        let stub = LocalStub(.ollama, ollamaServerLog: { "OLLAMA_CONTEXT_LENGTH:262144" }, OllamaAnswers.server())
        let models = await stub.answer().models ?? []
        #expect(models.count == 3)
        #expect(models.allSatisfy { $0.runningContext == 32768 })
    }

    @Test func ollamasLogIsOnlyReadForAServerOnThisMac() async {
        let reads = Mutex(0)
        let log: @Sendable () -> String? = {
            reads.withLock { $0 += 1 }
            return "OLLAMA_CONTEXT_LENGTH:8192"
        }
        // The same Ollama on another machine of the network: this Mac's log says nothing about it.
        let remote = LocalStub(.ollama, domain: "local", ollamaServerLog: log, OllamaAnswers.server())
        guard case .running(_, let models, let defaultContext) = await remote.answer() else {
            Issue.record("the server on the network did not count as running")
            return
        }
        #expect(defaultContext == nil)
        #expect(models.allSatisfy { $0.runningContext == nil })
        #expect(reads.withLock { $0 } == 0)

        let here = LocalStub(.ollama, ollamaServerLog: log, OllamaAnswers.server())
        guard case .running(_, _, let ownContext) = await here.answer() else {
            Issue.record("the server on this Mac did not count as running")
            return
        }
        #expect(ownContext == 8192)
        #expect(reads.withLock { $0 } == 1)
    }

    @Test func anOlderOllamaSaysWhatAModelCanDoOnlyInShow() async throws {
        // Before capabilities and the context length were added to the list.
        let tags = """
        {"models":[
        {"name":"qwen2.5-coder:7b","model":"qwen2.5-coder:7b","modified_at":"2026-01-01T00:00:00Z","size":4683087561,"digest":"dae1","details":{"parent_model":"","format":"gguf","family":"qwen2","families":["qwen2"],"parameter_size":"7.6B","quantization_level":"Q4_K_M"}},
        {"name":"qwen2.5-coder:3b-base","model":"qwen2.5-coder:3b-base","modified_at":"2026-01-01T00:00:00Z","size":1929910826,"digest":"b71a","details":{"parent_model":"","format":"gguf","family":"qwen2","families":["qwen2"],"parameter_size":"3.1B","quantization_level":"Q4_K_M"}}]}
        """
        let stub = LocalStub(.ollama, OllamaAnswers.server(tags: tags))
        let models = try #require(await stub.answer().models)
        #expect(models.map(\.tools) == [.yes, .no])
        #expect(models.map(\.vision) == [.no, .no])
        #expect(models.map(\.trainedContext) == [32768, 32768])
        #expect(models.allSatisfy { $0.isChatModel })
    }

    @Test func whenShowFailsWhatAModelCanDoStaysUnknown() async throws {
        let tags = #"{"models":[{"name":"mystery:latest","model":"mystery:latest","size":1000,"digest":"abcd","details":{"format":"gguf"}}]}"#
        let stub = LocalStub(.ollama, OllamaAnswers.server(tags: tags))
        let model = try #require(await stub.answer().models?.first)
        #expect(model.tools == .unknown)
        #expect(model.vision == .unknown)
        // Unknown is not "no": the model is not hidden as an embedding model.
        #expect(model.isChatModel)
        #expect(model.trainedContext == nil)
    }

    @Test func showIsAskedOncePerModelUntilItsDigestChanges() async throws {
        let tags = Mutex(OllamaAnswers.tags())
        let stub = LocalStub(.ollama) { request in
            OllamaAnswers.server(tags: tags.withLock { $0 })(request)
        }
        func shows() -> Int { stub.asked.filter { $0 == "POST /api/show" }.count }
        let first = await stub.answer()
        #expect(shows() == 3)
        let second = await stub.answer()
        #expect(shows() == 3)
        #expect(first == second)
        #expect(stub.asked.filter { $0 == "GET /api/tags" }.count == 2)

        // `qwen2.5-coder:7b` was pulled again: only that one is asked about.
        tags.withLock { $0 = $0.replacingOccurrences(of: "dae161e27b0e90dd", with: "0000000000000000") }
        _ = await stub.answer()
        #expect(shows() == 4)
        let last = try #require(stub.requests.last { $0.method == "POST" }?.body)
        #expect(String(decoding: last, as: UTF8.self).contains("qwen2.5-coder:7b\""))
    }

    @Test func ollamasCloudModelsRunElsewhere() async throws {
        // The cloud entries are written from Ollama's documented shape, not captured: `remote_host` and `remote_model`
        // are the fields the engine's own decoder reads.
        let stub = LocalStub(.ollama, ollamaServerLog: { "OLLAMA_CONTEXT_LENGTH:8192" },
                             OllamaAnswers.server(tags: try Fixtures.text("local/ollama-tags-cloud.json"),
                                                  loaded: #"{"models":[{"name":"gpt-oss:120b-cloud","model":"gpt-oss:120b-cloud","context_length":131072}]}"#))
        let models = try #require(await stub.answer().models)
        #expect(models.map(\.modelID) == ["gpt-oss:120b-cloud", "glm-4.6:cloud", "qwen2.5-coder:7b"])
        // Marked by Ollama (`remote_host`), and by its tag alone when Ollama does not mark it.
        #expect(models.map(\.runsElsewhere) == [true, true, false])
        // Nothing of a cloud model is on this Mac: no size on disk, never loaded here, and this Mac's context setting
        // does not apply to it.
        #expect(models.map(\.sizeBytes) == [nil, nil, 4_683_087_561])
        #expect(models.map(\.loaded) == [false, false, false])
        #expect(models.map(\.runningContext) == [nil, nil, 8192])
        #expect(models[0].trainedContext == 131072)
        #expect(models[1].format == nil)
        // The probe and the picker's billing rule agree on which ones they are.
        for model in models {
            #expect(LocalModel.runsElsewhere(providerID: model.serverID, modelID: model.modelID) == model.runsElsewhere, "\(model.modelID)")
        }
    }

    @Test func oneOddFieldDoesNotLoseAModel() async throws {
        let tags = """
        {"models":[
        {"name":"odd:1","model":"odd:1","size":"big","digest":7,"details":"none","capabilities":"all"},
        {"name":"fine:2","model":"fine:2","size":2000000000,"digest":"d2","details":{"parameter_size":"2B","context_length":"long"},"capabilities":["completion","vision","tools"]},
        "not an entry", 42, {"size": 5}]}
        """
        let stub = LocalStub(.ollama, OllamaAnswers.server(tags: tags))
        let models = try #require(await stub.answer().models)
        #expect(models.map(\.modelID) == ["odd:1", "fine:2"])
        #expect(models[0].sizeBytes == nil)
        #expect(models[0].tools == .unknown)
        #expect(models[1].sizeBytes == 2_000_000_000)
        #expect(models[1].vision == .yes)
        #expect(models[1].parameterSize == "2B")
        #expect(models[1].trainedContext == nil)
    }

    // MARK: Shape

    @Test func somethingElseOnThePortIsNotTheRuntime() async {
        let answers: [(Int, String)] = [
            (404, "<html><head><title>404 Not Found</title></head><body><center><h1>404 Not Found</h1></center></body></html>"),
            (200, "<html><body>Welcome</body></html>"),
            (200, "Ollama is running"),
            (200, "[]"),
            (200, "{}"),
            (200, #"{"models":"none"}"#),
            (200, #"{"models":[{"id":"gpt-4"},{"title":"x"}]}"#),
            (200, #"{"data":[{"id":"mock-1"}]}"#),
            (403, ""),
            (500, #"{"models":[{"name":"a","model":"a"}]}"#),
            (302, #"{"models":[{"name":"a","model":"a"}]}"#),
        ]
        for (status, body) in answers {
            for runtime in [LocalRuntime.ollama, .lmStudio] {
                let stub = LocalStub(runtime) { _ in (status, body) }
                #expect(await stub.answer() == .otherProgram(nil), "\(runtime.name): \(status) \(body.prefix(40))")
            }
        }
    }

    @Test func anEmptyOllamaListCountsOnlyWithOllamasVersion() async {
        let alone = LocalStub(.ollama) { request in
            request.url.path == "/api/tags" ? (200, #"{"models":[]}"#) : OllamaAnswers.notFound
        }
        #expect(await alone.answer() == .otherProgram(nil))

        let fresh = LocalStub(.ollama) { request in
            switch request.url.path {
            case "/api/tags": (200, #"{"models":[]}"#)
            case "/api/version": (200, OllamaAnswers.version)
            default: OllamaAnswers.notFound
            }
        }
        #expect(await fresh.answer() == .running(version: "0.40.17", models: [], defaultContext: nil))
        // With nothing to ask about, nothing more is asked.
        #expect(!fresh.asked.contains("POST /api/show"))
    }

    @Test func aPublicAddressIsNeverAsked() async {
        let host = "stub-\(UUID().uuidString.lowercased()).example.com"
        StubURLProtocol.register(host: host, OllamaAnswers.server())
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let probe = LocalRuntimeProbe(configuration: configuration)
        for runtime in [LocalRuntime.ollama, .lmStudio, LocalRuntime(id: "custom", name: "Custom", defaultAddress: URL(string: "http://127.0.0.1:8080")!, listing: .openAICompatible)] {
            for root in ["http://\(host):11434", "https://\(host)", "ftp://127.0.0.1:11434", "http://8.8.8.8:11434"] {
                let server = LocalServer(runtime, root: URL(string: root)!)
                #expect(await probe.answer(from: server) == .addressNotAllowed, "\(runtime.id) \(root)")
            }
        }
        #expect(StubURLProtocol.requests(host: host).isEmpty)
    }

    // MARK: LM Studio

    @Test func readsLMStudiosCurrentList() async throws {
        let list = try Fixtures.text("local/lmstudio-v1-models.json")
        let stub = LocalStub(.lmStudio) { request in
            request.url.path == "/api/v1/models" ? (200, list) : OllamaAnswers.notFound
        }
        let answer = await stub.answer()
        guard case .running(let version, let models, let defaultContext) = answer else {
            Issue.record("not running: \(answer)")
            return
        }
        #expect(version == nil)
        #expect(defaultContext == nil)
        // The key is the id the engine uses, publisher part and all.
        #expect(models.map(\.modelID) == ["gemma-3-270m-it-qat", "google/gemma-4-12b-it", "qwen3-4b-mlx", "text-embedding-nomic-embed-text-v1.5-embedding"])
        #expect(models.map(\.serverID) == Array(repeating: "lmstudio", count: 4))
        #expect(models.map(\.name) == ["Gemma 3 270m Instruct Qat", "Gemma 4 12B Instruct", "Qwen3 4B", "Nomic Embed Text v1.5"])
        #expect(models.map(\.quantization) == ["Q4_0", "Q4_K_M", "4bit", "F16"])
        #expect(models.map(\.format) == ["gguf", "gguf", "mlx", "gguf"])
        #expect(models.map(\.parameterSize) == ["270M", "12B", "4B", nil])
        #expect(models.map(\.sizeBytes) == [241_410_208, 6_871_947_673, 2_280_000_000, 274_290_560])
        #expect(models.map(\.trainedContext) == [32768, 131_072, 40960, 2048])
        // Two copies are loaded with 4096 and 8192: the smaller is the one to count on, as the engine does.
        #expect(models.map(\.runningContext) == [4096, nil, nil, nil])
        #expect(models.map(\.loaded) == [true, false, false, false])
        #expect(models.map(\.tools) == [.no, .yes, .unknown, .unknown])
        #expect(models.map(\.vision) == [.no, .yes, .no, .unknown])
        #expect(models.map(\.isChatModel) == [true, true, true, false])
        #expect(models.map(\.family) == ["gemma3", "gemma4", "qwen3", nil])
        // The current list answered, so the older one is not asked.
        #expect(stub.asked == ["GET /api/v1/models"])
        #expect(stub.requests.allSatisfy { $0.url.port == 1234 })
    }

    @Test func fallsBackToLMStudiosOlderList() async throws {
        let list = try Fixtures.text("local/lmstudio-v0-models.json")
        let stub = LocalStub(.lmStudio) { request in
            request.url.path == "/api/v0/models" ? (200, list) : (404, #"{"error":"Unexpected endpoint or method. (GET /api/v1/models)"}"#)
        }
        let models = try #require(await stub.answer().models)
        #expect(stub.asked == ["GET /api/v1/models", "GET /api/v0/models"])
        #expect(models.map(\.modelID) == ["qwen2-vl-7b-instruct", "meta-llama-3.1-8b-instruct", "text-embedding-nomic-embed-text-v1.5"])
        #expect(models.map(\.vision) == [.yes, .no, .unknown])
        // This list names tool use only when a model has it, so the others are unknown, not "no".
        #expect(models.map(\.tools) == [.unknown, .yes, .unknown])
        #expect(models.map(\.isChatModel) == [true, true, false])
        #expect(models.map(\.loaded) == [false, true, false])
        #expect(models.map(\.runningContext) == [nil, 8192, nil])
        #expect(models.map(\.trainedContext) == [32768, 131_072, 2048])
        #expect(models.map(\.quantization) == ["4bit", "Q4_K_M", "Q4_0"])
        #expect(models.map(\.format) == ["mlx", "gguf", "gguf"])
    }

    @Test func ollamasListIsNotLMStudios() async {
        // Ollama sitting on LM Studio's port: it answers, and neither of LM Studio's lists is there.
        let onLMStudiosPort = LocalStub(.lmStudio, OllamaAnswers.server())
        #expect(await onLMStudiosPort.answer() == .otherProgram(nil))
        // The other way round, LM Studio's list at Ollama's path would have no Ollama entries.
        let list = (try? Fixtures.text("local/lmstudio-v1-models.json")) ?? ""
        let onOllamasPort = LocalStub(.ollama) { _ in (200, list) }
        #expect(await onOllamasPort.answer() == .otherProgram(nil))
    }

    // MARK: OpenAI-compatible

    @Test func readsAnOpenAICompatibleList() async throws {
        let runtime = LocalRuntime(id: "llamacpp", name: "llama.cpp server", defaultAddress: URL(string: "http://127.0.0.1:8080")!, listing: .openAICompatible)
        let stub = LocalStub(runtime) { request in
            request.url.path == "/v1/models"
                ? (200, #"{"object":"list","data":[{"id":"qwen2.5-coder:7b","object":"model","created":1795483592,"owned_by":"library"},{"id":"mlx-community/Qwen3-4B","object":"model"},{"object":"model"}]}"#)
                : OllamaAnswers.notFound
        }
        let models = try #require(await stub.answer().models)
        #expect(stub.asked == ["GET /v1/models"])
        #expect(models.map(\.ref) == [ModelRef(providerID: "llamacpp", id: "qwen2.5-coder:7b"), ModelRef(providerID: "llamacpp", id: "mlx-community/Qwen3-4B")])
        // A bare list says nothing else.
        #expect(models.allSatisfy { $0.tools == .unknown && $0.vision == .unknown && $0.sizeBytes == nil && !$0.loaded && $0.isChatModel })
    }

    // MARK: Reading text

    @Test func readsNumCtxFromAModelsParameters() {
        #expect(LocalRuntimeProbe.numCtx(inParameters: "num_ctx                        8192\nstop                           \"<|im_start|>\"") == 8192)
        #expect(LocalRuntimeProbe.numCtx(inParameters: "temperature 0.7\nnum_ctx 32768") == 32768)
        #expect(LocalRuntimeProbe.numCtx(inParameters: "stop \"num_ctx 4096\"\ntemperature 1") == nil)
        #expect(LocalRuntimeProbe.numCtx(inParameters: "num_ctx 0") == nil)
        #expect(LocalRuntimeProbe.numCtx(inParameters: "num_ctx many") == nil)
        #expect(LocalRuntimeProbe.numCtx(inParameters: "") == nil)
        #expect(LocalRuntimeProbe.numCtx(inParameters: nil) == nil)
    }

    @Test func readsOllamasContextLengthFromItsLog() throws {
        #expect(LocalRuntimeProbe.contextLength(inOllamaLog: "env=\"map[OLLAMA_CONTEXT_LENGTH:8192 OLLAMA_DEBUG:INFO]\"") == 8192)
        // A restart in the same file: the last one counts.
        #expect(LocalRuntimeProbe.contextLength(inOllamaLog: "OLLAMA_CONTEXT_LENGTH:4096 x\nOLLAMA_CONTEXT_LENGTH:16384 y") == 16384)
        // 0 means Ollama decides by itself, which says nothing.
        #expect(LocalRuntimeProbe.contextLength(inOllamaLog: "OLLAMA_CONTEXT_LENGTH:0 OLLAMA_DEBUG:INFO") == nil)
        #expect(LocalRuntimeProbe.contextLength(inOllamaLog: "OLLAMA_CONTEXT_LENGTH: OLLAMA_DEBUG:INFO") == nil)
        #expect(LocalRuntimeProbe.contextLength(inOllamaLog: "nothing here") == nil)
        #expect(LocalRuntimeProbe.contextLength(inOllamaLog: nil) == nil)

        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-ollama-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(LocalRuntimeProbe.readOllamaServerLog(home: home.path) == nil)
        let logs = home.appendingPathComponent(".ollama/logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        // Only the start is read: the settings are printed first, and the file grows by megabytes.
        let text = "msg=\"server config\" env=\"map[OLLAMA_CONTEXT_LENGTH:8192]\"\n" + String(repeating: "x", count: 200_000) + "OLLAMA_CONTEXT_LENGTH:1"
        try text.write(to: logs.appendingPathComponent("server.log"), atomically: true, encoding: .utf8)
        let read = try #require(LocalRuntimeProbe.readOllamaServerLog(home: home.path))
        #expect(read.count == 64 * 1024)
        #expect(LocalRuntimeProbe.contextLength(inOllamaLog: read) == 8192)
    }
}

#if os(macOS)
/// The probe against real sockets on this Mac's loopback: what a stub cannot show.
@Suite(.serialized) struct LocalRuntimeProbeSocketTests {
    @Test func nothingListeningIsRefused() async throws {
        // A port that was just free: open a server, note its port, close it.
        let server = try await StubHTTPServer.start()
        let port = server.port
        server.stop()
        let probe = LocalRuntimeProbe()
        for runtime in [LocalRuntime.ollama, .lmStudio] {
            var answer = LocalProbeAnswer.running(version: nil, models: [], defaultContext: nil)
            // The listener lets go of the port a moment after `stop()`.
            try await pollUntil("port \(port) to refuse connections") {
                answer = await probe.answer(from: LocalServer(runtime, root: URL(string: "http://127.0.0.1:\(port)")!))
                return answer == .refused
            }
            #expect(answer == .refused, "\(runtime.name)")
        }
    }

    @Test func aRedirectIsNotFollowed() async throws {
        let target = try await StubHTTPServer.start()
        defer { target.stop() }
        let redirecting = try await StubHTTPServer.start(status: 302, location: "http://127.0.0.1:\(target.port)/api/tags")
        defer { redirecting.stop() }
        let probe = LocalRuntimeProbe()
        for runtime in [LocalRuntime.ollama, .lmStudio] {
            let answer = await probe.answer(from: LocalServer(runtime, root: URL(string: "http://127.0.0.1:\(redirecting.port)")!))
            #expect(answer == .otherProgram(nil), "\(runtime.name)")
        }
        #expect(!redirecting.received.isEmpty)
        #expect(target.received.isEmpty, "the probe followed a redirect to \(target.received.map(\.path))")
        // Asked directly, with no key.
        #expect(redirecting.received.allSatisfy { $0.header("Authorization") == nil })
        #expect(Set(redirecting.received.map(\.path)).isSuperset(of: ["/api/tags", "/api/v1/models"]))
    }

    @Test func aServerThatNeverAnswersTimesOut() async throws {
        let silent = try await SilentServer.start()
        defer { silent.stop() }
        let probe = LocalRuntimeProbe(timeout: 0.3)
        for runtime in [LocalRuntime.ollama, .lmStudio] {
            let answer = await probe.answer(from: LocalServer(runtime, root: URL(string: "http://127.0.0.1:\(silent.port)")!))
            #expect(answer == .timedOut, "\(runtime.name)")
        }
        #expect(silent.connections > 0)
    }
}

/// Accepts connections on 127.0.0.1 and never says a word.
final class SilentServer: Sendable {
    let port: UInt16
    private let listener: NWListener
    private let held = Mutex<[NWConnection]>([])

    var connections: Int { held.withLock { $0.count } }

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    static func start() async throws -> SilentServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "silent-server")
        let box = Mutex<SilentServer?>(nil)
        listener.newConnectionHandler = { connection in
            guard let server = box.withLock({ $0 }) else { connection.cancel(); return }
            connection.start(queue: queue)
            server.held.withLock { $0.append(connection) }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Mutex(false)
            listener.stateUpdateHandler = { state in
                let first = once.withLock { done in defer { done = true }; return !done }
                switch state {
                case .ready: if first { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error): if first { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        let server = SilentServer(listener: listener, port: port)
        box.withLock { $0 = server }
        return server
    }

    func stop() {
        listener.cancel()
        for connection in held.withLock({ $0 }) { connection.cancel() }
    }
}
#endif
