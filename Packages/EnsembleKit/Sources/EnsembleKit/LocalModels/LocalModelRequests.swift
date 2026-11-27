import Foundation

/// What a tool calling test found.
public enum LocalToolTestOutcome: Hashable, Sendable {
    /// The model answered with a call to the test tool.
    case calledTheTool
    /// The model answered in text instead of calling the tool.
    case answeredWithoutTheTool
    /// The model called a tool it was not given, by this name.
    case calledAnotherTool(String)
    /// The server refused a request with tools, in its words.
    case toolsRefused(String)
    /// The test could not tell: the server did not answer, answered something else, or failed. Nothing is saved.
    case failed(String)

    /// What the outcome says about tool calling, or nil when it says nothing.
    public var capability: LocalCapability? {
        switch self {
        case .calledTheTool: .yes
        case .answeredWithoutTheTool, .calledAnotherTool, .toolsRefused: .no
        case .failed: nil
        }
    }

    /// The outcome in a sentence.
    public var sentence: String {
        switch self {
        case .calledTheTool: "Called the test tool, so agents can use it."
        case .answeredWithoutTheTool: "Answered in text instead of calling the test tool."
        case .calledAnotherTool(let name): "Called a tool it was not given (\(name)) instead of the test tool."
        case .toolsRefused(let reason): reason.isEmpty ? "The server refused a request with tools." : "The server refused a request with tools: \(reason)"
        case .failed(let reason): "The test did not finish: \(reason)"
        }
    }
}

/// Requests to a local server that load a model or change the runtime. Each one runs only when the user clicks for it.
public protocol LocalModelRequesting: Sendable {
    /// Sends one small chat request with a single test tool straight to the server (not through the engine) and says
    /// whether the model called it. This loads the model.
    func testToolCalling(server: LocalServer, modelID: String) async -> LocalToolTestOutcome
    /// Asks Ollama to make `name` from `modelID`'s weights with a `context` token context (`POST /api/create` with
    /// `from` and `parameters.num_ctx`). Nothing is downloaded. Returns nil when it worked, else why not.
    func createOllamaCopy(server: LocalServer, from modelID: String, name: String, context: Int) async -> String?
}

/// The real requests, with the same rules as `LocalRuntimeProbe`: only local addresses, no proxy, no redirect, no key.
public final class LocalModelRequests: LocalModelRequesting, Sendable {
    /// The name of the test tool.
    static let toolName = "get_weather"
    private let session: URLSession

