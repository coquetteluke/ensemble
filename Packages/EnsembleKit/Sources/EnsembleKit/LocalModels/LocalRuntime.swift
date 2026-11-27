import Foundation

// Programs that run models on this Mac (Ollama, LM Studio) and what Ensemble knows about each before looking for it.
//
// The engine (OpenCode 2.3) finds Ollama and LM Studio by itself on their default addresses and lists their models
// under the provider ids `ollama` and `lmstudio`. Ensemble asks the same programs directly for what the engine does
// not pass on: whether the program answers at all, each model's size, whether it is loaded, and the context it really
// runs with. A runtime's `id` is the engine's provider id, so a model here and a model in the engine's list are the
// same model when their `ModelRef` matches.

/// A kind of program that serves models over HTTP on this Mac or the user's network.
public struct LocalRuntime: Hashable, Sendable, Identifiable {
    /// How a runtime lists its models. It decides which requests `LocalRuntimeProbe` sends.
    public enum Listing: String, Codable, Hashable, Sendable {
        /// Ollama's own API: `GET /api/tags`, `/api/ps`, `/api/version` and `POST /api/show`.
        case ollama
        /// LM Studio's REST API: `GET /api/v1/models`, and `/api/v0/models` on versions before it.
        case lmStudio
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

    /// The engine's provider id for this runtime's models: `ollama`, `lmstudio`.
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

    public init(id: String, name: String, defaultAddress: URL, listing: Listing, foundByEngine: Bool = false,
                installPaths: [String] = [], startMethods: [Start] = [], manualStart: String? = nil, downloadPage: URL? = nil) {
        self.id = id
        self.name = name
        self.defaultAddress = defaultAddress
        self.listing = listing
        self.foundByEngine = foundByEngine
        self.installPaths = installPaths
        self.startMethods = startMethods
        self.manualStart = manualStart ?? "Start \(name) yourself."
        self.downloadPage = downloadPage
    }

    /// Ollama. Its menu bar app runs the server; without the app, `ollama serve` is the server.
    public static let ollama = LocalRuntime(
        id: "ollama", name: "Ollama", defaultAddress: URL(string: "http://127.0.0.1:11434")!, listing: .ollama, foundByEngine: true,
        installPaths: ["/Applications/Ollama.app", "~/Applications/Ollama.app", "/usr/local/bin/ollama", "/opt/homebrew/bin/ollama"],
        startMethods: [.openApp(path: "/Applications/Ollama.app"), .openApp(path: "~/Applications/Ollama.app"),
                       .server(path: "/usr/local/bin/ollama", arguments: ["serve"]),
                       .server(path: "/opt/homebrew/bin/ollama", arguments: ["serve"])],
        manualStart: "Open Ollama.", downloadPage: URL(string: "https://ollama.com/download"))

    /// LM Studio. Opening its app does not start the server; its command line tool does (`lms server start`).
    public static let lmStudio = LocalRuntime(
        id: "lmstudio", name: "LM Studio", defaultAddress: URL(string: "http://127.0.0.1:1234")!, listing: .lmStudio, foundByEngine: true,
        installPaths: ["/Applications/LM Studio.app", "~/Applications/LM Studio.app", "~/.lmstudio/bin/lms"],
        startMethods: [.command(path: "~/.lmstudio/bin/lms", arguments: ["server", "start"])],
        manualStart: "Open LM Studio and start its local server.", downloadPage: URL(string: "https://lmstudio.ai"))

    /// The runtimes Ensemble looks for on its own.
    public static let known: [LocalRuntime] = [.ollama, .lmStudio]

    /// The runtime whose models the engine lists under `providerID`.
    public static func known(providerID: String) -> LocalRuntime? {
        known.first { $0.id == providerID }
    }
}

/// One server Ensemble looks at: a runtime at an address.
public struct LocalServer: Hashable, Sendable, Identifiable {
    public var runtime: LocalRuntime
    /// The server's address without `/v1`: `http://127.0.0.1:11434`.
    public var root: URL

    /// The engine's provider id for this server's models.
    public var id: String { runtime.id }
    public var name: String { runtime.name }

    /// A runtime at its default address, or at `root`.
    public init(_ runtime: LocalRuntime, root: URL? = nil) {
        self.runtime = runtime
        self.root = root ?? runtime.defaultAddress
    }

    /// Where the server is, or nil when its address is public (it is then never asked).
    public var reach: LocalAddress.Reach? { LocalAddress.reach(of: root) }
    /// True when the server is on this Mac. Only then is "installed" something Ensemble can check, and only then can
    /// Ensemble start it.
    public var isOnThisMac: Bool { reach == .thisMac }
    /// The port in the address, or the scheme's own.
    public var port: Int { root.port ?? (root.scheme?.lowercased() == "https" ? 443 : 80) }

    /// The address of one of the server's own paths (`/api/tags`).
    func url(_ path: String) -> URL {
        var text = root.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return URL(string: text + path) ?? root.appendingPathComponent(path)
    }

    /// The known runtimes at their default addresses.
    public static let defaults: [LocalServer] = LocalRuntime.known.map { LocalServer($0) }
}
