import Foundation
import Synchronization

/// Asks a local runtime for its models, straight from the runtime and not through the engine.
///
/// What it promises:
/// - It only asks addresses on this Mac or a private network (`LocalAddress`), never through a proxy, and it follows
///   no redirect, so a request cannot be sent on to somewhere else.
/// - It judges an answer by its shape, never by "the port is open" or "status 200": other programs sit on the common
///   ports (a web server on 8080, AirPlay on 5000), and they answer too.
/// - It is quick. A refused connection returns at once; a silent one is given up after `timeout`.
/// - It sends no key and writes nothing down.
public final class LocalRuntimeProbe: LocalRuntimeProbing, Sendable {
    /// How long one request may stay silent, in seconds.
    public let timeout: TimeInterval
    private let session: URLSession
    private let ollamaServerLog: @Sendable () -> String?
    /// What `POST /api/show` said about each Ollama model, kept while the model's digest stays the same.
    private let shown = Mutex<[String: OllamaShown]>([:])

    /// The longest answer that is read. A model list is a few hundred kilobytes at most.
    static let maxAnswerBytes = 8 * 1024 * 1024
    /// How many `POST /api/show` requests run at once.
    static let showsAtOnce = 4

    /// - Parameters:
    ///   - configuration: tests pass one whose `protocolClasses` holds a stub.
    ///   - ollamaServerLog: the start of Ollama's server log, read for its context length setting. The default reads
    ///     nothing, so a probe made this way depends on the network alone; `forThisMac()` reads the real log.
    public init(configuration: URLSessionConfiguration = .ephemeral, timeout: TimeInterval = 2,
                ollamaServerLog: @escaping @Sendable () -> String? = { nil }) {
        self.timeout = timeout
        self.ollamaServerLog = ollamaServerLog
        let own = configuration.copy() as! URLSessionConfiguration
        own.timeoutIntervalForRequest = timeout
        own.timeoutIntervalForResource = max(timeout * 4, 6)
        own.waitsForConnectivity = false
        own.requestCachePolicy = .reloadIgnoringLocalCacheData
        own.urlCache = nil
        own.httpCookieStorage = nil
        own.httpShouldSetCookies = false
        // A server on this Mac or the local network is asked directly.
        own.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: own, delegate: RedirectRefuser(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// The probe the app uses: the real network, and Ollama's own log on this Mac.
    public static func forThisMac() -> LocalRuntimeProbe {
        LocalRuntimeProbe(ollamaServerLog: { readOllamaServerLog() })
    }

    public func answer(from server: LocalServer) async -> LocalProbeAnswer {
        guard server.reach != nil else { return .addressNotAllowed }
        switch server.runtime.listing {
        case .ollama: return await ollama(server)
        case .lmStudio: return await lmStudio(server)
        case .llamaCpp: return await llamaCpp(server)
        case .koboldCpp: return await koboldCpp(server)
        case .vllm: return await vllm(server)
        case .textGenWebUI: return await textGenWebUI(server)
        case .openAICompatible: return await openAICompatible(server)
        }
    }

    /// What a typed address is: each of `LocalRuntime.typedAddressCandidates` in turn, the first whose shape matches.
    /// When none matches, the most telling failure: a key is asked for, macOS blocked the request, nothing listens,
    /// another program answers.
    public func identify(root: URL) async -> (runtime: LocalRuntime, answer: LocalProbeAnswer) {
        var failures: [LocalProbeAnswer] = []
        for runtime in LocalRuntime.typedAddressCandidates {
            let answer = await answer(from: LocalServer(runtime, root: root, origin: .added))
            switch answer {
            case .running: return (runtime, answer)
            // Nothing there, or nothing may be asked: every other runtime would get the same.
            case .refused, .timedOut, .addressNotAllowed, .blockedByTransportSecurity: return (LocalRuntime.custom, answer)
            case .needsKey, .otherProgram: failures.append(answer)
            }
        }
        if failures.contains(.needsKey) { return (LocalRuntime.custom, .needsKey) }
        return (LocalRuntime.custom, failures.last ?? .otherProgram(nil))
    }

    // MARK: Ollama

    private func ollama(_ server: LocalServer) async -> LocalProbeAnswer {
        async let tagsAnswer = fetch(server.url("/api/tags"))
        async let versionAnswer = fetch(server.url("/api/version"))
        async let loadedAnswer = fetch(server.url("/api/ps"))
        let (tagsFetched, versionFetched, loadedFetched) = await (tagsAnswer, versionAnswer, loadedAnswer)

        let version = Self.decode(OllamaWire.Version.self, versionFetched)?.version
        guard let list = Self.decode(OllamaWire.Tags.self, tagsFetched),
              let tags = Self.entries(list.models, valid: { !$0.id.isEmpty }) else {
            return Self.failure(tagsFetched)
        }
        // An empty list has no entries to judge, so the version has to say it is Ollama.
        if tags.isEmpty, version == nil { return Self.failure(tagsFetched) }

        var loaded: [String: OllamaWire.Loaded] = [:]
        for entry in Self.decode(OllamaWire.Running.self, loadedFetched)?.models.compactMap(\.value) ?? [] where !entry.id.isEmpty {
            loaded[entry.id] = entry
        }
        let shown = await ollamaShown(server, tags: tags)
        let defaultContext = server.isOnThisMac ? Self.contextLength(inOllamaLog: ollamaServerLog()) : nil
        let models = tags.map { tag in
            Self.ollamaModel(tag, shown: shown[tag.id], loaded: loaded[tag.id], defaultContext: defaultContext, serverID: server.id)
        }
        return .running(version: version, models: models, defaultContext: defaultContext)
    }

    static func ollamaModel(_ tag: OllamaWire.Tag, shown: OllamaShown?, loaded: OllamaWire.Loaded?, defaultContext: Int?,
                            serverID: String) -> LocalModel {
        let capabilities = tag.capabilities ?? shown?.capabilities
        let remote = !(tag.remoteHost ?? "").isEmpty || !(tag.remoteModel ?? "").isEmpty || LocalModel.isOllamaCloudID(tag.id)
        let trained = positive(tag.details?.contextLength) ?? shown?.trainedContext
        // What a session gets: the model's own `num_ctx`, else what a loaded copy runs with, else Ollama's setting.
        // Ollama never loads a model with more than it was trained for.
        var running = remote ? nil : shown?.numCtx ?? positive(loaded?.contextLength) ?? defaultContext
        if let limit = trained, let value = running, value > limit { running = limit }
        return LocalModel(
            serverID: serverID, modelID: tag.id, name: tag.name, family: tag.details?.family,
            parameterSize: tag.details?.parameterSize, quantization: tag.details?.quantizationLevel, format: tag.details?.format,
            sizeBytes: remote ? nil : tag.size, trainedContext: trained, runningContext: running,
            loaded: !remote && loaded != nil,
            tools: LocalCapability(capabilities.map { $0.contains("tools") }),
            vision: LocalCapability(capabilities.map { $0.contains("vision") }),
            isChatModel: capabilities.map { $0.contains("completion") } ?? true,
            runsElsewhere: remote)
    }

    /// `POST /api/show` for each model, a few at a time. It is the only place Ollama says what `num_ctx` a model was
    /// made with, and on versions whose list has no capabilities, the only place it says whether a model calls tools.
    /// An answer is kept while the model's digest stays the same, so each model is asked about once.
    private func ollamaShown(_ server: LocalServer, tags: [OllamaWire.Tag]) async -> [String: OllamaShown] {
        func key(_ tag: OllamaWire.Tag) -> String? {
            tag.digest.flatMap { $0.isEmpty ? nil : "\(server.root.absoluteString)|\(tag.id)|\($0)" }
        }
        var result: [String: OllamaShown] = [:]
        var missing: [OllamaWire.Tag] = []
        shown.withLock { cache in
            for tag in tags {
                if let key = key(tag), let known = cache[key] { result[tag.id] = known } else { missing.append(tag) }
            }
        }
        guard !missing.isEmpty else { return result }

        let deadline = Date().addingTimeInterval(timeout * 3)
        let url = server.url("/api/show")
        var fresh: [(tag: OllamaWire.Tag, shown: OllamaShown)] = []
        await withTaskGroup(of: (Int, OllamaShown?).self) { group in
            var next = 0
            func startOne() {
                guard next < missing.count, Date() < deadline else { return }
                let index = next
                let id = missing[index].id
                next += 1
                group.addTask { [self] in
                    // Newer versions read `model`, older ones `name`.
                    let body = try? JSONEncoder().encode(["model": id, "name": id])
                    let answer = await fetch(url, post: body ?? Data())
                    return (index, Self.decode(OllamaWire.Show.self, answer).map(OllamaShown.init))
                }
            }
            for _ in 0..<Self.showsAtOnce { startOne() }
            for await (index, value) in group {
                if let value { fresh.append((missing[index], value)) }
                startOne()
            }
        }
        shown.withLock { cache in
            // Forget models this server no longer has, or has in another version.
            let prefix = "\(server.root.absoluteString)|"
            let current = Set(tags.compactMap(key))
            for stale in cache.keys where stale.hasPrefix(prefix) && !current.contains(stale) { cache[stale] = nil }
            for item in fresh {
                if let key = key(item.tag) { cache[key] = item.shown }
            }
        }
        for item in fresh { result[item.tag.id] = item.shown }
        return result
    }

    /// The `num_ctx` line of a model's parameters (`num_ctx                        8192`).
    static func numCtx(inParameters text: String?) -> Int? {
        var found: Int?
        for line in (text ?? "").split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            if words.count >= 2, words[0] == "num_ctx", let value = Int(words[1]), value > 0 { found = value }
        }
        return found
    }

    /// Ollama's context length setting from its server log, which prints its settings when it starts
    /// (`OLLAMA_CONTEXT_LENGTH:8192`). The last one in the text counts. Nil when the text has none, or says 0.
    static func contextLength(inOllamaLog text: String?) -> Int? {
        guard let text else { return nil }
        let marker = "OLLAMA_CONTEXT_LENGTH:"
        var found: Int?
        var rest = Substring(text)
        while let range = rest.range(of: marker) {
            rest = rest[range.upperBound...]
            if let value = Int(rest.prefix(while: \.isNumber)) { found = value > 0 ? value : nil }
        }
        return found
    }

    /// The start of `~/.ollama/logs/server.log`. Ollama starts a new log each time it starts and prints its settings
    /// first, so the start is where the setting is. Best effort: a server started by hand in a terminal writes no log.
    static func readOllamaServerLog(home: String = NSHomeDirectory()) -> String? {
        let url = URL(fileURLWithPath: home).appendingPathComponent(".ollama/logs/server.log")
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 64 * 1024), !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: LM Studio

    private func lmStudio(_ server: LocalServer) async -> LocalProbeAnswer {
        // The list the engine reads. Model keys here are the engine's model ids.
        // An entry is LM Studio's when it has a key (an id in the older list) and says what type of model it is; a bare
        // list of ids, which every OpenAI-compatible server has, is not enough.
        let current = await fetch(server.url("/api/v1/models"))
        if let list = Self.decode(LMStudioWire.List.self, current),
           let entries = Self.entries(list.models, valid: { !$0.key.isEmpty && $0.type != nil }) {
            return .running(version: nil, models: entries.map { Self.lmStudioModel($0, serverID: server.id) }, defaultContext: nil)
        }
        if case .refused = current { return .refused }
        if case .timedOut = current { return .timedOut }
        if case .blocked = current { return .blockedByTransportSecurity }
        // LM Studio before 0.4 only has this list.
        let older = await fetch(server.url("/api/v0/models"))
        if let list = Self.decode(LMStudioWire.OlderList.self, older),
           let entries = Self.entries(list.data, valid: { !$0.id.isEmpty && $0.type != nil }) {
            return .running(version: nil, models: entries.map { Self.lmStudioModel($0, serverID: server.id) }, defaultContext: nil)
        }
        if case .answer = older { return Self.failure(older) }
        return Self.failure(current)
    }

    static func lmStudioModel(_ entry: LMStudioWire.Model, serverID: String) -> LocalModel {
        let contexts = entry.loadedInstances.compactMap { positive($0.config?.contextLength) }
        return LocalModel(
            serverID: serverID, modelID: entry.key, name: entry.displayName, family: entry.architecture,
            parameterSize: entry.paramsString, quantization: entry.quantization?.name, format: entry.format,
            sizeBytes: entry.sizeBytes, trainedContext: positive(entry.maxContextLength),
            // Like the engine: with several copies loaded, the smallest context is the one to count on.
            runningContext: contexts.min(), loaded: !entry.loadedInstances.isEmpty,
            tools: LocalCapability(entry.capabilities?.trainedForToolUse),
            vision: LocalCapability(entry.capabilities?.vision ?? entry.hasVisionAdapter),
            isChatModel: entry.type == "llm")
    }

    static func lmStudioModel(_ entry: LMStudioWire.OlderModel, serverID: String) -> LocalModel {
        let isLoaded = entry.state == "loaded"
        let vision: LocalCapability = switch entry.type {
        case "vlm": .yes
        case "llm": .no
        default: .unknown
        }
        return LocalModel(
            serverID: serverID, modelID: entry.id, family: entry.arch, quantization: entry.quantization,
            format: entry.compatibilityType, trainedContext: positive(entry.maxContextLength),
            runningContext: isLoaded ? positive(entry.loadedContextLength) : nil, loaded: isLoaded,
            // This list only names tool use when a model has it.
            tools: entry.capabilities?.contains("tool_use") == true ? .yes : .unknown, vision: vision,
            isChatModel: entry.type == "llm" || entry.type == "vlm")
    }

    // MARK: OpenAI-compatible servers

    /// The OpenAI-compatible list (`GET /v1/models`) and its entries, or nil entries and the failure to report.
    private func openAIList(_ server: LocalServer) async -> (entries: [OpenAIWire.Model]?, fetched: Fetched) {
        let fetched = await fetch(server.url("/v1/models"))
        guard let list = Self.decode(OpenAIWire.List.self, fetched) else { return (nil, fetched) }
        // A model id with `#` cannot be named to the engine: `#` marks a variant there.
        return (Self.entries(list.data, valid: { !$0.id.isEmpty && !$0.id.contains("#") }), fetched)
    }

    private func openAICompatible(_ server: LocalServer) async -> LocalProbeAnswer {
        let (entries, fetched) = await openAIList(server)
        guard let entries else { return Self.failure(fetched) }
        let tools = server.runtime.toolsForEveryModel ?? .unknown
        return .running(version: nil, models: entries.map { LocalModel(serverID: server.id, modelID: $0.id, tools: tools) },
                        defaultContext: nil)
    }

    /// llama.cpp's server. Its list names it (`owned_by: "llamacpp"`, a `meta` with the trained context and size) and
    /// `/props` says the context it was started with. Shapes from llama.cpp's server documentation.
    private func llamaCpp(_ server: LocalServer) async -> LocalProbeAnswer {
        async let listAnswer = openAIList(server)
        async let propsAnswer = fetch(server.url("/props"))
        let ((entries, fetched), propsFetched) = await (listAnswer, propsAnswer)
        guard let entries else { return Self.failure(fetched) }
        let props = Self.decode(LlamaCppWire.Props.self, propsFetched)
        guard props != nil || entries.contains(where: { $0.ownedBy == "llamacpp" || $0.meta != nil }) else {
            return .otherProgram(Self.program(fetched))
        }
        // `/props` describes the server's one model; with several, it is not clear which.
        let started = entries.count == 1 ? props : nil
        let models = entries.map { entry in
            LocalModel(serverID: server.id, modelID: entry.id, name: Self.fileName(entry.id),
                       parameterSize: entry.meta?.parameters.map(Self.parameters),
                       format: entry.id.lowercased().hasSuffix(".gguf") ? "gguf" : nil, sizeBytes: entry.meta?.size,
                       trainedContext: Self.positive(entry.meta?.trainedContext), runningContext: Self.positive(started?.context),
                       loaded: started != nil, tools: .unknown, vision: LocalCapability(started?.vision))
        }
        return .running(version: props?.build, models: models, defaultContext: nil)
    }

    /// KoboldCpp. `/api/extra/version` names it and `/api/extra/true_max_context_length` is the context it was
    /// started with. Shapes from KoboldCpp's API documentation.
    private func koboldCpp(_ server: LocalServer) async -> LocalProbeAnswer {
        async let versionAnswer = fetch(server.url("/api/extra/version"))
        async let listAnswer = openAIList(server)
        async let contextAnswer = fetch(server.url("/api/extra/true_max_context_length"))
        let (versionFetched, (entries, fetched), contextFetched) = await (versionAnswer, listAnswer, contextAnswer)
        guard let version = Self.decode(KoboldWire.Version.self, versionFetched), version.result.lowercased().contains("kobold") else {
            if entries != nil { return .otherProgram(Self.program(fetched)) }
            return Self.failure(fetched)
        }
        let context = Self.positive(Self.decode(KoboldWire.Value.self, contextFetched)?.value)
        let models = (entries ?? []).map { entry in
            LocalModel(serverID: server.id, modelID: entry.id,
                       name: entry.id.hasPrefix("koboldcpp/") ? String(entry.id.dropFirst("koboldcpp/".count)) : nil,
                       runningContext: context, loaded: true)
        }
        return .running(version: version.version, models: models, defaultContext: nil)
    }

    /// vLLM. Its list names it (`owned_by: "vllm"`) and gives the context it serves each model with. Shape from the
    /// engine's own vLLM discovery and vLLM's documentation.
    private func vllm(_ server: LocalServer) async -> LocalProbeAnswer {
        async let listAnswer = openAIList(server)
        async let versionAnswer = fetch(server.url("/version"))
        let ((entries, fetched), versionFetched) = await (listAnswer, versionAnswer)
        guard let entries else { return Self.failure(fetched) }
        guard !entries.isEmpty, entries.allSatisfy({ $0.ownedBy == "vllm" }) else { return .otherProgram(Self.program(fetched)) }
        let models = entries.map { entry in
            LocalModel(serverID: server.id, modelID: entry.id, trainedContext: Self.positive(entry.maxModelLength),
                       runningContext: Self.positive(entry.maxModelLength), loaded: true)
        }
        return .running(version: Self.decode(OllamaWire.Version.self, versionFetched)?.version, models: models, defaultContext: nil)
    }

    /// text-generation-webui. `/v1/internal/model/info` names the loaded model. Shape from its API documentation.
    private func textGenWebUI(_ server: LocalServer) async -> LocalProbeAnswer {
        async let infoAnswer = fetch(server.url("/v1/internal/model/info"))
        async let listAnswer = openAIList(server)
        let (infoFetched, (entries, fetched)) = await (infoAnswer, listAnswer)
        guard let info = Self.decode(TextGenWire.Info.self, infoFetched) else {
            if entries != nil { return .otherProgram(Self.program(fetched)) }
            return Self.failure(fetched)
        }
        var ids = (entries ?? []).map(\.id)
        let loaded = info.modelName.flatMap { $0.isEmpty || $0 == "None" ? nil : $0 }
        if let loaded, !ids.contains(loaded) { ids.insert(loaded, at: 0) }
        let models = ids.map { LocalModel(serverID: server.id, modelID: $0, loaded: $0 == loaded) }
        return .running(version: nil, models: models, defaultContext: nil)
    }

    /// The last part of a model file's path without `.gguf`: `../models/Llama-3.1-8B-Q4_K_M.gguf` is
    /// `Llama-3.1-8B-Q4_K_M`. Nil for an id that is not a path or a file name.
    static func fileName(_ id: String) -> String? {
        guard id.contains("/") || id.lowercased().hasSuffix(".gguf") else { return nil }
        var name = id.split(separator: "/").last.map(String.init) ?? id
        if name.lowercased().hasSuffix(".gguf") { name.removeLast(5) }
        return name.isEmpty ? nil : name
    }

    /// A parameter count the way runtimes write it: 8030261312 is "8.0B", 494032768 is "494M".
    static func parameters(_ count: Int64) -> String {
        if count >= 1_000_000_000 { return String(format: "%.1fB", Double(count) / 1_000_000_000) }
        return "\(Int((Double(count) / 1_000_000).rounded()))M"
    }

    // MARK: Requests

    enum Fetched: Sendable {
        case answer(status: Int, data: Data, program: String?)
        case refused
        case timedOut
        /// Something is there and it does not speak HTTP, or its answer never ends.
        case garbled
        /// macOS would not send the request without encryption.
        case blocked
    }

    private func fetch(_ url: URL, post body: Data? = nil) async -> Fetched {
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return .garbled }
            guard response.expectedContentLength <= Int64(Self.maxAnswerBytes) else { return .garbled }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in bytes {
                data.append(byte)
                if data.count > Self.maxAnswerBytes { return .garbled }
            }
            return .answer(status: http.statusCode, data: data, program: http.value(forHTTPHeaderField: "Server"))
        } catch let error as URLError {
            switch error.code {
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet: return .refused
            case .appTransportSecurityRequiresSecureConnection: return .blocked
            case .timedOut, .cancelled: return .timedOut
            default: return .garbled
            }
        } catch is CancellationError {
            return .timedOut
        } catch {
            return .garbled
        }
    }

    /// The answer as `T`, only from a 200 whose body has that shape.
    static func decode<T: Decodable>(_ type: T.Type, _ fetched: Fetched) -> T? {
        guard case .answer(200, let data, _) = fetched else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// The entries of a list that fit, or nil when the list has entries and none fits: it is another program's list.
    static func entries<T>(_ list: [Wire.Lossy<T>], valid: (T) -> Bool) -> [T]? {
        let kept = list.compactMap(\.value).filter(valid)
        return kept.isEmpty && !list.isEmpty ? nil : kept
    }

    /// What to report when the model list was not one.
    static func failure(_ fetched: Fetched) -> LocalProbeAnswer {
        switch fetched {
        case .refused: .refused
        case .timedOut: .timedOut
        case .garbled: .otherProgram(nil)
        case .blocked: .blockedByTransportSecurity
        case .answer(let status, let data, _): asksForKey(status: status, data: data) ? .needsKey : .otherProgram(program(fetched))
        }
    }

    /// The name another program gives itself in its `Server` header, when it gives one.
    static func program(_ fetched: Fetched) -> String? {
        guard case .answer(_, _, let program) = fetched else { return nil }
        return program.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// True when an answer says a key is needed: a 401, or a 403 whose JSON body talks about a key or authorisation.
    /// AirPlay answers 403 with an empty body on port 5000, which is not that.
    static func asksForKey(status: Int, data: Data) -> Bool {
        if status == 401 { return true }
        guard status == 403, (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return false }
        let text = String(decoding: data, as: UTF8.self).lowercased()
        return ["api key", "api_key", "apikey", "unauthorized", "authorization", "authentication", "token"].contains { text.contains($0) }
    }

    static func positive(_ value: Int?) -> Int? {
        value.flatMap { $0 > 0 ? $0 : nil }
    }
}

/// Refuses every redirect: a runtime's own API never sends one, and following one could carry a request to an
/// address the probe must not ask.
private final class RedirectRefuser: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// What `POST /api/show` adds to Ollama's list.
struct OllamaShown: Hashable, Sendable {
    var capabilities: [String]?
    var numCtx: Int?
    var trainedContext: Int?

    init(_ show: OllamaWire.Show) {
        capabilities = show.capabilities
        numCtx = LocalRuntimeProbe.numCtx(inParameters: show.parameters)
        // The architecture names the key: `qwen2.context_length`, `llama.context_length`.
        trainedContext = (show.modelInfo ?? [:]).sorted { $0.key < $1.key }.lazy.compactMap { key, value -> Int? in
            guard key.hasSuffix(".context_length"), let number = value.doubleValue, number >= 1, number < 1e12 else { return nil }
            return Int(number)
        }.first
    }
}
