import Foundation
import Testing
@testable import EnsembleKit

/// The only code that writes OpenCode's config, against files in a temporary folder. Never the user's real file.
@Suite struct OpenCodeProviderConfigTests {
    /// A temporary folder with `opencode.json` in it (not created), removed by `done()`.
    struct Folder {
        let url: URL
        var file: URL { url.appendingPathComponent("opencode.json") }
        var config: OpenCodeProviderConfig { OpenCodeProviderConfig(fileURL: file) }

        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("ens-opencode-config-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        func write(_ text: String, mode: Int? = nil) throws {
            try text.write(to: file, atomically: true, encoding: .utf8)
            if let mode { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path) }
        }

        func text() throws -> String { try String(contentsOf: file, encoding: .utf8) }
        func mode(_ url: URL? = nil) -> Int? {
            (try? FileManager.default.attributesOfItem(atPath: (url ?? file).path)[.posixPermissions]) as? Int
        }
        func done() { try? FileManager.default.removeItem(at: url) }
    }

    static let llamaCpp = ProviderEntry(id: "ensemble-llamacpp", name: "llama.cpp server", baseURL: "http://127.0.0.1:8080/v1", models: [
        .init(id: "../models/Llama-3.1-8B-Instruct-Q4_K_M.gguf", name: "Llama-3.1-8B-Instruct-Q4_K_M", context: 4096, output: 1024, tools: true, vision: false),
    ])
    static let studio = ProviderEntry(id: "ensemble-studio", name: "Studio", baseURL: "http://192.168.1.20:1234/v1", models: [
        .init(id: "google/gemma-4-12b", name: "Gemma 4 12B", context: 16384, output: 4096, tools: true, vision: true),
        .init(id: "qwen3-4b-mlx", name: "Qwen3 4B", context: 8192, output: 2048, tools: false, vision: false),
    ])

    /// A hand-written config with keys of every kind, numbers written oddly, and a provider that is not Ensemble's.
    static let usersOwn = """
    {
      "$schema": "https://opencode.ai/config.json",
      "model": "anthropic/claude-sonnet-4-5",
      "theme": "tokyonight",
      "share": "disabled",
      "providers": {
        "mock": {
          "name": "Mock LLM",
          "package": "@opencode/ai/providers/openai-compatible",
          "settings": { "baseURL": "http://127.0.0.1:9999/v1", "apiKey": "mock", "timeout": 600000 },
          "models": { "mock-1": { "limit": { "context": 1.28e5, "output": 4096.0 } } }
        },
        "ollama": { "settings": { "baseURL": "http://192.168.1.20:11434/v1" } }
      },
      "mcp": { "files": { "type": "local", "command": ["npx", "-y", "@scope/files"], "enabled": false } },
      "tools": { "write": true, "bash": null },
      "instructions": ["CONTRIBUTING.md", "docs/\\u00e9t\\u00e9.md"],
      "zeroes": [0, -0.5, 1E-7]
    }
    """

    // MARK: Writing

    @Test func aMissingFileIsMadeWithTheEntryAlone() throws {
        let folder = try Folder()
        defer { folder.done() }
        // The folder may not exist yet either.
        let nested = OpenCodeProviderConfig(fileURL: folder.url.appendingPathComponent("opencode/opencode.json"))
        #expect(try nested.apply(Self.llamaCpp))
        let data = try Data(contentsOf: nested.fileURL)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["$schema"] as? String == "https://opencode.ai/config.json")
        let providers = try #require(json["providers"] as? [String: Any])
        #expect(Array(providers.keys) == ["ensemble-llamacpp"])
        let entry = try #require(providers["ensemble-llamacpp"] as? [String: Any])
        #expect(entry["name"] as? String == "llama.cpp server")
        #expect(entry["package"] as? String == "@opencode/ai/providers/openai-compatible")
        #expect((entry["settings"] as? [String: Any])?["baseURL"] as? String == "http://127.0.0.1:8080/v1")
        // No key is written: a local server needs none, and Ensemble keeps none.
        #expect((entry["settings"] as? [String: Any])?["apiKey"] == nil)
        let model = try #require((entry["models"] as? [String: Any])?["../models/Llama-3.1-8B-Instruct-Q4_K_M.gguf"] as? [String: Any])
        #expect(model["name"] as? String == "Llama-3.1-8B-Instruct-Q4_K_M")
        #expect((model["limit"] as? [String: Any])?["context"] as? Int == 4096)
        #expect((model["limit"] as? [String: Any])?["output"] as? Int == 1024)
        #expect((model["capabilities"] as? [String: Any])?["tools"] as? Bool == true)
        #expect((model["capabilities"] as? [String: Any])?["input"] as? [String] == ["text"])
        #expect((model["cost"] as? [String: Any])?["input"] as? Int == 0)
        // Only the user may read it, and the folder it made.
        #expect(folder.mode(nested.fileURL) == 0o600)
        #expect(folder.mode(nested.fileURL.deletingLastPathComponent()) == 0o700)
        // No copy of a file that was not there.
        #expect(!FileManager.default.fileExists(atPath: nested.backupFile.path))
    }

    @Test func everythingElseInTheFileStaysAsItWasAndWhereItWas() throws {
        let folder = try Folder()
        defer { folder.done() }
        try folder.write(Self.usersOwn, mode: 0o644)
        let before = try OrderedJSON.parse(Data(Self.usersOwn.utf8))

        #expect(try folder.config.apply(Self.llamaCpp))
        let after = try OrderedJSON.parse(Data(try folder.text().utf8))
        // Every top-level key, in its order; numbers keep their exact text; escapes keep their meaning.
        #expect(after.members?.map(\.key) == before.members?.map(\.key))
        for member in before.members ?? [] where member.key != "providers" {
            #expect(after[member.key] == member.value, "\(member.key)")
        }
        let text = try folder.text()
        for kept in ["1.28e5", "4096.0", "-0.5", "1E-7", "\"bash\": null", "docs/été.md"] {
            #expect(text.contains(kept), "\(kept)")
        }
        // The other providers are untouched and keep their place; Ensemble's comes after them.
        #expect(after["providers"]?.members?.map(\.key) == ["mock", "ollama", "ensemble-llamacpp"])
        #expect(after["providers"]?["mock"] == before["providers"]?["mock"])
        #expect(after["providers"]?["ollama"] == before["providers"]?["ollama"])
        // The file keeps its mode, and the first change leaves a copy of what was there.
        #expect(folder.mode() == 0o644)
        #expect(try String(contentsOf: folder.config.backupFile, encoding: .utf8) == Self.usersOwn)
    }

    @Test func anEntryIsReplacedInItsPlaceAndOnlyWhenItChanged() throws {
        let folder = try Folder()
        defer { folder.done() }
        try folder.write(Self.usersOwn)
        #expect(try folder.config.apply(Self.llamaCpp))
        #expect(try folder.config.apply(Self.studio))
        let written = try folder.text()
        let modified = try FileManager.default.attributesOfItem(atPath: folder.file.path)[.modificationDate] as? Date

        // The same entry again changes nothing: each write makes OpenCode read its config again.
        #expect(try !folder.config.apply(Self.llamaCpp))
        #expect(try folder.text() == written)
        #expect(try FileManager.default.attributesOfItem(atPath: folder.file.path)[.modificationDate] as? Date == modified)

        var changed = Self.llamaCpp
        changed.models.append(.init(id: "second", name: "Second", context: 8192, output: 2048, tools: false, vision: false))
        #expect(try folder.config.apply(changed))
        let providers = try OrderedJSON.parse(Data(try folder.text().utf8))["providers"]
        #expect(providers?.members?.map(\.key) == ["mock", "ollama", "ensemble-llamacpp", "ensemble-studio"])
        #expect(providers?["ensemble-llamacpp"]?["models"]?.members?.map(\.key) == ["../models/Llama-3.1-8B-Instruct-Q4_K_M.gguf", "second"])
        #expect(try folder.config.ensembleEntries() == [
            "ensemble-llamacpp": ["../models/Llama-3.1-8B-Instruct-Q4_K_M.gguf", "second"],
            "ensemble-studio": ["google/gemma-4-12b", "qwen3-4b-mlx"],
        ])
        // The copy is of the file before Ensemble's first change, and is not overwritten later.
        #expect(try String(contentsOf: folder.config.backupFile, encoding: .utf8) == Self.usersOwn)
    }

    @Test func aConfigThatIsALinkStaysALinkAndTheFileItPointsToChanges() throws {
        // A config kept in a dotfiles folder and linked into ~/.config/opencode.
        let dotfiles = try Folder()
        defer { dotfiles.done() }
        let folder = try Folder()
        defer { folder.done() }
        try dotfiles.write(Self.usersOwn, mode: 0o640)
        try FileManager.default.createSymbolicLink(at: folder.file, withDestinationURL: dotfiles.file)

        #expect(try folder.config.apply(Self.llamaCpp))
        let type = try FileManager.default.attributesOfItem(atPath: folder.file.path)[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink, "the link was replaced by a file")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: folder.file.path) == dotfiles.file.path)
        // The entry is in the file the link points to, which keeps its mode.
        #expect(try folder.config.ensembleEntries().keys.sorted() == ["ensemble-llamacpp"])
        #expect(try OrderedJSON.parse(Data(try dotfiles.text().utf8))["providers"]?["ensemble-llamacpp"] != nil)
        #expect(dotfiles.mode() == 0o640)
        // The copy holds what the file said before, not a second link to the changed file.
        let backup = folder.config.backupFile
        #expect(try FileManager.default.attributesOfItem(atPath: backup.path)[.type] as? FileAttributeType == .typeRegular)
        #expect(try String(contentsOf: backup, encoding: .utf8) == Self.usersOwn)

        #expect(try folder.config.remove(id: "ensemble-llamacpp"))
        #expect(try FileManager.default.attributesOfItem(atPath: folder.file.path)[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try OrderedJSON.parse(Data(try dotfiles.text().utf8))["providers"]?["ensemble-llamacpp"] == nil)
    }

    @Test func onlyEnsemblesOwnEntriesAreRemoved() throws {
        let folder = try Folder()
        defer { folder.done() }
        try folder.write(Self.usersOwn)
        try folder.config.apply(Self.llamaCpp)
        try folder.config.apply(Self.studio)

        #expect(try folder.config.remove(id: "ensemble-llamacpp"))
        #expect(try !folder.config.remove(id: "ensemble-llamacpp"))
        let providers = try OrderedJSON.parse(Data(try folder.text().utf8))["providers"]
        #expect(providers?.members?.map(\.key) == ["mock", "ollama", "ensemble-studio"])

        // A provider that is not Ensemble's is never touched, whatever is asked.
        for id in ["mock", "ollama", "ensemble-", "ensemble"] {
            #expect(throws: OpenCodeProviderConfig.Problem.notEnsemblesEntry(id)) { try folder.config.remove(id: id) }
        }
        let foreign = ProviderEntry(id: "mock", name: "Mock", baseURL: "http://127.0.0.1:1/v1", models: [])
        #expect(throws: OpenCodeProviderConfig.Problem.notEnsemblesEntry("mock")) { try folder.config.apply(foreign) }
        let slash = ProviderEntry(id: "ensemble-a/b", name: "A", baseURL: "http://127.0.0.1:1/v1", models: [])
        #expect(throws: OpenCodeProviderConfig.Problem.notEnsemblesEntry("ensemble-a/b")) { try folder.config.apply(slash) }
        #expect(try OrderedJSON.parse(Data(try folder.text().utf8))["providers"]?["mock"] != nil)

        // Removing the last one leaves an empty providers object, and everything else.
        #expect(try folder.config.remove(id: "ensemble-studio"))
        let root = try OrderedJSON.parse(Data(try folder.text().utf8))
        #expect(root["providers"]?.members?.map(\.key) == ["mock", "ollama"])
        #expect(root["model"] == .string("anthropic/claude-sonnet-4-5"))
    }

    // MARK: Refusing

    @Test func aFileWithCommentsOrAnythingElseThatWouldBeLostIsLeftAlone() throws {
        let cases: [(String, String, Int)] = [
            ("{\n  // the model\n  \"model\": \"x\"\n}", "a comment", 2),
            ("{\n  \"model\": \"x\", /* why */\n  \"theme\": \"y\"\n}", "a comment", 2),
            ("{\n  \"model\": \"x\",\n}", "a comma before }", 3),
            ("{\n  \"tools\": [1, 2,]\n}", "a comma before ]", 2),
            ("{\n  \"model\": \"x\",\n  \"model\": \"y\"\n}", "the key \"model\" twice in one object", 3),
            ("\u{FEFF}{}", "the file starts with a byte order mark", 1),
            ("{\"model\": 'x'}", "unexpected text", 1),
            ("{} {}", "text after the end of the JSON", 1),
        ]
        for (text, reason, line) in cases {
            let folder = try Folder()
            defer { folder.done() }
            try folder.write(text)
            #expect(throws: OpenCodeProviderConfig.Problem.notStrictJSON(folder.file, reason: reason, line: line), "\(text)") {
                try folder.config.apply(Self.llamaCpp)
            }
            #expect(throws: OpenCodeProviderConfig.Problem.self) { try folder.config.remove(id: "ensemble-llamacpp") }
            #expect(try Data(contentsOf: folder.file) == Data(text.utf8), "the file was changed: \(text)")
            #expect(!FileManager.default.fileExists(atPath: folder.config.backupFile.path))
        }
    }

    @Test func aCommentedFileNextToItStopsEveryChange() throws {
        let folder = try Folder()
        defer { folder.done() }
        try folder.write("{}")
        try "{ // OpenCode reads this one too\n}".write(to: folder.config.commentedFile, atomically: true, encoding: .utf8)
        #expect(folder.config.commentedFile.lastPathComponent == "opencode.jsonc")
        #expect(throws: OpenCodeProviderConfig.Problem.commentedFileInUse(folder.config.commentedFile)) { try folder.config.apply(Self.llamaCpp) }
        #expect(throws: OpenCodeProviderConfig.Problem.commentedFileInUse(folder.config.commentedFile)) { try folder.config.ensembleEntries() }
        #expect(try folder.text() == "{}")
    }

    @Test func aFileOfAnotherShapeIsLeftAlone() throws {
        for text in ["[]", "\"text\"", "{\"providers\": []}", "{\"providers\": \"none\"}"] {
            let folder = try Folder()
            defer { folder.done() }
            try folder.write(text)
            #expect(throws: OpenCodeProviderConfig.Problem.unexpectedShape(folder.file), "\(text)") { try folder.config.apply(Self.llamaCpp) }
            #expect(try folder.text() == text)
        }
    }

    @Test func theProblemsSayWhatToDo() throws {
        let file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/opencode/opencode.json")
        let comments = OpenCodeProviderConfig.Problem.notStrictJSON(file, reason: "a comment", line: 4)
        #expect(comments.sentence == "~/.config/opencode/opencode.json has a comment on line 4, which Ensemble cannot keep, so it did not change the file. Paste this under \"providers\" in it:")
        #expect(comments.offersSnippet)
        let jsonc = OpenCodeProviderConfig.Problem.commentedFileInUse(file.deletingPathExtension().appendingPathExtension("jsonc"))
        #expect(jsonc.sentence.hasPrefix("OpenCode reads ~/.config/opencode/opencode.jsonc, which can hold comments"))
        #expect(jsonc.offersSnippet)
        #expect(!OpenCodeProviderConfig.Problem.writeFailed(file, "Permission denied").offersSnippet)
        #expect(OpenCodeProviderConfig.shownPath(URL(fileURLWithPath: "/etc/opencode.json")) == "/etc/opencode.json")
    }

    @Test func theSnippetIsTheEntryReadyToGoUnderProviders() throws {
        let config = OpenCodeProviderConfig(fileURL: URL(fileURLWithPath: "/nonexistent/opencode.json"))
        let snippet = config.snippet(for: Self.studio)
        #expect(snippet.hasPrefix("\"ensemble-studio\": {"))
        #expect(!snippet.hasSuffix("\n"))
        // Pasted inside "providers": { ... } it is the same entry the file would get.
        let pasted = try OrderedJSON.parse(Data("{\"providers\": {\n\(snippet)\n}}".utf8))
        #expect(pasted["providers"]?["ensemble-studio"] == Self.studio.json)
    }

    @Test func theGlobalFileIsOpenCodesOwn() {
        #expect(OpenCodeProviderConfig.globalFile(environment: [:], home: "/Users/me").path == "/Users/me/.config/opencode/opencode.json")
        #expect(OpenCodeProviderConfig.globalFile(environment: ["XDG_CONFIG_HOME": "/tmp/cfg"], home: "/Users/me").path == "/tmp/cfg/opencode/opencode.json")
        // A relative or empty setting is ignored, as the XDG rules say.
        #expect(OpenCodeProviderConfig.globalFile(environment: ["XDG_CONFIG_HOME": "cfg"], home: "/Users/me").path == "/Users/me/.config/opencode/opencode.json")
        #expect(OpenCodeProviderConfig.globalFile(environment: ["XDG_CONFIG_HOME": ""], home: "/Users/me").path == "/Users/me/.config/opencode/opencode.json")
    }

    // MARK: The entry

    @Test func anEntryIsMadeFromWhatTheServerSays() {
        let server = LocalServer(.lmStudio, root: URL(string: "http://192.168.1.20:1234")!, id: "ensemble-studio", name: "Studio", origin: .added)
        let models = [
            LocalModel(serverID: "ensemble-studio", modelID: "google/gemma-4-12b", name: "Gemma 4 12B", trainedContext: 131_072, runningContext: 16384,
                       tools: .yes, vision: .yes),
            LocalModel(serverID: "ensemble-studio", modelID: "qwen3-4b-mlx", name: "Qwen3 4B", trainedContext: 40960, tools: .no),
            LocalModel(serverID: "ensemble-studio", modelID: "bare", tools: .unknown),
            LocalModel(serverID: "ensemble-studio", modelID: "nomic-embed", isChatModel: false),
        ]
        let entry = ProviderEntry(server: server, models: models)
        #expect(entry.id == "ensemble-studio")
        #expect(entry.name == "Studio")
        #expect(entry.baseURL == "http://192.168.1.20:1234/v1")
        // Embedding models are left out; the context is the running one, else the trained one, else 32k: with less the
        // engine cannot fit its own instructions and fails the first turn.
        #expect(entry.models.map(\.id) == ["google/gemma-4-12b", "qwen3-4b-mlx", "bare"])
        #expect(entry.models.map(\.context) == [16384, 40960, 32768])
        #expect(entry.models.map(\.output) == [4096, 8192, 8192])
        // Unknown tool calling is written as possible; only a clear no is written as no.
        #expect(entry.models.map(\.tools) == [true, false, true])
        #expect(entry.models.map(\.vision) == [true, false, false])
    }
}

