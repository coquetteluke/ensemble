import Foundation

/// One server as the engine's config describes it: an OpenAI-compatible provider with its models.
public struct ProviderEntry: Hashable, Sendable {
    public struct Model: Hashable, Sendable {
        public var id: String
        public var name: String
        public var context: Int
        public var output: Int
        public var tools: Bool
        public var vision: Bool

        public init(id: String, name: String, context: Int, output: Int, tools: Bool, vision: Bool) {
            self.id = id
            self.name = name
            self.context = context
            self.output = output
            self.tools = tools
            self.vision = vision
        }
    }

    /// The provider id, starting with `ensemble-`.
    public var id: String
    public var name: String
    /// Where the engine sends requests, ending in `/v1`.
    public var baseURL: String
    public var models: [Model]

    public init(id: String, name: String, baseURL: String, models: [Model]) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.models = models
    }

    /// The context written for a model whose runtime does not say. Not a small number: the engine's own instructions
    /// take about 9k tokens, and with a limit below that it tries to compact the conversation before the first turn
    /// and the turn fails ("Compaction summary did not match the required template", seen with 8192 against the
    /// engine). A server that really runs with less fails or cuts the prompt instead, which the Local models page says.
    public static let unknownContext = 32768

    /// The entry for `server` with its chat models. A model's context is the one it runs with, else the most it
    /// supports, else `unknownContext`; it may answer with a quarter of that, at most 8192 tokens. Tool calling is
    /// written as possible unless the runtime or a test said no. A model id the server lists twice is written once, the
    /// first time: a key twice in one object is not strict JSON, and the file could not be read back.
    public init(server: LocalServer, models: [LocalModel]) {
        var seen = Set<String>()
        let chatModels = models.filter { $0.isChatModel && seen.insert($0.modelID).inserted }
        self.init(id: server.id, name: server.name, baseURL: server.openAIBaseURL, models: chatModels.map { model in
            let context = model.runningContext ?? model.trainedContext ?? Self.unknownContext
            return Model(id: model.modelID, name: model.name, context: context, output: min(8192, max(256, context / 4)),
                         tools: model.tools != .no, vision: model.vision == .yes)
        })
    }

    /// The entry as the engine's config schema has it (`Config.ProviderEncoded`).
    var json: OrderedJSON {
        var modelMembers: [OrderedJSON.Member] = []
        for model in models {
            let value: OrderedJSON = .object([
                .init(key: "name", value: .string(model.name)),
                .init(key: "limit", value: .object([.init(key: "context", value: .number(String(model.context))),
                                                     .init(key: "output", value: .number(String(model.output)))])),
                .init(key: "capabilities", value: .object([
                    .init(key: "tools", value: .bool(model.tools)),
                    .init(key: "input", value: .array(model.vision ? ["text", "image"] : ["text"])),
                    .init(key: "output", value: .array(["text"])),
                ])),
                .init(key: "cost", value: .object([.init(key: "input", value: 0), .init(key: "output", value: 0)])),
            ])
            modelMembers.append(.init(key: model.id, value: value))
        }
        return .object([
            .init(key: "name", value: .string(name)),
            .init(key: "package", value: .string(OpenCodeProviderConfig.package)),
            .init(key: "settings", value: .object([.init(key: "baseURL", value: .string(baseURL))])),
            .init(key: "models", value: .object(modelMembers)),
        ])
    }
}

/// The only code that writes the engine's config. It adds, changes and removes entries under `providers` whose id
/// starts with `ensemble-`, and nothing else: every other key stays as it was, in its place.
///
/// It refuses to touch a file it cannot write back without loss. OpenCode also reads `opencode.jsonc` next to the
/// file, which may hold comments; when that file exists, or when the file itself is not strict JSON (comments,
/// trailing commas), nothing is written and `snippet(for:)` gives the text to paste by hand.
///
/// The path is given by the caller: the app passes OpenCode's own global config file, tests a temporary one.
public struct OpenCodeProviderConfig: Sendable {
    /// What the engine loads an OpenAI-compatible provider with.
    static let package = "@opencode/ai/providers/openai-compatible"

