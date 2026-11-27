import Foundation

// Programs that run models on this Mac (Ollama, LM Studio, llama.cpp and others) and what Ensemble knows about each
// before looking for it.
//
// The engine (OpenCode 2.3) finds Ollama, LM Studio and vLLM by itself on their default addresses and lists their
// models under the provider ids `ollama`, `lmstudio` and `vllm`. Every other server reaches the engine only through an
// entry in its config file, which Ensemble writes when the user asks (`OpenCodeProviderConfig`), under a provider id
// that starts with `ensemble-`. Ensemble asks the programs directly for what the engine does not pass on: whether the
// program answers at all, each model's size, whether it is loaded, and the context it really runs with. A server's
// `id` is the engine's provider id, so a model here and a model in the engine's list are the same model when their
// `ModelRef` matches.

/// A kind of program that serves models over HTTP on this Mac or the user's network.
public struct LocalRuntime: Hashable, Sendable, Identifiable {
    /// How a runtime lists its models and what proves an answer is its own. It decides which requests
    /// `LocalRuntimeProbe` sends.
    public enum Listing: String, Codable, Hashable, Sendable {
        /// Ollama's own API: `GET /api/tags`, `/api/ps`, `/api/version` and `POST /api/show`.
        case ollama
        /// LM Studio's REST API: `GET /api/v1/models`, and `/api/v0/models` on versions before it.
        case lmStudio
        /// llama.cpp's `llama-server`: `GET /v1/models` with its `meta` and `owned_by: "llamacpp"`, and `GET /props` for
        /// the context it was started with.
        case llamaCpp
        /// KoboldCpp: `GET /api/extra/version` names it, `GET /api/extra/true_max_context_length` is its context.
        case koboldCpp
        /// vLLM: `GET /v1/models` with `owned_by: "vllm"` and `max_model_len`.
        case vllm
        /// text-generation-webui with `--api`: `GET /v1/internal/model/info` names the loaded model.
        case textGenWebUI
        /// Only the OpenAI-compatible list, `GET /v1/models`: model ids and nothing else.
        case openAICompatible
    }

    /// One way to start a runtime that is installed and not running.
    public enum Start: Hashable, Sendable {
        /// Opens the runtime's app, hidden and without taking the keyboard. The app starts its own server.
        case openApp(path: String)
        /// Runs a command that starts the server and ends (`lms server start`).
        case command(path: String, arguments: [String])
        /// Starts a command that is the server and keeps running (`ollama serve`).
        case server(path: String, arguments: [String])

        /// The file that has to exist for this way to work. A leading `~` is the home folder.
        public var path: String {
            switch self {
            case .openApp(let path), .command(let path, _), .server(let path, _): path
            }
        }
    }

    /// The engine's provider id for this runtime's models when the engine finds it by itself (`ollama`, `lmstudio`,
    /// `vllm`); for every other runtime the word its config entry is named after (`llamacpp` gives `ensemble-llamacpp`).
    public var id: String
    public var name: String
    /// Where the runtime answers when nothing was changed, without `/v1`: `http://127.0.0.1:11434`.
    public var defaultAddress: URL
    public var listing: Listing
    /// True when the engine finds the runtime by itself on `defaultAddress`, so nothing has to be registered for its
    /// models to be usable in a session.
    public var foundByEngine: Bool
    /// Where the runtime's app or command line tool is when it is installed. A leading `~` is the home folder.
    public var installPaths: [String]
    /// Ways to start it, tried in order: the first whose file exists is used. Empty when Ensemble cannot start it.
    public var startMethods: [Start]
    /// What the user has to do when Ensemble cannot start it, as a sentence.
    public var manualStart: String
    /// Where to get the runtime when it is not installed. Nil when there is no one place.
    public var downloadPage: URL?
    /// What the runtime says about tool calling for every model it serves, when it says the same for all of them
    /// (GPT4All's server has none). Nil when it depends on the model.
    public var toolsForEveryModel: LocalCapability?

