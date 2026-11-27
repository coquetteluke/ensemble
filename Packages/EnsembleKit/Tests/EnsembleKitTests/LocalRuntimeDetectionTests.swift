import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// Answers in the shapes other runtimes document. None of these programs runs on the Mac the tests were written on,
/// so each body below follows the program's own API documentation, not a capture.
enum OtherRuntimeAnswers {
    /// llama.cpp's `llama-server`: `GET /v1/models` with `owned_by: "llamacpp"` and a `meta`, `GET /props`.
    static let llamaCppModels = #"{"object":"list","data":[{"id":"../models/Llama-3.1-8B-Instruct-Q4_K_M.gguf","object":"model","created":1735000000,"owned_by":"llamacpp","meta":{"vocab_type":2,"n_vocab":128256,"n_ctx_train":131072,"n_embd":4096,"n_params":8030261312,"size":4912898304}}]}"#
    static let llamaCppProps = #"{"default_generation_settings":{"n_ctx":4096,"n_predict":-1,"temperature":0.8},"total_slots":1,"model_path":"../models/Llama-3.1-8B-Instruct-Q4_K_M.gguf","chat_template":"{{ messages }}","modalities":{"vision":false},"build_info":"b6100-1f2e3d4"}"#
    /// MLX's `mlx_lm.server` and LocalAI: the bare list, ids only.
    static let bareModels = #"{"object":"list","data":[{"id":"mlx-community/Qwen2.5-7B-Instruct-4bit","object":"model","created":1735000000}]}"#
    /// KoboldCpp.
    static let koboldVersion = #"{"result":"KoboldCpp","version":"1.79.1","protected":false,"txt2img":false,"vision":false,"transcribe":false}"#
    static let koboldContext = #"{"value":8192}"#
    static let koboldModels = #"{"object":"list","data":[{"id":"koboldcpp/Llama-3.1-8B-Instruct-Q4_K_M","object":"model","created":1,"owned_by":"koboldcpp","permission":[],"root":"koboldcpp"}]}"#
    /// vLLM.
    static let vllmModels = #"{"object":"list","data":[{"id":"Qwen/Qwen2.5-7B-Instruct","object":"model","created":1735000000,"owned_by":"vllm","root":"Qwen/Qwen2.5-7B-Instruct","parent":null,"max_model_len":32768,"permission":[]}]}"#
    static let vllmVersion = #"{"version":"0.6.4"}"#
    /// text-generation-webui started with `--api`.
    static let textGenInfo = #"{"model_name":"Qwen2.5-7B-Instruct-Q4_K_M.gguf","lora_names":[]}"#
    static let textGenModels = #"{"object":"list","data":[{"id":"Qwen2.5-7B-Instruct-Q4_K_M.gguf","object":"model","created":0,"owned_by":"user"}]}"#
    /// GPT4All's server.
    static let gpt4AllModels = #"{"object":"list","data":[{"id":"Llama 3 8B Instruct","object":"model","created":0,"owned_by":"humanity","root":"Llama 3 8B Instruct","parent":null,"permissions":[]}]}"#
    /// Jan with an API key set in its settings.
    static let janWantsKey = (401, #"{"message":"Unauthorized"}"#)
    /// What nginx answers for a path it does not have, and AirPlay on port 5000.
    static let nginxNotFound = (404, "<html>\r\n<head><title>404 Not Found</title></head>\r\n<body>\r\n<center><h1>404 Not Found</h1></center>\r\n<hr><center>nginx/1.27.3</center>\r\n</body>\r\n</html>\r\n")
    static let airPlayForbidden = (403, "")

    /// A llama.cpp server.
    static func llamaCpp(_ request: StubURLProtocol.Recorded) -> (Int, String) {
        switch request.url.path {
        case "/v1/models": (200, llamaCppModels)
        case "/props": (200, llamaCppProps)
        default: (404, #"{"error":{"code":404,"message":"File Not Found","type":"not_found_error"}}"#)
        }
    }

    static func kobold(_ request: StubURLProtocol.Recorded) -> (Int, String) {
        switch request.url.path {
        case "/api/extra/version": (200, koboldVersion)
        case "/api/extra/true_max_context_length": (200, koboldContext)
        case "/v1/models": (200, koboldModels)
        default: (404, #"{"detail":"Not Found"}"#)
        }
    }

    static func vllm(_ request: StubURLProtocol.Recorded) -> (Int, String) {
        switch request.url.path {
        case "/v1/models": (200, vllmModels)
        case "/version": (200, vllmVersion)
        default: (404, #"{"detail":"Not Found"}"#)
        }
    }

    static func textGen(_ request: StubURLProtocol.Recorded) -> (Int, String) {
        switch request.url.path {
        case "/v1/internal/model/info": (200, textGenInfo)
        case "/v1/models": (200, textGenModels)
        default: (404, #"{"detail":"Not Found"}"#)
        }
    }

    /// Only the bare list, as MLX and LocalAI have it.
    static func bare(_ request: StubURLProtocol.Recorded) -> (Int, String) {
        request.url.path == "/v1/models" ? (200, bareModels) : (404, #"{"detail":"Not Found"}"#)
    }
}

/// One made-up host answered by `StubURLProtocol`, and a probe that asks it. Several servers can share it, as
/// runtimes share a port.
struct StubbedHost {
    let host: String
    let probe: LocalRuntimeProbe

    init(domain: String = "localhost", _ handler: @escaping StubURLProtocol.Handler) {
        host = "stub-\(UUID().uuidString.lowercased()).\(domain)"
        StubURLProtocol.register(host: host, handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        probe = LocalRuntimeProbe(configuration: configuration)
    }

    func root(_ port: Int) -> URL { URL(string: "http://\(host):\(port)")! }
    func server(_ runtime: LocalRuntime, port: Int? = nil) -> LocalServer {
        LocalServer(runtime, root: root(port ?? runtime.defaultAddress.port ?? 80))
    }
    var asked: [String] { StubURLProtocol.requests(host: host).map { "\($0.method) \($0.url.path)" } }
}

/// Fails every request to a registered host with one `URLError`, before anything is sent: how macOS refuses an
/// unencrypted request App Transport Security does not allow.
final class FailingURLProtocol: URLProtocol, @unchecked Sendable {
    static let failures = Mutex<[String: URLError.Code]>([:])

    static func register(host: String, _ code: URLError.Code) {
        failures.withLock { $0[host] = code }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return failures.withLock { $0[host] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let code = Self.failures.withLock { $0[request.url?.host ?? ""] } ?? .unknown
        client?.urlProtocol(self, didFailWithError: URLError(code))
    }

    override func stopLoading() {}
}

@Suite struct LocalRuntimeDetectionTests {
    // MARK: Each runtime's own shape

    @Test func readsALlamaCppServer() async throws {
        let stub = StubbedHost(OtherRuntimeAnswers.llamaCpp)
        let answer = await stub.probe.answer(from: stub.server(.llamaCpp))
        guard case .running(let version, let models, _) = answer else {
            Issue.record("not running: \(answer)")
            return
        }
        #expect(version == "b6100-1f2e3d4")
        let model = try #require(models.first)
        #expect(models.count == 1)
        // The id stays as the server names it: it is what the engine sends back.
        #expect(model.modelID == "../models/Llama-3.1-8B-Instruct-Q4_K_M.gguf")
        #expect(model.name == "Llama-3.1-8B-Instruct-Q4_K_M")
        #expect(model.parameterSize == "8.0B")
        #expect(model.sizeBytes == 4_912_898_304)
        #expect(model.format == "gguf")
        #expect(model.trainedContext == 131_072)
        // What the server was started with, from /props.
        #expect(model.runningContext == 4096)
        #expect(model.loaded)
        // Tool calling depends on how it was started (--jinja), which it does not say.
        #expect(model.tools == .unknown)
        #expect(model.vision == .no)
        #expect(Set(stub.asked) == ["GET /v1/models", "GET /props"])
    }

    @Test func aLlamaCppListWithoutPropsStillCountsByItsOwnFields() async throws {
        let stub = StubbedHost { request in
            request.url.path == "/v1/models" ? (200, OtherRuntimeAnswers.llamaCppModels) : (404, "{}")
        }
        let models = try #require(await stub.probe.answer(from: stub.server(.llamaCpp)).models)
        #expect(models.map(\.trainedContext) == [131_072])
        // Without /props the context it runs with is not known, and nothing says it is loaded.
        #expect(models.map(\.runningContext) == [nil])
        #expect(models.map(\.loaded) == [false])
    }

    @Test func aBareListIsNotTakenForLlamaCpp() async {
        let stub = StubbedHost(OtherRuntimeAnswers.bare)
        let answer = await stub.probe.answer(from: stub.server(.llamaCpp))
        guard case .otherProgram = answer else {
            Issue.record("a bare list was taken for llama.cpp: \(answer)")
            return
        }
        // The same list is all the generic runtime on that port needs.
        let models = await stub.probe.answer(from: stub.server(.openAICompatible8080)).models
        #expect(models?.map(\.modelID) == ["mlx-community/Qwen2.5-7B-Instruct-4bit"])
        #expect(models?.map(\.tools) == [.unknown])
        #expect(models?.allSatisfy { $0.serverID == "port8080" && $0.trainedContext == nil && $0.sizeBytes == nil } == true)
    }

    @Test func readsKoboldCpp() async throws {
        let stub = StubbedHost(OtherRuntimeAnswers.kobold)
        let answer = await stub.probe.answer(from: stub.server(.koboldCpp))
        guard case .running(let version, let models, _) = answer else {
            Issue.record("not running: \(answer)")
            return
        }
        #expect(version == "1.79.1")
        #expect(models.map(\.modelID) == ["koboldcpp/Llama-3.1-8B-Instruct-Q4_K_M"])
        #expect(models.map(\.name) == ["Llama-3.1-8B-Instruct-Q4_K_M"])
        #expect(models.map(\.runningContext) == [8192])
        #expect(models.map(\.loaded) == [true])
    }

    @Test func aListWithoutKoboldsVersionIsNotKoboldCpp() async {
        let stub = StubbedHost(OtherRuntimeAnswers.llamaCpp)
        guard case .otherProgram = await stub.probe.answer(from: stub.server(.koboldCpp)) else {
            Issue.record("llama.cpp was taken for KoboldCpp")
            return
        }
    }

    @Test func readsVLLM() async throws {
        let stub = StubbedHost(OtherRuntimeAnswers.vllm)
        let answer = await stub.probe.answer(from: stub.server(.vllm))
        guard case .running(let version, let models, _) = answer else {
            Issue.record("not running: \(answer)")
            return
        }
        #expect(version == "0.6.4")
        #expect(models.map(\.modelID) == ["Qwen/Qwen2.5-7B-Instruct"])
        #expect(models.map(\.trainedContext) == [32768])
        #expect(models.map(\.runningContext) == [32768])
        // Only lists every one of whose entries is vLLM's count.
        let other = StubbedHost(OtherRuntimeAnswers.bare)
        guard case .otherProgram = await other.probe.answer(from: other.server(.vllm)) else {
            Issue.record("a bare list was taken for vLLM")
            return
        }
    }

    @Test func readsTextGenerationWebUI() async throws {
        let stub = StubbedHost(OtherRuntimeAnswers.textGen)
        let models = try #require(await stub.probe.answer(from: stub.server(.textGenWebUI)).models)
        #expect(models.map(\.modelID) == ["Qwen2.5-7B-Instruct-Q4_K_M.gguf"])
        #expect(models.map(\.loaded) == [true])
        // A loaded model the list leaves out is still named.
        let onlyInfo = StubbedHost { request in
            switch request.url.path {
            case "/v1/internal/model/info": (200, OtherRuntimeAnswers.textGenInfo)
            case "/v1/models": (200, #"{"object":"list","data":[]}"#)
            default: (404, "{}")
            }
        }
        #expect(await onlyInfo.probe.answer(from: onlyInfo.server(.textGenWebUI)).models?.map(\.modelID) == ["Qwen2.5-7B-Instruct-Q4_K_M.gguf"])
    }

    @Test func gpt4AllModelsCannotCallTools() async throws {
        let stub = StubbedHost { request in
            request.url.path == "/v1/models" ? (200, OtherRuntimeAnswers.gpt4AllModels) : (404, "{}")
        }
        let models = try #require(await stub.probe.answer(from: stub.server(.gpt4All)).models)
        #expect(models.map(\.modelID) == ["Llama 3 8B Instruct"])
        #expect(models.map(\.tools) == [.no])
    }

    @Test func aServerThatWantsAKeySaysSo() async {
        let stub = StubbedHost { _ in OtherRuntimeAnswers.janWantsKey }
        #expect(await stub.probe.answer(from: stub.server(.jan)) == .needsKey)
        // A 403 with a JSON body about a key is the same; AirPlay's empty 403 on port 5000 is not.
        let forbidden = StubbedHost { _ in (403, #"{"error":"Invalid API key"}"#) }
        #expect(await forbidden.probe.answer(from: forbidden.server(.jan)) == .needsKey)
        let airPlay = StubbedHost { _ in OtherRuntimeAnswers.airPlayForbidden }
        guard case .otherProgram = await airPlay.probe.answer(from: airPlay.server(.textGenWebUI)) else {
            Issue.record("AirPlay was taken for a server that wants a key")
            return
        }
    }

    @Test func aWebServerOnTheSamePortIsNoRuntime() async {
        let stub = StubbedHost { _ in OtherRuntimeAnswers.nginxNotFound }
        for runtime in [LocalRuntime.llamaCpp, .openAICompatible8080, .koboldCpp, .vllm, .textGenWebUI, .jan, .gpt4All] {
            let answer = await stub.probe.answer(from: stub.server(runtime))
            guard case .otherProgram = answer else {
                Issue.record("\(runtime.name) was found behind a web server's 404: \(answer)")
                continue
            }
        }
        // A 200 that is a web page is not a list either.
        let page = StubbedHost { _ in (200, "<!doctype html><title>Welcome to nginx!</title>") }
        guard case .otherProgram = await page.probe.answer(from: page.server(.openAICompatible8080)) else {
            Issue.record("a web page was taken for a model list")
            return
        }
    }

    @Test func aRequestMacOSRefusesToSendHasItsOwnAnswer() async {
        let host = "blocked-\(UUID().uuidString.lowercased()).ts.net"
        FailingURLProtocol.register(host: host, .appTransportSecurityRequiresSecureConnection)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FailingURLProtocol.self]
        let probe = LocalRuntimeProbe(configuration: configuration)
        let root = URL(string: "http://\(host):8080")!
        for runtime in [LocalRuntime.llamaCpp, .ollama, .lmStudio, .koboldCpp, .custom] {
            #expect(await probe.answer(from: LocalServer(runtime, root: root)) == .blockedByTransportSecurity, "\(runtime.name)")
        }
        let identified = await probe.identify(root: root, id: "ensemble-studio")
        #expect(identified.answer == .blockedByTransportSecurity)
    }

    @Test func aConnectionThatEndsBeforeTheAnswerIsLikeASlowOne() async {
        // A server that is stopping drops the connection it kept open: that does not prove it is gone, nor that
        // another program holds the port.
        let host = "dropped-\(UUID().uuidString.lowercased()).localhost"
        FailingURLProtocol.register(host: host, .networkConnectionLost)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FailingURLProtocol.self]
        let probe = LocalRuntimeProbe(configuration: configuration)
        #expect(await probe.answer(from: LocalServer(.ollama, root: URL(string: "http://\(host):11434")!)) == .timedOut)
    }

    // MARK: A typed address

    @Test func aTypedAddressIsWhatAnswersInItsOwnShape() async {
        let cases: [(String, StubURLProtocol.Handler, String)] = [
            ("llama.cpp", OtherRuntimeAnswers.llamaCpp, "llamacpp"),
            ("Ollama", OllamaAnswers.server(), "ollama"),
            ("KoboldCpp", OtherRuntimeAnswers.kobold, "koboldcpp"),
            ("vLLM", OtherRuntimeAnswers.vllm, "vllm"),
            ("text-generation-webui", OtherRuntimeAnswers.textGen, "textgen"),
            ("a bare list", OtherRuntimeAnswers.bare, "custom"),
        ]
        for (label, handler, runtimeID) in cases {
            let stub = StubbedHost(domain: "local", handler)
            let (runtime, answer) = await stub.probe.identify(root: stub.root(9000), id: "ensemble-box")
            #expect(runtime.id == runtimeID, "\(label)")
            let models = answer.models ?? []
            #expect(!models.isEmpty, "\(label): \(answer)")
            // The models carry the id the server is added under.
            #expect(models.allSatisfy { $0.serverID == "ensemble-box" }, "\(label)")
        }
    }

    @Test func aTypedAddressThatWantsAKeyOrIsNotAServerSaysSo() async {
        let key = StubbedHost(domain: "local") { _ in OtherRuntimeAnswers.janWantsKey }
        #expect(await key.probe.identify(root: key.root(1337), id: "ensemble-jan").answer == .needsKey)
        let web = StubbedHost(domain: "local") { _ in OtherRuntimeAnswers.nginxNotFound }
        guard case .otherProgram = await web.probe.identify(root: web.root(8080), id: "ensemble-web").answer else {
            Issue.record("a web server was identified as a model server")
            return
        }
        let publicRoot = URL(string: "http://example.com:8080")!
        #expect(await web.probe.identify(root: publicRoot, id: "ensemble-public").answer == .addressNotAllowed)
    }

    // MARK: LM Studio as it really answers

    /// LM Studio 2026-11-27, captured with only its bundled embedding model (`Fixtures/local/lmstudio-captured-*`).
    enum CapturedLMStudio {
        static let current = (try? Fixtures.text("local/lmstudio-captured-v1-models.json")) ?? ""
        static let older = (try? Fixtures.text("local/lmstudio-captured-v0-models.json")) ?? ""
        static let openAI = (try? Fixtures.text("local/lmstudio-captured-openai-models.json")) ?? ""
        /// What it answers for any path it does not have: 200 and an error object.
        static let unknown = (try? Fixtures.text("local/lmstudio-captured-unknown-endpoint.json")) ?? ""

        static func server(withCurrentList: Bool = true) -> StubURLProtocol.Handler {
            { request in
                switch request.url.path {
                case "/api/v1/models" where withCurrentList: (200, current)
                case "/api/v0/models": (200, older)
                case "/v1/models": (200, openAI)
                default: (200, unknown.replacingOccurrences(of: "/api/tags", with: request.url.path))
                }
            }
        }
    }

    @Test func readsLMStudiosCapturedAnswers() async throws {
        #expect(CapturedLMStudio.current.contains("\"key\": \"text-embedding-nomic-embed-text-v1.5\""))
        let stub = StubbedHost(CapturedLMStudio.server())
        let models = try #require(await stub.probe.answer(from: stub.server(.lmStudio)).models)
        let embedding = try #require(models.first)
        #expect(models.count == 1)
        #expect(embedding.modelID == "text-embedding-nomic-embed-text-v1.5")
        #expect(embedding.name == "Nomic Embed Text v1.5")
        #expect(embedding.sizeBytes == 84_106_624)
        #expect(embedding.quantization == "Q4_K_M")
        #expect(embedding.format == "gguf")
        #expect(embedding.trainedContext == 2048)
        #expect(embedding.parameterSize == nil)
        #expect(!embedding.loaded && embedding.runningContext == nil)
        // Not a chat model, so sessions cannot use it; the list says nothing about its tools or pictures.
        #expect(!embedding.isChatModel)
        #expect(embedding.tools == .unknown && embedding.vision == .unknown)
        // Only the current list was needed.
        #expect(stub.asked == ["GET /api/v1/models"])

        // The older list, on a version without the current one, says the same of it.
        let older = StubbedHost(CapturedLMStudio.server(withCurrentList: false))
        let fromOlder = try #require(await older.probe.answer(from: older.server(.lmStudio)).models)
        #expect(fromOlder.map(\.modelID) == ["text-embedding-nomic-embed-text-v1.5"])
        #expect(fromOlder.map(\.isChatModel) == [false])
        #expect(fromOlder.map(\.trainedContext) == [2048])
    }

    @Test func lmStudiosAnswerToPathsItDoesNotHaveFoolsNoOtherRuntime() async {
        // LM Studio answers every path it does not have with 200 and an error object, so only the shape tells.
        let stub = StubbedHost(CapturedLMStudio.server(withCurrentList: false))
        for runtime in [LocalRuntime.ollama, .llamaCpp, .koboldCpp, .vllm, .textGenWebUI] {
            let answer = await stub.probe.answer(from: stub.server(runtime, port: 1234))
            guard case .otherProgram(nil) = answer else {
                Issue.record("\(runtime.name) was found on LM Studio's port: \(answer)")
                continue
            }
        }
        // Typed in by hand, it is LM Studio.
        let typed = StubbedHost(domain: "local", CapturedLMStudio.server())
        let (runtime, answer) = await typed.probe.identify(root: typed.root(1234), id: "ensemble-studio")
        #expect(runtime == .lmStudio)
        #expect(answer.models?.map(\.serverID) == ["ensemble-studio"])
    }

    // MARK: Where they are looked for

    @Test func otherRuntimesAreLookedForOnTheirOwnAddressesWithTheGenericOneLast() {
        let groups = LocalServer.detectionGroups
        let byPort = groups.map { group in (group[0].port, group.map(\.runtime.id)) }
        #expect(byPort.map(\.0) == [8000, 8080, 1337, 5001, 5000, 4891])
        #expect(byPort.first { $0.0 == 8080 }?.1 == ["llamacpp", "port8080"])
        // The engine finds vLLM by itself, so it keeps the engine's id; every other one gets Ensemble's prefix.
        #expect(groups.flatMap { $0 }.map(\.id) == ["vllm", "ensemble-llamacpp", "ensemble-port8080", "ensemble-jan", "ensemble-koboldcpp",
                                                    "ensemble-textgen", "ensemble-gpt4all"])
        #expect(groups.flatMap { $0 }.allSatisfy { $0.origin == .detected && $0.isOnThisMac })
        // Ollama and LM Studio are not among them: they are always shown.
        #expect(!groups.flatMap { $0 }.contains { ["ollama", "lmstudio"].contains($0.runtime.id) })
    }

    @Test func theEngineFindsOnlyItsOwnRuntimesAtTheirOwnAddresses() {
        #expect(LocalServer(.ollama).isFoundByEngine)
        #expect(LocalServer(.lmStudio).isFoundByEngine)
        #expect(LocalServer.detected(.vllm).isFoundByEngine)
        #expect(!LocalServer.detected(.llamaCpp).isFoundByEngine)
        #expect(!LocalServer(.ollama, root: URL(string: "http://192.168.1.20:11434")!).isFoundByEngine)
        // Every spelling of this Mac's loopback is the same address.
        #expect(LocalServer.sameAddress(URL(string: "http://localhost:1234")!, URL(string: "http://127.0.0.1:1234")!))
        #expect(LocalServer.sameAddress(URL(string: "http://[::1]:1234")!, URL(string: "http://127.0.0.1:1234")!))
        #expect(!LocalServer.sameAddress(URL(string: "http://127.0.0.1:1235")!, URL(string: "http://127.0.0.1:1234")!))
        #expect(!LocalServer.sameAddress(URL(string: "http://studio.local:1234")!, URL(string: "http://127.0.0.1:1234")!))
        #expect(LocalServer.detected(.llamaCpp).openAIBaseURL == "http://127.0.0.1:8080/v1")
    }

    @Test func providerIDsEnsembleWritesAreRecognisable() {
        #expect(LocalRuntime.isRegisteredByEnsemble(providerID: "ensemble-llamacpp"))
        #expect(LocalRuntime.isRegisteredByEnsemble(providerID: "ensemble-studio-mac-2"))
        for id in ["ensemble-", "ensemble", "ollama", "lmstudio", "mock", "my-ensemble-x", "Ensemble-x"] {
            #expect(!LocalRuntime.isRegisteredByEnsemble(providerID: id), "\(id)")
        }
    }
}
