import Foundation

// What the model picker and Settings > Local models say about local runtimes and their models, in words. Pure
// functions of what `LocalModelsCenter` holds, so every sentence is tested without a view.

public enum LocalModelText {
    /// About how much context an agent needs: the engine's own instructions and tool list take about 9k tokens before
    /// any work starts, so a smaller window cuts them off on the first turn.
    public static let agentContext = 16_000

    /// A model takes at least this share of the Mac's memory before Settings says so.
    static let memoryHintShare = 0.5

    // MARK: Numbers

    /// Context sizes the way runtimes name them: 8192 is "8k", 32768 "32k", 131072 "128k". Other sizes as
    /// `Format.tokens` writes them.
    public static func tokens(_ count: Int) -> String {
        if count >= 1_048_576, count % 1_048_576 == 0 { return "\(count / 1_048_576)M" }
        if count >= 1024, count % 1024 == 0 { return "\(count / 1024)k" }
        return Format.tokens(count)
    }

    /// A size on disk as Finder writes it: "4.7 GB", "850 MB".
    public static func size(_ bytes: Int64) -> String {
        let value = Double(max(0, bytes))
        if value >= 999_500_000 { return trimmed(value / 1_000_000_000) + " GB" }
        return "\(Int((value / 1_000_000).rounded())) MB"
    }

    /// The Mac's memory the way Apple names it: 17179869184 bytes is "16 GB".
    public static func memory(_ bytes: UInt64) -> String {
        "\(Int((Double(bytes) / 1_073_741_824).rounded())) GB"
    }