    public init(id: String, name: String, defaultAddress: URL, listing: Listing, foundByEngine: Bool = false,
                installPaths: [String] = [], startMethods: [Start] = [], manualStart: String? = nil, downloadPage: URL? = nil,
                toolsForEveryModel: LocalCapability? = nil) {
        self.id = id
        self.name = name
        self.defaultAddress = defaultAddress
        self.listing = listing
        self.foundByEngine = foundByEngine
        self.installPaths = installPaths
        self.startMethods = startMethods
        self.manualStart = manualStart ?? "Start \(name) yourself."
        self.downloadPage = downloadPage
        self.toolsForEveryModel = toolsForEveryModel
    }

    private static func address(_ port: Int) -> URL { URL(string: "http://127.0.0.1:\(port)")! }

    /// Ollama. Its menu bar app runs the server; without the app, `ollama serve` is the server.
    public static let ollama = LocalRuntime(
        id: "ollama", name: "Ollama", defaultAddress: address(11434), listing: .ollama, foundByEngine: true,
        installPaths: ["/Applications/Ollama.app", "~/Applications/Ollama.app", "/usr/local/bin/ollama", "/opt/homebrew/bin/ollama"],
        startMethods: [.openApp(path: "/Applications/Ollama.app"), .openApp(path: "~/Applications/Ollama.app"),
                       .server(path: "/usr/local/bin/ollama", arguments: ["serve"]),
                       .server(path: "/opt/homebrew/bin/ollama", arguments: ["serve"])],
        manualStart: "Open Ollama.", downloadPage: URL(string: "https://ollama.com/download"))

    /// LM Studio. Opening its app does not start the server; its command line tool does (`lms server start`).
    public static let lmStudio = LocalRuntime(
        id: "lmstudio", name: "LM Studio", defaultAddress: address(1234), listing: .lmStudio, foundByEngine: true,
        installPaths: ["/Applications/LM Studio.app", "~/Applications/LM Studio.app", "~/.lmstudio/bin/lms"],
        startMethods: [.command(path: "~/.lmstudio/bin/lms", arguments: ["server", "start"])],
        manualStart: "Open LM Studio and start its local server.", downloadPage: URL(string: "https://lmstudio.ai"))

    // The runtimes below are shown only while something answers on their address in their own shape. Their answers
    // are read as their documentation describes them; none was captured from a running copy on this Mac.

    /// vLLM. The engine finds it by itself, and marks every vLLM model as unable to call tools (its list says nothing
    /// about tools).
    public static let vllm = LocalRuntime(
        id: "vllm", name: "vLLM", defaultAddress: address(8000), listing: .vllm, foundByEngine: true,
        manualStart: "Start vLLM with vllm serve.")

    /// llama.cpp's `llama-server`, which serves the one model it was started with. Tool calling needs `--jinja`.
    public static let llamaCpp = LocalRuntime(
        id: "llamacpp", name: "llama.cpp server", defaultAddress: address(8080), listing: .llamaCpp,
        manualStart: "Start llama-server with a model.")

    /// MLX's `mlx_lm.server`. It shares 8080 with llama.cpp and LocalAI and its list carries nothing that names it, so
    /// a server there that is not llama.cpp is shown as `openAICompatible8080`. Kept for servers the user adds.
    public static let mlx = LocalRuntime(
        id: "mlx", name: "MLX server", defaultAddress: address(8080), listing: .openAICompatible,
        manualStart: "Start it with mlx_lm.server.")

    /// LocalAI. Same port and same bare list as MLX, so detected as `openAICompatible8080`.
    public static let localAI = LocalRuntime(
        id: "localai", name: "LocalAI", defaultAddress: address(8080), listing: .openAICompatible,
        manualStart: "Start LocalAI.")

