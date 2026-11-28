import Foundation

/// Something a runtime may or may not say about a model.
public enum LocalCapability: String, Codable, Hashable, Sendable {
    case yes
    case no
    /// The runtime does not say.
    case unknown

    init(_ value: Bool?) {
        self = value.map { $0 ? .yes : .no } ?? .unknown
    }
}

/// One model as its runtime describes it.
public struct LocalModel: Codable, Hashable, Sendable, Identifiable {
    /// The engine's provider id of the server that has it (`LocalServer.id`).
    public var serverID: String
    /// The model's id as the runtime names it, tag and all: `qwen2.5-coder:7b`.
    public var modelID: String
    public var name: String
    public var family: String?
    /// How many parameters, in the runtime's words: "7.6B".
    public var parameterSize: String?
    /// "Q4_K_M", "4bit".
    public var quantization: String?
    /// "gguf", "mlx".
    public var format: String?
    /// Size on disk. Nil when the runtime does not say, and for a model that runs elsewhere.
    public var sizeBytes: Int64?
    /// The most context the model supports.
    public var trainedContext: Int?
    /// The context the model runs with: what a loaded copy uses now, else what the runtime is set to load it with.
    /// It is often far below `trainedContext`. Nil when the runtime does not say.
    public var runningContext: Int?
    /// True while the runtime holds the model in memory.
    public var loaded: Bool
    /// Whether the model can call tools, which every agent turn needs.
    public var tools: LocalCapability
    /// Whether the model reads pictures.
    public var vision: LocalCapability
    /// False for entries that cannot hold a conversation, such as embedding models.
    public var isChatModel: Bool
    /// True for a model the runtime lists and passes on to someone else's servers (Ollama's cloud models). It is not
    /// a model on this Mac.
    public var runsElsewhere: Bool

    public var ref: ModelRef { ModelRef(providerID: serverID, id: modelID) }
    public var id: String { ModelBilling.key(for: ref) }

    public init(serverID: String, modelID: String, name: String? = nil, family: String? = nil, parameterSize: String? = nil,
                quantization: String? = nil, format: String? = nil, sizeBytes: Int64? = nil, trainedContext: Int? = nil,
                runningContext: Int? = nil, loaded: Bool = false, tools: LocalCapability = .unknown, vision: LocalCapability = .unknown,
                isChatModel: Bool = true, runsElsewhere: Bool = false) {
        self.serverID = serverID
        self.modelID = modelID
        self.name = name.flatMap { $0.isEmpty ? nil : $0 } ?? modelID
        self.family = family
        self.parameterSize = parameterSize
        self.quantization = quantization
        self.format = format
        self.sizeBytes = sizeBytes
        self.trainedContext = trainedContext
        self.runningContext = runningContext
        self.loaded = loaded
        self.tools = tools
        self.vision = vision
        self.isChatModel = isChatModel
        self.runsElsewhere = runsElsewhere
    }

    /// True when an Ollama model id names one of Ollama's cloud models: its tag is `cloud` or ends in `-cloud`
    /// (`glm-4.6:cloud`, `gpt-oss:120b-cloud`). The local daemon lists these and runs them on Ollama's servers. Ollama's
    /// own list marks them with `remote_host`; the engine's list does not pass that on, so there the id is the only
    /// sign.
    public static func isOllamaCloudID(_ modelID: String) -> Bool {
        guard let colon = modelID.lastIndex(of: ":") else { return false }
        let tag = modelID[modelID.index(after: colon)...].lowercased()
        return tag == "cloud" || tag.hasSuffix("-cloud")
    }

    /// True when the engine's model `providerID/modelID` is listed by a local runtime and runs elsewhere: an Ollama
    /// cloud id under Ollama, or under a server Ensemble wrote into OpenCode's config (an Ollama the user added lists
    /// its cloud models there too, and the provider id does not say which runtime it is).
    public static func runsElsewhere(providerID: String?, modelID: String?) -> Bool {
        guard let providerID, providerID == LocalRuntime.ollama.id || LocalRuntime.isRegisteredByEnsemble(providerID: providerID),
              let modelID else { return false }
        return isOllamaCloudID(modelID)
    }
}