    private static func trimmed(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded))" : String(format: "%.1f", rounded)
    }

    // MARK: A model

    /// Parameters, quantization and size on disk, as far as the runtime says: "7.6B, Q4_K_M, 4.7 GB".
    public static func facts(_ model: LocalModel) -> String? {
        let parts = [model.parameterSize, model.quantization, model.sizeBytes.map(size)].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// The context the model runs with, else the most it supports.
    public static func shownContext(_ model: LocalModel) -> Int? {
        model.runningContext ?? model.trainedContext
    }

    /// "8k of 32k" when the model runs with less than it supports, else the one number.
    public static func context(_ model: LocalModel) -> String? {
        if let running = model.runningContext, let trained = model.trainedContext, running < trained {
            return "\(tokens(running)) of \(tokens(trained))"
        }
        return shownContext(model).map(tokens)
    }

    /// The context the model runs with, when it is known and too small for an agent.
    public static func tooSmallContext(_ model: LocalModel) -> Int? {
        guard let context = shownContext(model), context > 0, context < agentContext else { return nil }
        return context
    }

    /// Where the context is raised, for a runtime.
    public static func contextAdvice(_ runtime: LocalRuntime) -> String {
        switch runtime.listing {
        case .ollama: "Agents need about 16k: raise Context length in \(runtime.name)'s settings."
        case .lmStudio: "Agents need about 16k: raise the model's context length in \(runtime.name)."
        case .llamaCpp: "Agents need about 16k: start llama-server with a larger --ctx-size."
        case .koboldCpp: "Agents need about 16k: start KoboldCpp with a larger --contextsize."
        case .vllm: "Agents need about 16k: start vLLM with a larger --max-model-len."
        case .textGenWebUI: "Agents need about 16k: load the model with a larger context length in text-generation-webui."
        case .openAICompatible: "Agents need about 16k: raise the context length in \(runtime.name)."
        }
    }

    /// Settings: the sentence for a runtime that loads every model with too small a context ("Ollama runs models with
    /// a context of 8k tokens. Agents need about 16k: raise Context length in Ollama's settings."). Nil when it does not.
    public static func runtimeContextSentence(_ status: LocalServerStatus) -> String? {
        guard status.isRunning, let context = status.defaultContext, context > 0, context < agentContext else { return nil }
        return "\(status.server.name) runs models with a context of \(tokens(context)) tokens. \(contextAdvice(status.server.runtime))"
    }

    /// Settings: the sentence for one model whose context is too small, unless the runtime's sentence already says it.
    /// Never for a model that cannot hold a conversation (an embedding model): no context makes it usable.
    public static func modelContextSentence(_ model: LocalModel, in status: LocalServerStatus) -> String? {
        guard model.isChatModel, let context = tooSmallContext(model) else { return nil }
        if runtimeContextSentence(status) != nil, model.runningContext == status.defaultContext { return nil }
        let verb = model.loaded ? "Loaded with" : "Runs with"
        return "\(verb) a context of \(tokens(context)) tokens. \(contextAdvice(status.server.runtime))"
    }

    /// Settings: a line when the model takes about half of this Mac's memory or more. Nil below that.
    public static func memoryHint(sizeBytes: Int64?, physicalMemory: UInt64) -> String? {
        guard let sizeBytes, sizeBytes > 0, physicalMemory > 0 else { return nil }
        let share = Double(sizeBytes) / Double(physicalMemory)
        guard share >= memoryHintShare else { return nil }
        if share >= 1 {
            return "Larger than this Mac's \(memory(physicalMemory)) of memory, so it may not load."
        }
        return "Takes \(size(sizeBytes)) of this Mac's \(memory(physicalMemory)) of memory. Other apps may slow down while it is loaded."
    }

    /// Settings: why a model is greyed out, as a sentence. Nil for a model a session can use. `remembered` is true for a
    /// model only the engine lists: it keeps a stopped runtime's last list, so the model may be gone.
    public static func problemSentence(_ problem: LocalModelProblem?, runtime: String, remembered: Bool = false) -> String? {
        switch problem {
        case nil: nil
        case .runtimeNotRunning where remembered:
            "The engine remembers it from when \(runtime) last ran. Start \(runtime) to see whether it still has it."
        case .noToolCalling: "Sessions and rooms cannot use it: agents need tool calling."
        case .notAChatModel: "Not a chat model, so sessions cannot use it."
        case .notListedByEngine: "Not listed by the engine yet. It looks for new models every 30 seconds."
        case .removedFromRuntime: "The engine still lists it, but \(runtime) no longer has it."
        case .runtimeNotRunning: "Start \(runtime) to use it."
        case .serverNotAdded: "OpenCode does not know this server yet. Add it to OpenCode's config to use its models."
        case .notInConfig: "\(runtime) has it, and its entry in OpenCode's config does not list it yet. Update the entry to use it."
        }
    }

    // MARK: A runtime

    /// The server's address without the scheme: "127.0.0.1:11434".
    public static func address(_ server: LocalServer) -> String {
        guard let host = server.root.host() else { return server.root.absoluteString }
        let shown = host.contains(":") ? "[\(host)]" : host
        return "\(shown):\(server.port)"
    }

    /// What is true about a server, in one line: "Running, version 0.40.17", "Installed, not running".
    public static func status(_ status: LocalServerStatus) -> String {
        switch status.state {
        case .running(let version):
            version.map { "Running, version \($0)" } ?? "Running"
        case .notRunning:
            // Only a runtime Ensemble knows on this Mac can be checked for being installed.
            status.server.isOnThisMac && status.server.origin != .added ? "Installed, not running" : "Not answering"
        case .notInstalled:
            "Not installed"
        case .otherProgram(let name):
            name.map { "Another program (\($0)) is using port \(status.server.port)" }
                ?? "Another program is using port \(status.server.port)"
        case .addressNotAllowed:
            "Not asked: the address is not on this Mac or a private network"
        case .needsKey:
            "Asks for a key, which Ensemble cannot send to local servers yet"
        case .blockedByTransportSecurity:
            "macOS blocked the request: plain HTTP to this name is not allowed"
        }
    }

    /// The download page's name for a button: "ollama.com", "lmstudio.ai".
    public static func downloadSite(_ runtime: LocalRuntime) -> String? {
        guard let host = runtime.downloadPage?.host() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Settings: what to do when a running runtime has no chat models yet. `hasOtherModels` is true when it lists
    /// models that cannot hold a conversation (an embedding model, which LM Studio comes with): they are shown below,
    /// so the sentence must not say there are none.
    public static func noModelsSentence(_ runtime: LocalRuntime, hasOtherModels: Bool = false) -> String {
        let none = hasOtherModels ? "no chat models" : "no models"
        return switch runtime.listing {
        case .ollama: "\(runtime.name) has \(none) yet. Download one in a terminal, for example:"
        case .lmStudio: "\(runtime.name) has \(none) yet. Download one in \(runtime.name)'s Discover tab."
        case .llamaCpp, .koboldCpp, .vllm, .textGenWebUI, .openAICompatible: "\(runtime.name) lists \(none)."
        }
    }

    /// The example command `noModelsSentence` ends with, for runtimes that take one.
    public static func noModelsCommand(_ runtime: LocalRuntime) -> String? {
        runtime.listing == .ollama ? "ollama pull qwen2.5-coder:7b" : nil
    }

    // MARK: Servers in OpenCode's config

    /// Where Ensemble writes servers when the center does not say: OpenCode's global config file.
    public static let defaultConfigPath = "~/.config/opencode/opencode.json"

    /// Help for the button that adds a found runtime to OpenCode's config.
    public static func addHelp(configPath: String?) -> String {
        "Adds an entry for this server to OpenCode's config file, \(configPath ?? defaultConfigPath), so sessions can use its models."
    }

    /// Help for the button that writes an added server's entry again.
    public static func updateHelp(configPath: String?) -> String {
        "Writes this server's entry in OpenCode's config file, \(configPath ?? defaultConfigPath), again with the models it serves now."
    }

    /// Help for the button that removes an added server. `hasEntry` is false for a server whose entry was never
    /// written: then there is nothing in the file to remove.
    public static func removeHelp(configPath: String?, hasEntry: Bool = true) -> String {
        hasEntry ? "Forgets this server and removes its entry from OpenCode's config file, \(configPath ?? defaultConfigPath)."
            : "Forgets this server. OpenCode's config file, \(configPath ?? defaultConfigPath), has no entry for it."
    }

    /// Help for the button of the form that adds a server by its address.
    public static func addServerHelp(configPath: String?) -> String {
        "Asks the server for its models, then adds an entry for it to OpenCode's config file, \(configPath ?? defaultConfigPath)."
    }

    /// The line under a runtime found on its usual port that OpenCode does not know yet.
    public static let foundSentence = "Found on its usual port. OpenCode uses its models once it is in OpenCode's config."

    /// The line under an added server whose entry no longer lists what it serves.
    public static func outOfDateSentence(_ server: LocalServer) -> String {
        "The entry in OpenCode's config does not list the models \(server.name) serves now."
    }

    /// Settings: a model whose server does not say its context, on a server Ensemble writes into OpenCode's config.
    public static var unknownContextSentence: String {
        "The server does not say its context, so OpenCode is told \(tokens(ProviderEntry.unknownContext)). If it runs with less, turns fail or lose text."
    }

    /// The footer of the form that adds a server.
    public static let addServerFooter = "A server on this Mac, a private network or Tailscale that lists its models at /v1/models. Servers that ask for a key cannot be added yet."

    /// Which other runtimes are looked for, for the same footer.
    public static let lookedForSentence = "Ensemble also looks for llama.cpp, MLX, LocalAI, Jan, KoboldCpp, text-generation-webui, GPT4All and vLLM on their usual ports, and shows one here while it runs."

    // MARK: Asking a model

    /// Help for "Test tool calling".
    public static func toolTestHelp(_ server: LocalServer) -> String {
        "Sends one short request with a test tool straight to \(server.name), which loads the model. The answer is kept."
    }

    /// What a kept tool calling test found, in a line.
    public static func toolTestLine(_ test: SavedToolTest) -> String {
        "Tested: \(test.detail)"
    }

    /// The label of the button that asks Ollama for a copy with a larger context.
    public static var copyButton: String { "Make a copy with a \(tokens(LocalModelsCenter.copyContext)) context" }

    /// Help for that button.
    public static func copyHelp(_ model: LocalModel) -> String {
        "Asks Ollama to make \(LocalModelsCenter.copyName(for: model.modelID)) from the same weights with a \(tokens(LocalModelsCenter.copyContext)) context. Nothing is downloaded."
    }
}