    /// Whatever answers an OpenAI-compatible model list on 8080 and is not llama.cpp: MLX, LocalAI or another server.
    public static let openAICompatible8080 = LocalRuntime(
        id: "port8080", name: "OpenAI-compatible server", defaultAddress: address(8080), listing: .openAICompatible,
        manualStart: "Start the server again.")

    /// Jan. Its local server is switched on inside the app; newer versions ask for a key, which Ensemble cannot send yet.
    public static let jan = LocalRuntime(
        id: "jan", name: "Jan", defaultAddress: address(1337), listing: .openAICompatible,
        installPaths: ["/Applications/Jan.app"], manualStart: "Open Jan and turn on its local server.")

    /// KoboldCpp, one model per server.
    public static let koboldCpp = LocalRuntime(
        id: "koboldcpp", name: "KoboldCpp", defaultAddress: address(5001), listing: .koboldCpp,
        manualStart: "Start KoboldCpp with a model.")

    /// text-generation-webui, started with `--api`. AirPlay also listens on 5000 on a Mac; its answer is not this shape.
    public static let textGenWebUI = LocalRuntime(
        id: "textgen", name: "text-generation-webui", defaultAddress: address(5000), listing: .textGenWebUI,
        manualStart: "Start text-generation-webui with --api.")

    /// GPT4All's local server, switched on in GPT4All's settings. It has no tool calling.
    public static let gpt4All = LocalRuntime(
        id: "gpt4all", name: "GPT4All", defaultAddress: address(4891), listing: .openAICompatible,
        installPaths: ["/Applications/GPT4All.app", "/Applications/gpt4all/bin/gpt4all.app"],
        manualStart: "Open GPT4All and turn on its local server.", toolsForEveryModel: .no)

    /// A server the user typed whose answer matched no runtime above: only its model list is known.
    public static let custom = LocalRuntime(
        id: "custom", name: "OpenAI-compatible server", defaultAddress: address(8080), listing: .openAICompatible,
        manualStart: "Start the server again.")

    /// The runtimes Ensemble always shows, installed or not.
    public static let known: [LocalRuntime] = [.ollama, .lmStudio]

    /// The runtimes looked for on their default addresses and shown only when one answers in its own shape. On an
    /// address several share, the first whose shape matches wins, so the generic one comes last.
    public static let detectable: [LocalRuntime] = [.vllm, .llamaCpp, .openAICompatible8080, .jan, .koboldCpp, .textGenWebUI, .gpt4All]

    /// Every runtime by its id, for reading saved servers.
    public static let all: [LocalRuntime] = known + detectable + [.mlx, .localAI, .custom]

    /// What a typed address is tried as, in order: the runtimes with their own shape first, the bare list last.
    /// llama.cpp comes before Ollama because newer llama.cpp servers also answer Ollama's `/api/tags`.
    public static let typedAddressCandidates: [LocalRuntime] = [.llamaCpp, .ollama, .lmStudio, .koboldCpp, .vllm, .textGenWebUI, .custom]

    /// The runtime whose models the engine lists under `providerID` by itself.
    public static func known(providerID: String) -> LocalRuntime? {
        (known + [.vllm]).first { $0.id == providerID }
    }

    /// The runtime saved under `id`.
    public static func named(_ id: String) -> LocalRuntime? {
        all.first { $0.id == id }
    }

    // MARK: Servers Ensemble registers

    /// The start of every provider id Ensemble writes into the engine's config. Only entries with it are ever
    /// changed or removed by Ensemble.
    public static let registeredPrefix = "ensemble-"

    /// True when the engine's provider `id` is one Ensemble registered: a server on this Mac or the user's network.
    public static func isRegisteredByEnsemble(providerID id: String) -> Bool {
        id.hasPrefix(registeredPrefix) && id.count > registeredPrefix.count
    }
}