/// What a server answered when it was asked for its models.
public enum LocalProbeAnswer: Hashable, Sendable {
    /// It is the runtime, with its version when it gives one. `defaultContext` is the context it loads models with
    /// unless a model says otherwise, when that can be found.
    case running(version: String?, models: [LocalModel], defaultContext: Int?)
    /// Nothing listens on the address.
    case refused
    /// Nothing answered in time. On a busy Mac a running server can be this slow, so it does not prove the server is gone.
    case timedOut
    /// Something answers, and it is not this runtime. The text is the name the other program gives itself (its
    /// `Server` header), or nil when it gives none.
    case otherProgram(String?)
    /// The address is not on this Mac or a private network, so nothing was asked.
    case addressNotAllowed
    /// The server answers that it wants a key (401). Ensemble cannot send one yet.
    case needsKey
    /// macOS refused to send the request without encryption (App Transport Security), so the server was never asked.
    case blockedByTransportSecurity
}

/// Asks servers for their models. `LocalRuntimeProbe` is the real one.
public protocol LocalRuntimeProbing: Sendable {
    func answer(from server: LocalServer) async -> LocalProbeAnswer
}

extension LocalRuntimeProbing {
    /// What a typed address is: each of `LocalRuntime.typedAddressCandidates` in turn, asked as a server with the
    /// provider id `id`, the first whose shape matches. When none matches, the most telling failure: a key is asked
    /// for, macOS blocked the request, nothing listens, another program answers.
    public func identify(root: URL, id: String) async -> (runtime: LocalRuntime, answer: LocalProbeAnswer) {
        var failures: [LocalProbeAnswer] = []
        for runtime in LocalRuntime.typedAddressCandidates {
            let answer = await answer(from: LocalServer(runtime, root: root, id: id, origin: .added))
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
}

/// What Ensemble last saw of one server.
public struct LocalServerStatus: Hashable, Sendable, Identifiable {
    public enum State: Hashable, Sendable {
        /// Nothing answers, and the runtime is not installed on this Mac.
        case notInstalled
        /// Nothing answers. The runtime is installed on this Mac, or the server is on another machine.
        case notRunning
        case running(version: String?)
        /// Something else answers at the address (`LocalProbeAnswer.otherProgram`).
        case otherProgram(String?)
        /// The address is public, so it was never asked.
        case addressNotAllowed
        /// The server wants a key, which Ensemble cannot send yet.
        case needsKey
        /// macOS refused the unencrypted request before it was sent.
        case blockedByTransportSecurity
    }

    public var server: LocalServer
    public var state: State
    /// The runtime's models. Empty unless it is running.
    public var models: [LocalModel]
    /// The context the runtime loads a model with unless the model says otherwise (Ollama's context length setting).
    public var defaultContext: Int?

    public var id: String { server.id }
    public var isRunning: Bool { if case .running = state { true } else { false } }

    public init(server: LocalServer, state: State, models: [LocalModel] = [], defaultContext: Int? = nil) {
        self.server = server
        self.state = state
        self.models = models
        self.defaultContext = defaultContext
    }
}

/// Why a model on a local runtime cannot be used in a session right now.
public enum LocalModelProblem: Hashable, Sendable {
    /// The runtime does not answer. The engine may still list the model: it keeps its last list.
    case runtimeNotRunning(runtime: String)
    /// The engine lists it and the running runtime no longer has it.
    case removedFromRuntime(runtime: String)
    /// The runtime has it and the engine does not list it. The engine looks every 30 seconds.
    case notListedByEngine
    /// It cannot call tools, which every agent turn needs.
    case noToolCalling
    /// It is not a model that holds a conversation.
    case notAChatModel
    /// The server was found and is not in the engine's config, so the engine does not know it.
    case serverNotAdded
    /// The server is in the engine's config, and this model is not in its entry: the server has it since the entry
    /// was written.
    case notInConfig

    /// The note a row shows.
    public var text: String {
        switch self {
        case .runtimeNotRunning(let runtime): "\(runtime) is not running"
        case .removedFromRuntime(let runtime): "Removed from \(runtime)"
        case .notListedByEngine: "Not listed by the engine yet"
        case .noToolCalling: "No tool calling"
        case .notAChatModel: "Not a chat model"
        case .serverNotAdded: "Not added to the engine"
        case .notInConfig: "Not in OpenCode's config yet"
        }
    }
}

/// One model of a local runtime, with both sides of the story: what the runtime says about it and what the engine
/// lists. Either side can be missing.
public struct LocalModelEntry: Hashable, Sendable, Identifiable {
    public var ref: ModelRef
    /// The runtime has it. Nil while the runtime does not answer, and for a model it no longer has.
    public var runtime: LocalModel?
    /// The engine can run it. Nil when the engine does not list it.
    public var engine: ModelInfo?
    /// Nil when a session can use the model now.
    public var problem: LocalModelProblem?

    public var id: String { ModelBilling.key(for: ref) }
    public var name: String { runtime?.name ?? engine?.name ?? ref.id }
    public var isUsable: Bool { problem == nil }
}