    public enum Problem: Error, Equatable, Sendable {
        /// `opencode.jsonc` is next to the file; OpenCode reads it with comments, which cannot be kept.
        case commentedFileInUse(URL)
        /// The file is not strict JSON, so writing it back would lose something. The text says what was found.
        case notStrictJSON(URL, reason: String, line: Int)
        /// The file, or its `providers`, is not a JSON object.
        case unexpectedShape(URL)
        case unreadable(URL, String)
        case writeFailed(URL, String)
        /// The provider id does not start with `ensemble-`, so it is not Ensemble's to change.
        case notEnsemblesEntry(String)
    }

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// OpenCode's global config file: `$XDG_CONFIG_HOME/opencode/opencode.json`, else `~/.config/opencode/opencode.json`.
    public static func globalFile(environment: [String: String] = ProcessInfo.processInfo.environment,
                                  home: String = NSHomeDirectory()) -> URL {
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty || !$0.hasPrefix("/") ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".config", isDirectory: true)
        return base.appendingPathComponent("opencode", isDirectory: true).appendingPathComponent("opencode.json")
    }

    /// The file OpenCode reads with comments, next to this one.
    public var commentedFile: URL { fileURL.deletingPathExtension().appendingPathExtension("jsonc") }
    /// The copy of the file as it was before Ensemble first changed it.
    public var backupFile: URL { fileURL.appendingPathExtension("before-ensemble") }
    /// The file that is really written: `fileURL`, or what it links to when it is a symbolic link (a config kept in a
    /// dotfiles folder). The link itself stays a link.
    var writtenFile: URL { fileURL.resolvingSymlinksInPath() }

    /// The path as a person reads it, with the home folder as `~`.
    public static func shownPath(_ url: URL, home: String = NSHomeDirectory()) -> String {
        let path = url.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: Reading

    /// Ensemble's entries in the file now: provider id and the ids of its models. Empty when there is no file.
    public func ensembleEntries() throws -> [String: Set<String>] {
        guard let root = try read() else { return [:] }
        var found: [String: Set<String>] = [:]
        for member in root["providers"]?.members ?? [] where LocalRuntime.isRegisteredByEnsemble(providerID: member.key) {
            found[member.key] = Set((member.value["models"]?.members ?? []).map(\.key))
        }
        return found
    }

    /// The file's JSON, or nil when there is none. Throws when it cannot be written back without loss.
    private func read() throws -> OrderedJSON? {
        if FileManager.default.fileExists(atPath: commentedFile.path) { throw Problem.commentedFileInUse(commentedFile) }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return nil
        } catch {
            throw Problem.unreadable(fileURL, error.localizedDescription)
        }
        let root: OrderedJSON
        do {
            root = try OrderedJSON.parse(data)
        } catch let error as OrderedJSON.SyntaxError {
            throw Problem.notStrictJSON(fileURL, reason: error.reason, line: error.line)
        }
        guard root.members != nil else { throw Problem.unexpectedShape(fileURL) }
        if let providers = root["providers"], providers.members == nil { throw Problem.unexpectedShape(fileURL) }
        return root
    }

    // MARK: Writing

    /// Adds `entry` under `providers`, or replaces Ensemble's entry with the same id in its place. Returns false when
    /// the file already says the same, so nothing was written (each write makes OpenCode reload its config).
    @discardableResult
    public func apply(_ entry: ProviderEntry) throws -> Bool {
        guard LocalRuntime.isRegisteredByEnsemble(providerID: entry.id), !entry.id.contains("/"), !entry.id.contains("#") else {
            throw Problem.notEnsemblesEntry(entry.id)
        }
        let original = try read()
        let root = original ?? .object([.init(key: "$schema", value: "https://opencode.ai/config.json")])
        let providers = root["providers"] ?? .object([])
        let changed = root.setting("providers", to: providers.setting(entry.id, to: entry.json))
        return try write(changed, replacing: original)
    }

    /// Removes Ensemble's entry `id`. Returns false when it is not in the file.
    @discardableResult
    public func remove(id: String) throws -> Bool {
        guard LocalRuntime.isRegisteredByEnsemble(providerID: id) else { throw Problem.notEnsemblesEntry(id) }
        guard let original = try read(), let providers = original["providers"], providers[id] != nil else { return false }
        return try write(original.setting("providers", to: providers.removing(id)), replacing: original)
    }

    private func write(_ root: OrderedJSON, replacing original: OrderedJSON?) throws -> Bool {
        if let original, original == root { return false }
        let fm = FileManager.default
        // A link is followed: the file it points to is replaced, and the link is left as it was.
        let target = writtenFile
        let folder = target.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let existingMode = (try? fm.attributesOfItem(atPath: target.path)[.posixPermissions]) as? Int
            if original != nil, !fm.fileExists(atPath: backupFile.path) {
                // The content, not a second link to a file that is about to change.
                try fm.copyItem(at: target, to: backupFile)
            }
            // Written next to the file and moved over it, so OpenCode never reads half a file.
            let temporary = folder.appendingPathComponent(".opencode.json.ensemble-\(UUID().uuidString.prefix(8))")
            try Data(root.text().utf8).write(to: temporary)
            try fm.setAttributes([.posixPermissions: existingMode ?? 0o600], ofItemAtPath: temporary.path)
            if rename(temporary.path, target.path) != 0 {
                let reason = String(cString: strerror(errno))
                try? fm.removeItem(at: temporary)
                throw Problem.writeFailed(fileURL, reason)
            }
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem.writeFailed(fileURL, error.localizedDescription)
        }
        return true
    }

    /// The text to paste under `providers` by hand when the file cannot be edited.
    public func snippet(for entry: ProviderEntry) -> String {
        let text = OrderedJSON.object([.init(key: entry.id, value: entry.json)]).text()
        // Without the outer braces: the member itself, ready to go inside "providers": { ... }.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().dropLast(2)
        return lines.map { $0.hasPrefix("  ") ? String($0.dropFirst(2)) : String($0) }.joined(separator: "\n")
    }
}

