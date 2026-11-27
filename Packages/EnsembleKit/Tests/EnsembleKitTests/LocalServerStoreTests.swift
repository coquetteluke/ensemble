import Foundation
import Testing
@testable import EnsembleKit

@MainActor @Suite struct LocalServerStoreTests {
    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ens-local-servers-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("local-servers.json")
    }

    private static let studio = LocalServer(.lmStudio, root: URL(string: "http://192.168.1.20:1234")!, id: "ensemble-studio",
                                            name: "Studio", origin: .added)

    @Test func addedServersAndToolTestsAreKeptAcrossLaunches() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = LocalServerStore(fileURL: file)
        store.add(Self.studio)
        let checked = Date(timeIntervalSince1970: 1_800_000_000)
        store.setToolTest(SavedToolTest(serverID: "ensemble-studio", modelID: "qwen3-4b-mlx", result: .no,
                                        detail: "Answered in text instead of calling the test tool.", checked: checked))
        #expect(store.saveError == nil)

        let again = LocalServerStore(fileURL: file)
        #expect(again.servers == [SavedLocalServer(id: "ensemble-studio", name: "Studio", runtime: "lmstudio", root: "http://192.168.1.20:1234")])
        #expect(again.localServers == [Self.studio])
        #expect(again.toolTest(serverID: "ensemble-studio", modelID: "qwen3-4b-mlx")?.result == .no)
        #expect(again.toolTest(serverID: "ensemble-studio", modelID: "qwen3-4b-mlx")?.checked == checked)
        #expect(again.toolTest(serverID: "ensemble-studio", modelID: "other") == nil)

        // The file holds the address, the name and the runtime: never a key. Only the user may read it.
        let text = try String(contentsOf: file, encoding: .utf8)
        for word in ["key", "token", "password", "secret"] {
            #expect(!text.lowercased().contains(word), "\(word)")
        }
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]) as? Int == 0o600)
    }

    @Test func removingAServerForgetsItsToolTests() {
        let store = LocalServerStore()
        store.add(Self.studio)
        store.setToolTest(SavedToolTest(serverID: "ensemble-studio", modelID: "a", result: .yes, detail: "", checked: Date()))
        store.setToolTest(SavedToolTest(serverID: "ollama", modelID: "b", result: .yes, detail: "", checked: Date()))
        store.remove(id: "ensemble-studio")
        #expect(store.servers.isEmpty)
        #expect(store.toolTests.map(\.serverID) == ["ollama"])
        // A newer test of the same model replaces the older one.
        store.setToolTest(SavedToolTest(serverID: "ollama", modelID: "b", result: .no, detail: "", checked: Date()))
        #expect(store.toolTests.map(\.result) == [.no])
    }

    @Test func aSavedServerThatIsNoLongerLocalOrNotEnsemblesIsNotAsked() {
        let store = LocalServerStore()
        store.add(LocalServer(.custom, root: URL(string: "http://example.com:8080")!, id: "ensemble-public", origin: .added))
        store.add(LocalServer(.custom, root: URL(string: "http://127.0.0.1:8080")!, id: "mock", origin: .added))
        store.add(LocalServer(.llamaCpp, root: URL(string: "http://127.0.0.1:8080")!, id: "ensemble-llamacpp", origin: .added))
        #expect(store.servers.count == 3)
        #expect(store.localServers.map(\.id) == ["ensemble-llamacpp"])
        // A runtime saved by an id this version does not know is read as a plain OpenAI-compatible server.
        let unknown = SavedLocalServer(id: "ensemble-x", name: "X", runtime: "future-runtime", root: "http://10.0.0.5:9000")
        #expect(unknown.server?.runtime == .custom)
        #expect(unknown.server?.origin == .added)
    }

    @Test func newIDsAreShortWordsNoOtherServerHas() {
        let store = LocalServerStore()
        #expect(store.newID(for: "Studio Mac (LAN)") == "ensemble-studio-mac-lan")
        #expect(store.newID(for: "  ") == "ensemble-server")
        #expect(store.newID(for: "Café / Büro") == "ensemble-cafe-buro")
        #expect(store.newID(for: "192.168.1.20") == "ensemble-192-168-1-20")
        store.add(LocalServer(.custom, root: URL(string: "http://10.0.0.5:9000")!, id: "ensemble-studio", origin: .added))
        #expect(store.newID(for: "Studio") == "ensemble-studio-2")
        #expect(store.newID(for: "Studio", taken: ["ensemble-studio-2"]) == "ensemble-studio-3")
        // Never `/` or `#`, which the engine reads as parts of a model name.
        for name in ["a/b", "a#b", "../../etc", "x:y"] {
            let id = store.newID(for: name)
            #expect(LocalRuntime.isRegisteredByEnsemble(providerID: id) && !id.contains("/") && !id.contains("#") && !id.contains(":"), "\(id)")
        }
        #expect(LocalServerStore.slug(String(repeating: "a", count: 100)).count == 40)
    }

    @Test func onlyTheAppItselfUsesTheRealFile() {
        // A test runner is not the app, and a preview or a snapshot render shows sample data.
        #expect(LocalServerStore.defaultURL(isPreview: false) == nil)
        #expect(LocalServerStore.defaultURL(isPreview: true) == nil)
        #expect(LocalServerStore().fileURL == nil)
    }

    @Test func anUnreadableFileStartsEmptyAndIsReplacedOnTheNextSave() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "not json".write(to: file, atomically: true, encoding: .utf8)
        let store = LocalServerStore(fileURL: file)
        #expect(store.servers.isEmpty)
        store.add(Self.studio)
        #expect(LocalServerStore(fileURL: file).servers.map(\.id) == ["ensemble-studio"])
    }
}
