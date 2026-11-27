#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// "Test tool calling" and Ollama's copy with a larger context, against the mock model over real HTTP (and stubs for
/// the answers the mock does not give). Nothing here touches a real runtime.
@Suite(.serialized) struct LocalModelRequestsTests {
    /// The mock calls the test tool when asked for it, as a model that can call tools does.
    static let callsTheTool = #"{"default": {"text": "It is sunny."}, "rules": [{"match": ["get_weather"], "tool": {"name": "get_weather", "arguments": {"city": "Paris"}}}]}"#

    private func mockServer(_ mock: MockRuntime, runtime: LocalRuntime = .custom) -> LocalServer {
        LocalServer(runtime, root: mock.root, id: "ensemble-mock", origin: .added)
    }

    // MARK: Tool calling

    @Test func aModelThatCallsTheTestToolCanCallTools() async throws {
        let mock = try await MockRuntime.start(flavor: "openai", script: Self.callsTheTool)
        defer { mock.stop() }
        let outcome = await LocalModelRequests(timeout: 30).testToolCalling(server: mockServer(mock), modelID: "mock-1")
        #expect(outcome == .calledTheTool)
        #expect(outcome.capability == .yes)

        // One small request, straight to the server, with the one test tool and room for a short answer.
        let bodies = mock.bodies("/v1/chat/completions")
        #expect(bodies.count == 1)
        let body = try #require(bodies.first)
        #expect(body["model"]?.stringValue == "mock-1")
        #expect(body["stream"] == .bool(false))
        #expect(body["max_tokens"]?.doubleValue == 256)
        let tools = try #require(body["tools"]?.arrayValue)
        #expect(tools.count == 1)
        #expect(tools.first?["function"]?["name"]?.stringValue == "get_weather")
        #expect(body["messages"]?.arrayValue?.count == 1)
    }

    @Test func aModelThatAnswersInTextCannot() async throws {
        let mock = try await MockRuntime.start(flavor: "openai")
        defer { mock.stop() }
        let outcome = await LocalModelRequests(timeout: 30).testToolCalling(server: mockServer(mock), modelID: "mock-1")
        #expect(outcome == .answeredWithoutTheTool)
        #expect(outcome.capability == .no)
    }

    @Test func aModelThatCallsAToolItWasNotGivenCannot() async throws {
        let script = #"{"rules": [{"match": ["get_weather"], "tool": {"name": "weather_lookup", "arguments": {}}}]}"#
        let mock = try await MockRuntime.start(flavor: "openai", script: script)
        defer { mock.stop() }
        let outcome = await LocalModelRequests(timeout: 30).testToolCalling(server: mockServer(mock), modelID: "mock-1")
        #expect(outcome == .calledAnotherTool("weather_lookup"))
        #expect(outcome.capability == .no)
    }

    @Test func aServerThatRefusesToolsCannot() async throws {
        // llama.cpp started without --jinja answers like this.
        let script = #"{"rules": [{"match": ["get_weather"], "status": 500, "error": "tools param requires --jinja flag"}]}"#
        let mock = try await MockRuntime.start(flavor: "openai", script: script)
        defer { mock.stop() }
        let outcome = await LocalModelRequests(timeout: 30).testToolCalling(server: mockServer(mock), modelID: "mock-1")
        #expect(outcome == .toolsRefused("tools param requires --jinja flag"))
        #expect(outcome.capability == .no)
        #expect(outcome.sentence == "The server refused a request with tools: tools param requires --jinja flag")
    }

    @Test func aTestThatCannotTellSavesNothing() async throws {
        // Another failure of the server says nothing about tools.
        let script = #"{"rules": [{"match": ["get_weather"], "status": 503, "error": "model is loading"}]}"#
        let mock = try await MockRuntime.start(flavor: "openai", script: script)
        let server = mockServer(mock)
        let requests = LocalModelRequests(timeout: 30)
        let busy = await requests.testToolCalling(server: server, modelID: "mock-1")
        #expect(busy == .failed("status 503, model is loading"))
        #expect(busy.capability == nil)
        // A server that has gone away, asked on a new connection.
        mock.stop()
        let gone = await LocalModelRequests(timeout: 30).testToolCalling(server: server, modelID: "mock-1")
        #expect(gone.capability == nil)
        guard case .failed(let reason) = gone else {
            Issue.record("a stopped server gave \(gone)")
            return
        }
        #expect(reason.hasPrefix("nothing answers at 127.0.0.1"))
        // An address that is not local is never asked.
        let outside = LocalServer(.custom, root: URL(string: "http://example.com:8080")!, id: "ensemble-x", origin: .added)
        #expect(await requests.testToolCalling(server: outside, modelID: "m").capability == nil)
    }