extension OpenCodeProviderConfig.Problem {
    /// The problem in one or two sentences, for the Local models page.
    public var sentence: String {
        switch self {
        case .commentedFileInUse(let url):
            "OpenCode reads \(OpenCodeProviderConfig.shownPath(url)), which can hold comments, so Ensemble did not change its config. Paste this under \"providers\" in that file:"
        case .notStrictJSON(let url, let reason, let line):
            "\(OpenCodeProviderConfig.shownPath(url)) has \(reason) on line \(line), which Ensemble cannot keep, so it did not change the file. Paste this under \"providers\" in it:"
        case .unexpectedShape(let url):
            "\(OpenCodeProviderConfig.shownPath(url)) is not laid out the way OpenCode's config is, so Ensemble did not change it. Paste this under \"providers\" in it:"
        case .unreadable(let url, let reason):
            "Ensemble could not read \(OpenCodeProviderConfig.shownPath(url)): \(reason)"
        case .writeFailed(let url, let reason):
            "Ensemble could not write \(OpenCodeProviderConfig.shownPath(url)): \(reason)"
        case .notEnsemblesEntry(let id):
            "\(id) is not an entry Ensemble made, so it was left alone."
        }
    }

    /// True when pasting the snippet by hand is the way forward.
    public var offersSnippet: Bool {
        switch self {
        case .commentedFileInUse, .notStrictJSON, .unexpectedShape: true
        case .unreadable, .writeFailed, .notEnsemblesEntry: false
        }
    }
}
