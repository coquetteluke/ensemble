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
        case .openAICompatible: return await openAICompatible(server)
        }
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

    // MARK: OpenAI-compatible

    private func openAICompatible(_ server: LocalServer) async -> LocalProbeAnswer {
        let fetched = await fetch(server.url("/v1/models"))
        guard let list = Self.decode(OpenAIWire.List.self, fetched), let entries = Self.entries(list.data, valid: { !$0.id.isEmpty }) else {
            return Self.failure(fetched)
        }
        return .running(version: nil, models: entries.map { LocalModel(serverID: server.id, modelID: $0.id) }, defaultContext: nil)
    }

    // MARK: Requests

    enum Fetched: Sendable {
        case answer(status: Int, data: Data, program: String?)
        case refused
        case timedOut
        /// Something is there and it does not speak HTTP, or its answer never ends.
        case garbled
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
        case .answer(_, _, let program): .otherProgram(program.flatMap { $0.isEmpty ? nil : $0 })
        }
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