/// One server Ensemble looks at: a runtime at an address.
public struct LocalServer: Hashable, Sendable, Identifiable {
    /// Why Ensemble looks at a server.
    public enum Origin: String, Codable, Hashable, Sendable {
        /// Ollama and LM Studio on their default addresses: always shown, installed or not.
        case known
        /// Another runtime on its default address, found by asking: shown only while it answers in its own shape.
        case detected
        /// Added by the user: saved, always shown, and registered in the engine's config.
        case added
    }

    public var runtime: LocalRuntime
    /// The server's address without `/v1`: `http://127.0.0.1:11434`.
    public var root: URL
    /// The engine's provider id for this server's models: the runtime's id when the engine finds it by itself,
    /// else `ensemble-` and a word (`ensemble-llamacpp`).
    public var id: String
    public var name: String
    public var origin: Origin

    /// A runtime at its default address, or at `root`, under the runtime's own id unless `id` is given.
    public init(_ runtime: LocalRuntime, root: URL? = nil, id: String? = nil, name: String? = nil, origin: Origin? = nil) {
        self.runtime = runtime
        self.root = root ?? runtime.defaultAddress
        self.id = id ?? runtime.id
        self.name = name.flatMap { $0.isEmpty ? nil : $0 } ?? runtime.name
        self.origin = origin ?? (LocalRuntime.known.contains(runtime) ? .known : .detected)
    }

    /// A runtime looked for on its default address: the engine's own id when the engine finds it by itself, else the
    /// id Ensemble registers it under (`ensemble-llamacpp`).
    public static func detected(_ runtime: LocalRuntime) -> LocalServer {
        LocalServer(runtime, id: runtime.foundByEngine ? runtime.id : LocalRuntime.registeredPrefix + runtime.id, origin: .detected)
    }

    /// Where the server is, or nil when its address is public (it is then never asked).
    public var reach: LocalAddress.Reach? { LocalAddress.reach(of: root) }
    /// True when the server is on this Mac. Only then is "installed" something Ensemble can check, and only then can
    /// Ensemble start it.
    public var isOnThisMac: Bool { reach == .thisMac }
    /// The port in the address, or the scheme's own.
    public var port: Int { root.port ?? (root.scheme?.lowercased() == "https" ? 443 : 80) }
    /// True when the engine lists this server's models without an entry in its config: a runtime it finds by itself,
    /// at that runtime's own address on this Mac.
    public var isFoundByEngine: Bool {
        runtime.foundByEngine && id == runtime.id && LocalServer.sameAddress(root, runtime.defaultAddress)
    }

    /// The address of one of the server's own paths (`/api/tags`).
    func url(_ path: String) -> URL {
        var text = root.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return URL(string: text + path) ?? root.appendingPathComponent(path)
    }

    /// The address the engine sends requests to: the root and `/v1`.
    public var openAIBaseURL: String { url("/v1").absoluteString }

    /// The known runtimes at their default addresses.
    public static let defaults: [LocalServer] = LocalRuntime.known.map { LocalServer($0) }

    /// The detectable runtimes at their default addresses, one group per address: the first in a group whose shape
    /// matches is the one shown.
    public static let detectionGroups: [[LocalServer]] = {
        var groups: [[LocalServer]] = []
        for runtime in LocalRuntime.detectable {
            let server = LocalServer.detected(runtime)
            if let index = groups.firstIndex(where: { sameAddress($0[0].root, server.root) }) {
                groups[index].append(server)
            } else {
                groups.append([server])
            }
        }
        return groups
    }()

    /// True when two roots are the same server: the same port, and the same host, where every spelling of this Mac's
    /// loopback (`127.0.0.1`, `localhost`, `::1`) counts as one.
    public static func sameAddress(_ a: URL, _ b: URL) -> Bool {
        func key(_ url: URL) -> String {
            let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let loopback = host == "localhost" || host == "::1" || host.hasPrefix("127.") || host == "0.0.0.0"
            let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
            return "\(loopback ? "loopback" : host):\(port)"
        }
        return key(a) == key(b)
    }
}