    /// - Parameters:
    ///   - configuration: tests pass one whose `protocolClasses` holds a stub.
    ///   - timeout: how long a request may take. Loading a model on a busy Mac can take minutes.
    public init(configuration: URLSessionConfiguration = .ephemeral, timeout: TimeInterval = 240) {
        let own = configuration.copy() as! URLSessionConfiguration
        own.timeoutIntervalForRequest = timeout
        own.timeoutIntervalForResource = timeout
        own.waitsForConnectivity = false
        own.urlCache = nil
        own.httpCookieStorage = nil
        own.httpShouldSetCookies = false
        own.connectionProxyDictionary = [:]
        session = URLSession(configuration: own, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// The test request: one user message asking for the tool, the tool, and room for a short answer. Models that
    /// think before they answer need more than a few tokens, hence 256.
    static func toolTestBody(modelID: String) -> Data {
        let body: JSONValue = [
            "model": .string(modelID),
            "messages": [["role": "user", "content": "What is the weather in Paris right now? Use the get_weather tool."]],
            "tools": [[
                "type": "function",
                "function": [
                    "name": .string(toolName),
                    "description": "Gets the current weather for a city.",
                    "parameters": ["type": "object", "properties": ["city": ["type": "string"]], "required": ["city"]],
                ],
            ]],
            "tool_choice": "auto",
            "max_tokens": 256,
            "temperature": 0,
            "stream": false,
        ]
        return (try? JSONEncoder().encode(body)) ?? Data()
    }

    public func testToolCalling(server: LocalServer, modelID: String) async -> LocalToolTestOutcome {
        guard server.reach != nil else { return .failed("the address is not on this Mac or a private network.") }
        let answer = await post(server.url("/v1/chat/completions"), body: Self.toolTestBody(modelID: modelID))
        return Self.toolOutcome(answer)
    }

    static func toolOutcome(_ answer: Result<(status: Int, data: Data), RequestFailure>) -> LocalToolTestOutcome {
        switch answer {
        case .failure(let failure):
            return .failed(failure.reason)
        case .success(let (status, data)):
            if status == 200, let reply = try? JSONDecoder().decode(ChatReply.self, from: data), let choice = reply.choices.first,
               let message = choice.message {
                let names = (message.toolCalls ?? []).map { $0.function?.name ?? "" }
                if names.contains(toolName) { return .calledTheTool }
                if let other = names.first { return .calledAnotherTool(other.isEmpty ? "no name" : String(other.prefix(60))) }
                // Cut off at the token limit before it called anything: a model that thinks first is still thinking,
                // which says nothing about tool calling. Saving a "no" would grey out a model that may well call tools.
                if choice.finishReason == "length" {
                    return .failed("the answer was cut off before the model called a tool or finished, so this test cannot tell.")
                }
                return .answeredWithoutTheTool
            }
            let reason = errorText(data)
            if (400..<500).contains(status) || status == 500, reason.lowercased().contains("tool") { return .toolsRefused(reason) }
            if status == 401 { return .failed("the server asks for a key, which Ensemble cannot send yet.") }
            return .failed(reason.isEmpty ? "the server answered with status \(status)." : "status \(status), \(reason)")
        }
    }

    public func createOllamaCopy(server: LocalServer, from modelID: String, name: String, context: Int) async -> String? {
        guard server.reach != nil, server.runtime.listing == .ollama else { return "Only Ollama makes copies with another context." }
        let body: JSONValue = ["model": .string(name), "from": .string(modelID), "parameters": ["num_ctx": .number(Double(context))],
                               "stream": false]
        let answer = await post(server.url("/api/create"), body: (try? JSONEncoder().encode(body)) ?? Data())
        switch answer {
        case .failure(let failure):
            return "Ollama did not answer: \(failure.reason)"
        case .success(let (status, data)):
            if status == 200, (try? JSONDecoder().decode(CreateReply.self, from: data))?.status == "success" { return nil }
            let reason = Self.errorText(data)
            return reason.isEmpty ? "Ollama answered with status \(status)." : "Ollama said: \(reason)"
        }
    }

    // MARK: Requests

    private func post(_ url: URL, body: Data) async -> Result<(status: Int, data: Data), RequestFailure> {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(RequestFailure("the answer was not HTTP.")) }
            return .success((http.statusCode, data))
        } catch let error as URLError {
            switch error.code {
            case .cannotConnectToHost, .cannotFindHost: return .failure(RequestFailure("nothing answers at \(url.host ?? "the address") anymore."))
            case .networkConnectionLost: return .failure(RequestFailure("the connection to \(url.host ?? "the server") ended before it answered."))
            case .timedOut: return .failure(RequestFailure("no answer in time. Loading a large model can take minutes."))
            case .appTransportSecurityRequiresSecureConnection: return .failure(RequestFailure("macOS refused to send the request without encryption."))
            default: return .failure(RequestFailure(error.localizedDescription))
            }
        } catch {
            return .failure(RequestFailure(error.localizedDescription))
        }
    }

    /// The error text in an answer: `{"error": "..."}`, `{"error": {"message": "..."}}` or `{"message": "..."}`, or a
    /// short plain text. Empty for a web page and for JSON without such a field.
    static func errorText(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.hasPrefix("<") ? "" : text
        }
        if let text = object["error"] as? String { return text }
        if let error = object["error"] as? [String: Any], let text = error["message"] as? String { return text }
        if let text = object["message"] as? String { return text }
        return ""
    }

    private struct ChatReply: Decodable {
        struct Choice: Decodable {
            var message: Message?
            /// `stop`, `tool_calls`, or `length` when the answer hit `max_tokens`.
            var finishReason: String?
            enum CodingKeys: String, CodingKey {
                case message
                case finishReason = "finish_reason"
            }
        }
        struct Message: Decodable {
            var toolCalls: [Call]?
            enum CodingKeys: String, CodingKey { case toolCalls = "tool_calls" }
        }
        struct Call: Decodable {
            var function: Function?
        }
        struct Function: Decodable {
            var name: String?
        }
        var choices: [Choice]
    }

    /// Why a request got no answer, in words that finish a sentence.
    struct RequestFailure: Error, Equatable {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    private struct CreateReply: Decodable {
        var status: String?
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