    @Test func readsAnswersTheMockDoesNotGive() {
        func outcome(_ status: Int, _ body: String) -> LocalToolTestOutcome {
            LocalModelRequests.toolOutcome(.success((status, Data(body.utf8))))
        }
        #expect(outcome(401, #"{"message":"Unauthorized"}"#) == .failed("the server asks for a key, which Ensemble cannot send yet."))
        #expect(outcome(400, #"{"error":{"message":"registry.ollama.ai/library/gemma:2b does not support tools"}}"#)
            == .toolsRefused("registry.ollama.ai/library/gemma:2b does not support tools"))
        #expect(outcome(200, #"{"choices":[{"message":{"role":"assistant","content":"Sunny","tool_calls":[]}}]}"#) == .answeredWithoutTheTool)
        #expect(outcome(200, "<html>") == .failed("the server answered with status 200."))
        #expect(LocalModelRequests.toolOutcome(.failure(.init("no answer in time."))) == .failed("no answer in time."))
    }

    @Test func anAnswerCutOffBeforeItEndsSaysNothingAboutTools() {
        func outcome(_ body: String) -> LocalToolTestOutcome {
            LocalModelRequests.toolOutcome(.success((200, Data(body.utf8))))
        }
        // A model that thinks first and is still thinking at the token limit: not a "no", which would grey it out.
        let thinking = outcome(#"{"choices":[{"index":0,"message":{"role":"assistant","content":"<think>The user wants the weather in Paris. I should"},"finish_reason":"length"}]}"#)
        #expect(thinking.capability == nil)
        #expect(thinking == .failed("the answer was cut off before the model called a tool or finished, so this test cannot tell."))
        // Cut off after the call is still a call; a finished text answer is still a "no".
        #expect(outcome(#"{"choices":[{"message":{"tool_calls":[{"type":"function","function":{"name":"get_weather","arguments":"{\"ci"}}]},"finish_reason":"length"}]}"#) == .calledTheTool)
        #expect(outcome(#"{"choices":[{"message":{"role":"assistant","content":"It is sunny."},"finish_reason":"stop"}]}"#) == .answeredWithoutTheTool)
    }

    // MARK: Ollama's copy with a larger context

    @Test func ollamaMakesACopyFromTheSameWeightsAndTheProbeSeesIt() async throws {
        let mock = try await MockRuntime.start(flavor: "ollama")
        defer { mock.stop() }
        let server = LocalServer(.ollama, root: mock.root)
        let failure = await LocalModelRequests(timeout: 30).createOllamaCopy(server: server, from: "qwen2.5-coder:7b",
                                                                            name: "qwen2.5-coder:7b-32k", context: 32768)
        #expect(failure == nil)
        // The request Ollama documents for a copy: the new name, the model it is made from, its own num_ctx. No
        // file and no download.
        let body = try #require(mock.bodies("/api/create").first)
        #expect(body == ["model": "qwen2.5-coder:7b-32k", "from": "qwen2.5-coder:7b", "parameters": ["num_ctx": 32768], "stream": false])

        let models = try #require(await LocalRuntimeProbe(timeout: 10).answer(from: server).models)
        let copy = try #require(models.first { $0.modelID == "qwen2.5-coder:7b-32k" })
        #expect(copy.runningContext == 32768)
        #expect(copy.tools == .yes)
        #expect(copy.sizeBytes == LocalModel.coder7b.sizeBytes)
    }

    @Test func aCopyOllamaRefusesSaysWhy() async throws {
        let mock = try await MockRuntime.start(flavor: "ollama")
        defer { mock.stop() }
        let requests = LocalModelRequests(timeout: 30)
        let missing = await requests.createOllamaCopy(server: LocalServer(.ollama, root: mock.root), from: "nope:1b", name: "nope:1b-32k", context: 32768)
        #expect(missing == "Ollama said: model 'nope:1b' not found")
        // Only Ollama makes such copies.
        let lmStudio = await requests.createOllamaCopy(server: LocalServer(.lmStudio, root: mock.root), from: "a", name: "b", context: 32768)
        #expect(lmStudio == "Only Ollama makes copies with another context.")
        #expect(mock.bodies("/api/create").count == 1)
    }

    @Test func requestsSendNoKey() async throws {
        let stub = StubbedHost { request in
            request.url.path == "/v1/chat/completions"
                ? (200, #"{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"get_weather","arguments":"{\"city\":\"Paris\"}"}}]}}]}"#)
                : (200, #"{"status":"success"}"#)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let requests = LocalModelRequests(configuration: configuration, timeout: 10)
        #expect(await requests.testToolCalling(server: stub.server(.custom, port: 8080), modelID: "m") == .calledTheTool)
        #expect(await requests.createOllamaCopy(server: stub.server(.ollama), from: "a:1b", name: "a:1b-32k", context: 32768) == nil)
        let sent = StubURLProtocol.requests(host: stub.host)
        #expect(sent.map(\.url.path) == ["/v1/chat/completions", "/api/create"])
        for request in sent {
            #expect(request.method == "POST")
            #expect(request.headers.keys.allSatisfy { $0.caseInsensitiveCompare("Authorization") != .orderedSame })
        }
    }
}
#endif
