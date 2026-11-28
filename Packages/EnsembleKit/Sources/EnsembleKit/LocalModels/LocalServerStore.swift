import Foundation
import Observation

/// A server the user added, as saved. Never a key: servers that ask for one cannot be added yet.
public struct SavedLocalServer: Codable, Hashable, Sendable, Identifiable {
    /// The engine's provider id, `ensemble-` and a word.
    public var id: String
    public var name: String
    /// `LocalRuntime.id` of what answered there.
    public var runtime: String
    /// The server's root, without `/v1`.
    public var root: String

    public init(id: String, name: String, runtime: String, root: String) {
        self.id = id
        self.name = name
        self.runtime = runtime
        self.root = root
    }

    public init(_ server: LocalServer) {
        self.init(id: server.id, name: server.name, runtime: server.runtime.id, root: server.root.absoluteString)
    }

    /// The server to look at, or nil when the saved address is no longer one Ensemble may ask.
    public var server: LocalServer? {
        guard let url = URL(string: root), LocalAddress.isLocal(url), LocalRuntime.isRegisteredByEnsemble(providerID: id) else { return nil }
        return LocalServer(LocalRuntime.named(runtime) ?? .custom, root: url, id: id, name: name, origin: .added)
    }
}

/// What "Test tool calling" found for one model.
public struct SavedToolTest: Codable, Hashable, Sendable {
    public var serverID: String
    public var modelID: String
    /// `.yes` or `.no`.
    public var result: LocalCapability
    /// What the model did, in a sentence.
    public var detail: String
    public var checked: Date

    public init(serverID: String, modelID: String, result: LocalCapability, detail: String, checked: Date) {
        self.serverID = serverID
        self.modelID = modelID
        self.result = result
        self.detail = detail
        self.checked = checked
    }
}

/// The servers the user added to Settings > Local models, and what tool calling tests found, kept across launches in
/// `~/Library/Application Support/Ensemble/local-servers.json`. Pass `fileURL: nil` for a store that lives only in
/// memory (previews, snapshot renders, tests).
@Observable @MainActor
public final class LocalServerStore {
    public private(set) var servers: [SavedLocalServer]
    public private(set) var toolTests: [SavedToolTest]
    public let fileURL: URL?
    /// The last save that failed, in a line.
    public private(set) var saveError: String?

    /// The app's file; nil for previews and for anything that is not the app itself, so tests never read or write the
    /// user's real file.
    nonisolated public static func defaultURL(isPreview: Bool, bundle: Bundle = .main) -> URL? {
        SavedFilesGuard.appFile(EnsembleSupportFolder.url.appendingPathComponent("local-servers.json"), isPreview: isPreview, bundle: bundle)
    }

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        let body = fileURL.flatMap(Self.load) ?? FileBody()
        servers = body.servers
        toolTests = body.toolTests
    }

    /// The saved servers Ensemble may still ask.
    public var localServers: [LocalServer] { servers.compactMap(\.server) }

    /// Saves `server`, replacing one with the same id. Returns false when the file could not be written: the list is
    /// then left as it was, so it never holds a server that would be gone after a relaunch, and `saveError` says why.
    @discardableResult
    public func add(_ server: LocalServer) -> Bool {
        let saved = SavedLocalServer(server)
        let before = servers
        if let index = servers.firstIndex(where: { $0.id == saved.id }) {
            guard servers[index] != saved else { return true }
            servers[index] = saved
        } else {
            servers.append(saved)
        }
        save()
        guard saveError == nil else {
            servers = before
            return false
        }
        return true
    }

    /// Forgets the server `id` and its tool tests.
    public func remove(id: String) {
        let before = (servers.count, toolTests.count)
        servers.removeAll { $0.id == id }
        toolTests.removeAll { $0.serverID == id }
        if before != (servers.count, toolTests.count) { save() }
    }

    public func toolTest(serverID: String, modelID: String) -> SavedToolTest? {
        toolTests.first { $0.serverID == serverID && $0.modelID == modelID }
    }

    public func setToolTest(_ test: SavedToolTest) {
        toolTests.removeAll { $0.serverID == test.serverID && $0.modelID == test.modelID }
        toolTests.append(test)
        save()
    }

    /// A provider id for a new server named `name` that no saved server and none of `taken` has:
    /// `ensemble-studio-mac`, then `ensemble-studio-mac-2`.
    public func newID(for name: String, taken: Set<String> = []) -> String {
        let used = taken.union(servers.map(\.id))
        let base = LocalRuntime.registeredPrefix + Self.slug(name)
        guard used.contains(base) else { return base }
        var number = 2
        while used.contains("\(base)-\(number)") { number += 1 }
        return "\(base)-\(number)"
    }

    /// Lower case letters, digits and single dashes: "Studio Mac (LAN)" is "studio-mac-lan". "server" when nothing is left.
    static func slug(_ name: String) -> String {
        var out = ""
        for character in name.lowercased().folding(options: .diacriticInsensitive, locale: nil) {
            if character.isASCII, character.isLetter || character.isNumber {
                out.append(character)
            } else if !out.isEmpty, out.last != "-" {
                out.append("-")
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "server" : String(out.prefix(40))
    }

    // MARK: File

    struct FileBody: Codable, Equatable {
        var version = 1
        var servers: [SavedLocalServer] = []
        var toolTests: [SavedToolTest] = []
    }

    static func load(_ url: URL) -> FileBody? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(FileBody.self, from: data)
    }

    private func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try EnsembleSupportFolder.write(try encoder.encode(FileBody(servers: servers, toolTests: toolTests)), to: fileURL)
            saveError = nil
        } catch {
            saveError = "Could not save the added servers: \(error.localizedDescription)"
        }
    }
}
