import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// A made-up local server answered by `StubURLProtocol`, and a probe that asks it. No socket is opened.
struct LocalStub {
    let host: String
    let server: LocalServer
    let probe: LocalRuntimeProbe

    /// - Parameters:
    ///   - domain: `localhost` makes the server count as on this Mac, `local` as on the network.
    init(_ runtime: LocalRuntime, domain: String = "localhost", port: Int? = nil, ollamaServerLog: @escaping @Sendable () -> String? = { nil },
         _ handler: @escaping StubURLProtocol.Handler) {
        host = "stub-\(UUID().uuidString.lowercased()).\(domain)"
        StubURLProtocol.register(host: host, handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        server = LocalServer(runtime, root: URL(string: "http://\(host):\(port ?? runtime.defaultAddress.port ?? 80)")!)
        probe = LocalRuntimeProbe(configuration: configuration, ollamaServerLog: ollamaServerLog)
    }

    var requests: [StubURLProtocol.Recorded] { StubURLProtocol.requests(host: host) }
    /// What was asked, as `GET /api/tags`.
    var asked: [String] { requests.map { "\($0.method) \($0.url.path)" } }

    func answer() async -> LocalProbeAnswer { await probe.answer(from: server) }
}

extension LocalProbeAnswer {
    var models: [LocalModel]? {
        if case .running(_, let models, _) = self { return models }
        return nil
    }
}

/// Answers in the shape of Ollama 0.40.17, from the captures in `Fixtures/local`.
enum OllamaAnswers {
    /// `GET /api/version` and, with nothing loaded, `GET /api/ps`, as captured.
    static let version = (try? Fixtures.text("local/ollama-version.json")) ?? ""
    static let nothingLoaded = (try? Fixtures.text("local/ollama-ps-empty.json")) ?? ""
    static let notFound = (404, #"{"error":"not found"}"#)

    static func tags() -> String { (try? Fixtures.text("local/ollama-tags.json")) ?? "" }

    /// `POST /api/show` for the three captured tags: only `qwen2.5-coder:7b` has tools.
    static func show(_ request: StubURLProtocol.Recorded) -> (Int, String) {
        let body = request.body.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        switch body["model"] {
        case "qwen2.5-coder:7b": return (200, (try? Fixtures.text("local/ollama-show-7b.json")) ?? "")
        case "qwen2.5-coder:3b-base", "qwen2.5-coder:7b-base": return (200, (try? Fixtures.text("local/ollama-show-3b-base.json")) ?? "")
        default: return (404, #"{"error":"model not found"}"#)
        }
    }

    /// A whole Ollama: the captured list, version, nothing loaded, and `show` for each tag.
    static func server(tags: String? = nil, loaded: String = nothingLoaded,
                       show: @escaping @Sendable (StubURLProtocol.Recorded) -> (Int, String) = OllamaAnswers.show) -> StubURLProtocol.Handler {
        let list = tags ?? self.tags()
        return { request in
            switch (request.method, request.url.path) {
            case ("GET", "/api/tags"): (200, list)
            case ("GET", "/api/version"): (200, version)
            case ("GET", "/api/ps"): (200, loaded)
            case ("POST", "/api/show"): show(request)
            default: notFound
            }
        }
    }
}

/// A probe with scripted answers. Each server's answers are given in order; the last one repeats.
final class FakeProbe: LocalRuntimeProbing, @unchecked Sendable {
    private struct State {
        var answers: [String: [LocalProbeAnswer]] = [:]
        var asked: [String] = []
        var held = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    init(_ answers: [String: [LocalProbeAnswer]] = [:]) {
        state.withLock { $0.answers = answers }
    }

    /// Server ids in the order they were asked.
    var asked: [String] { state.withLock { $0.asked } }
    func count(_ id: String) -> Int { asked.filter { $0 == id }.count }

    func set(_ id: String, _ answers: LocalProbeAnswer...) {
        state.withLock { $0.answers[id] = answers }
    }

    /// While held, every question waits for `release()`.
    func hold() { state.withLock { $0.held = true } }

    func release() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.held = false
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    func answer(from server: LocalServer) async -> LocalProbeAnswer {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let held = state.withLock { state -> Bool in
                state.asked.append(server.id)
                if state.held { state.waiters.append(continuation) }
                return state.held
            }
            if !held { continuation.resume() }
        }
        return state.withLock { state in
            guard var list = state.answers[server.id], !list.isEmpty else { return .refused }
            let next = list.count > 1 ? list.removeFirst() : list[0]
            state.answers[server.id] = list
            return next
        }
    }
}

/// A launcher that starts nothing: it says which files exist and writes down what it was asked to start.
final class FakeLauncher: LocalRuntimeLauncher, @unchecked Sendable {
    private struct State {
        var existing: Set<String>
        var started: [LocalRuntime.Start] = []
        var failure: LocalRuntimeStartError?
        var onStart: (@Sendable () -> Void)?
    }

    private let state: Mutex<State>

    init(existing: Set<String> = []) {
        state = Mutex(State(existing: existing))
    }

    var started: [LocalRuntime.Start] { state.withLock { $0.started } }
    func setExisting(_ paths: Set<String>) { state.withLock { $0.existing = paths } }
    func fail(with error: LocalRuntimeStartError?) { state.withLock { $0.failure = error } }
    /// Runs when something is started, for example to make a fake probe answer from then on.
    func onStart(_ action: @escaping @Sendable () -> Void) { state.withLock { $0.onStart = action } }

    func exists(_ path: String) -> Bool { state.withLock { $0.existing.contains(path) } }

    func start(_ method: LocalRuntime.Start) async throws {
        let (failure, action) = state.withLock { state -> (LocalRuntimeStartError?, (@Sendable () -> Void)?) in
            state.started.append(method)
            return (state.failure, state.onStart)
        }
        if let failure { throw failure }
        action?()
    }
}

/// A clock tests move by hand, and a `sleep` that returns at once and moves it.
final class LocalTestClock: Sendable {
    private let state = Mutex<(now: Date, slept: [Duration])>((Date(timeIntervalSince1970: 1_800_000_000), []))

    var now: Date { state.withLock { $0.now } }
    var slept: [Duration] { state.withLock { $0.slept } }
    func advance(_ seconds: TimeInterval) { state.withLock { $0.now += seconds } }

    func sleep(_ duration: Duration) async {
        state.withLock { state in
            state.slept.append(duration)
            state.now += Double(duration.components.seconds)
        }
    }
}

/// Requests that send nothing: they answer what they were told and write down what they were asked.
final class FakeRequests: LocalModelRequesting, @unchecked Sendable {
    struct Copy: Equatable {
        var serverID: String
        var from: String
        var name: String
        var context: Int
    }

    private struct State {
        var toolOutcome: LocalToolTestOutcome = .calledTheTool
        var copyFailure: String?
        var tested: [ModelRef] = []
        var copies: [Copy] = []
    }

    private let state = Mutex(State())

    var tested: [ModelRef] { state.withLock { $0.tested } }
    var copies: [Copy] { state.withLock { $0.copies } }
    func answerToolTests(with outcome: LocalToolTestOutcome) { state.withLock { $0.toolOutcome = outcome } }
    func failCopies(with reason: String?) { state.withLock { $0.copyFailure = reason } }

    func testToolCalling(server: LocalServer, modelID: String) async -> LocalToolTestOutcome {
        state.withLock { state in
            state.tested.append(ModelRef(providerID: server.id, id: modelID))
            return state.toolOutcome
        }
    }

    func createOllamaCopy(server: LocalServer, from modelID: String, name: String, context: Int) async -> String? {
        state.withLock { state in
            state.copies.append(Copy(serverID: server.id, from: modelID, name: name, context: context))
            return state.copyFailure
        }
    }
}

extension LocalModelsCenter {
    /// A center that asks `probe`, starts through `launcher`, sends through `requests`, and lives on `clock`. It keeps
    /// added servers in `serverStore` (in memory unless a file is given) and writes OpenCode's config only to
    /// `providerConfig`, a temporary file.
    @MainActor
    static func forTests(servers: [LocalServer] = LocalServer.defaults, lookFor: [[LocalServer]] = [], probe: any LocalRuntimeProbing,
                         launcher: FakeLauncher = FakeLauncher(), requests: FakeRequests = FakeRequests(),
                         serverStore: LocalServerStore = LocalServerStore(), providerConfig: OpenCodeProviderConfig? = nil,
                         clock: LocalTestClock = LocalTestClock()) -> LocalModelsCenter {
        LocalModelsCenter(servers: servers, lookFor: lookFor, probe: probe, launcher: launcher, requests: requests, serverStore: serverStore,
                          providerConfig: providerConfig, now: { clock.now }, sleep: { await clock.sleep($0) })
    }
}

extension LocalModel {
    /// The three tags on the Mac the fixtures were captured from, as the probe reads them.
    static let coder7b = LocalModel(serverID: "ollama", modelID: "qwen2.5-coder:7b", family: "qwen2", parameterSize: "7.6B",
                                    quantization: "Q4_K_M", format: "gguf", sizeBytes: 4_683_087_561, trainedContext: 32768,
                                    tools: .yes, vision: .no)
    static let coder3bBase = LocalModel(serverID: "ollama", modelID: "qwen2.5-coder:3b-base", family: "qwen2", parameterSize: "3.1B",
                                        quantization: "Q4_K_M", format: "gguf", sizeBytes: 1_929_910_826, trainedContext: 32768,
                                        tools: .no, vision: .no)
    static let coder7bBase = LocalModel(serverID: "ollama", modelID: "qwen2.5-coder:7b-base", family: "qwen2", parameterSize: "7.6B",
                                        quantization: "Q4_K_M", format: "gguf", sizeBytes: 4_683_085_825, trainedContext: 32768,
                                        tools: .no, vision: .no)
}