/// The JSON reader and writer under the config writer.
@Suite struct OrderedJSONTests {
    @Test func readsAndWritesBackWhatItRead() throws {
        let text = #"{"b":1,"a":[true,false,null,"x\"y\\z\n\u0001"],"n":-12.50e+3,"o":{},"e":[],"u":"\ud83d\ude00 caf\u00e9"}"#
        let value = try OrderedJSON.parse(Data(text.utf8))
        #expect(value.members?.map(\.key) == ["b", "a", "n", "o", "e", "u"])
        #expect(value["n"] == .number("-12.50e+3"))
        #expect(value["u"] == .string("😀 café"))
        // Written with two spaces per level, then read again: the same value.
        let written = value.text()
        #expect(written.hasSuffix("}\n"))
        #expect(try OrderedJSON.parse(Data(written.utf8)) == value)
        #expect(written.contains("\"n\": -12.50e+3"))
        #expect(written.contains(#""x\"y\\z\n\u0001""#))
        // Foundation reads what it writes.
        #expect((try? JSONSerialization.jsonObject(with: Data(written.utf8))) != nil)
    }

    @Test func refusesWhatIsNotStrictJSON() {
        for text in ["", "{", "{\"a\" 1}", "{\"a\":1 \"b\":2}", "[1 2]", "01", "1.", "-", "\"\\x\"", "\"a\nb\"", "{a:1}", "nul", "\"\\ud83d\""] {
            #expect(throws: OrderedJSON.SyntaxError.self, "\(text)") { try OrderedJSON.parse(Data(text.utf8)) }
        }
        #expect(throws: OrderedJSON.SyntaxError(reason: "nested too deeply", line: 1)) { try OrderedJSON.parse(Data(String(repeating: "[", count: 100).utf8)) }
        // As deep as it reads.
        let deep = String(repeating: "[", count: 64) + String(repeating: "]", count: 64)
        #expect((try? OrderedJSON.parse(Data(deep.utf8))) != nil)
        #expect(throws: OrderedJSON.SyntaxError.self) { try OrderedJSON.parse(Data([0x22, 0xFF, 0x22])) }
    }

    @Test func setsAndRemovesMembersInPlace() {
        let value: OrderedJSON = .object([.init(key: "a", value: 1), .init(key: "b", value: 2)])
        #expect(value.setting("a", to: 3).members?.map(\.key) == ["a", "b"])
        #expect(value.setting("a", to: 3)["a"] == .number("3"))
        #expect(value.setting("c", to: true).members?.map(\.key) == ["a", "b", "c"])
        #expect(value.removing("a").members?.map(\.key) == ["b"])
        #expect(OrderedJSON.array([]).setting("a", to: 1) == .array([]))
    }
}
