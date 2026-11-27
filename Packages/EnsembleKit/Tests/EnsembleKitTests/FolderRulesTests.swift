import Foundation
import Testing
@testable import EnsembleKit

/// The default model per folder: which rule applies where, how paths are kept, and what is saved.
@MainActor
@Suite struct FolderRulesTests {
    /// A few project folders and a link, in a temporary folder.
    final class Box: @unchecked Sendable {
        let folder: URL
        let notes: URL
        let game: URL
        let level: URL

        init() throws {
            let fm = FileManager.default
            folder = fm.temporaryDirectory.appendingPathComponent("ens-folder-rules-\(UUID().uuidString.prefix(8))")
            notes = folder.appendingPathComponent("notes")
            game = folder.appendingPathComponent("game")
            level = game.appendingPathComponent("levels/one")
            try fm.createDirectory(at: notes, withIntermediateDirectories: true)
            try fm.createDirectory(at: level, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: folder.appendingPathComponent("link-notes"), withDestinationURL: notes)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        var fileURL: URL { folder.appendingPathComponent("support/folder-rules.json") }
        func real(_ url: URL) -> String { WorkspaceTrust.resolvedPath(url.path) ?? "?" }
    }

    private let qwen = ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b")
    private let opus = ModelRef(providerID: "claude-code", id: "opus")
    private let gemini = ModelRef(providerID: "antigravity", id: "gemini-4-carbon", variant: "high")

    @Test func aRuleAppliesToItsFolderAndTheFoldersInside() throws {
        let box = try Box()
        let rules = FolderRules(fileURL: nil)
        #expect(rules.rule(for: box.game.path) == nil)
        rules.setDefaultModel(gemini, for: box.game.path)
        #expect(rules.rule(for: box.game.path)?.rule.defaultModel == gemini)
        #expect(rules.rule(for: box.level.path)?.rule.defaultModel == gemini)
        #expect(rules.rule(for: box.level.path)?.folder == box.real(box.game))
        // A folder that does not exist yet inside it, too.
        #expect(rules.rule(for: box.game.appendingPathComponent("not/made/yet").path)?.rule.defaultModel == gemini)
        // Not a folder beside it, nor one whose name only starts the same.
        #expect(rules.rule(for: box.notes.path) == nil)
        #expect(rules.rule(for: box.folder.appendingPathComponent("gameplay").path) == nil)
        #expect(rules.rule(for: box.folder.path) == nil)
    }

    @Test func theNearestFolderWins() throws {
        let box = try Box()
        let rules = FolderRules(fileURL: nil)
        rules.setDefaultModel(opus, for: box.folder.path)
        rules.setDefaultModel(gemini, for: box.game.path)
        rules.setDefaultModel(qwen, for: box.level.path)
        #expect(rules.rule(for: box.level.path)?.rule.defaultModel == qwen)
        #expect(rules.rule(for: box.game.appendingPathComponent("levels").path)?.rule.defaultModel == gemini)
        #expect(rules.rule(for: box.notes.path)?.rule.defaultModel == opus)
        #expect(rules.rule(for: box.notes.path)?.folder == box.real(box.folder))
        // Its own rule is only the one set on exactly that folder.
        #expect(rules.ownRule(for: box.level.path)?.defaultModel == qwen)
        #expect(rules.ownRule(for: box.notes.path) == nil)
    }

    @Test func aLinkAndItsFolderAreOneEntry() throws {
        let box = try Box()
        let rules = FolderRules(fileURL: nil)
        let link = box.folder.appendingPathComponent("link-notes").path
        rules.setDefaultModel(qwen, for: link)
        #expect(rules.all.map(\.folder) == [box.real(box.notes)])
        #expect(rules.rule(for: box.notes.path)?.rule.defaultModel == qwen)
        #expect(rules.rule(for: link)?.rule.defaultModel == qwen)
        #expect(rules.ownRule(for: box.notes.path + "/")?.defaultModel == qwen)
        // Setting it again through the real path changes the one entry.
        rules.setDefaultModel(opus, for: box.notes.path)
        #expect(rules.all.count == 1)
        #expect(rules.rule(for: link)?.rule.defaultModel == opus)
    }

    @Test func removingLeavesTheRuleOfAFolderAbove() throws {
        let box = try Box()
        let rules = FolderRules(fileURL: nil)
        rules.setDefaultModel(opus, for: box.game.path)
        rules.setDefaultModel(qwen, for: box.level.path)
        rules.remove(box.level.path)
        #expect(rules.ownRule(for: box.level.path) == nil)
        #expect(rules.rule(for: box.level.path)?.rule.defaultModel == opus)
        // Setting no model removes the entry as well.
        rules.setDefaultModel(nil, for: box.game.path)
        #expect(rules.all.isEmpty)
        #expect(rules.rule(for: box.level.path) == nil)
        // Removing what is not there changes nothing.
        rules.remove(box.notes.path)
        #expect(rules.all.isEmpty)
    }

    @Test func anEntryWhoseFolderIsGoneCanStillBeRemoved() throws {
        let box = try Box()
        let rules = FolderRules(fileURL: nil)
        let link = box.folder.appendingPathComponent("link-notes")
        rules.setDefaultModel(qwen, for: box.notes.path)
        let listed = try #require(rules.all.first?.folder)
        // The folder is replaced by a link to another folder: its path now resolves somewhere else.
        try FileManager.default.removeItem(at: box.notes)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: box.notes, withDestinationURL: box.game)
        #expect(WorkspaceTrust.resolvedPath(listed) != listed)
        rules.remove(listed)
        #expect(rules.all.isEmpty)
    }

    @Test func pathsThatAreNotAbsoluteHaveNoRule() {
        let rules = FolderRules(fileURL: nil)
        rules.setDefaultModel(qwen, for: "")
        rules.setDefaultModel(qwen, for: "relative/folder")
        #expect(rules.all.isEmpty)
        #expect(rules.rule(for: "") == nil)
        #expect(rules.rule(for: "relative/folder") == nil)
        #expect(rules.ownRule(for: "~/notes") == nil)
    }

    @Test func entriesAreListedByPath() throws {
        let box = try Box()
        let rules = FolderRules(fileURL: nil)
        rules.setDefaultModel(qwen, for: box.notes.path)
        rules.setDefaultModel(opus, for: box.level.path)
        rules.setDefaultModel(gemini, for: box.game.path)
        #expect(rules.all.map(\.folder) == [box.real(box.game), box.real(box.level), box.real(box.notes)])
        #expect(rules.all.map(\.rule.defaultModel) == [gemini, opus, qwen])
    }

    // MARK: The file

    @Test func rulesAreSavedAndReadBack() throws {
        let box = try Box()
        let rules = FolderRules(fileURL: box.fileURL)
        #expect(!FileManager.default.fileExists(atPath: box.fileURL.path))
        rules.setDefaultModel(gemini, for: box.game.path)
        rules.setDefaultModel(qwen, for: box.notes.path)
        #expect(rules.saveError == nil)

        let again = FolderRules(fileURL: box.fileURL)
        #expect(again.loadError == nil)
        #expect(again.all == rules.all)
        #expect(again.rule(for: box.level.path)?.rule.defaultModel == gemini)

        // The file's shape: a version and the folders by resolved path.
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: box.fileURL)) as? [String: Any])
        #expect(json["version"] as? Int == 1)
        let folders = try #require(json["folders"] as? [String: Any])
        #expect(Set(folders.keys) == [box.real(box.game), box.real(box.notes)])
        let game = try #require(folders[box.real(box.game)] as? [String: Any])
        let model = try #require(game["defaultModel"] as? [String: Any])
        #expect(model["providerID"] as? String == "antigravity")
        #expect(model["id"] as? String == "gemini-4-carbon")
        #expect(model["variant"] as? String == "high")
        // Only the user can read it.
        let mode = try #require(FileManager.default.attributesOfItem(atPath: box.fileURL.path)[.posixPermissions] as? NSNumber)
        #expect(mode.intValue & 0o077 == 0)

        // Removing the last rule saves an empty list, not a stale one.
        again.remove(box.game.path)
        again.remove(box.notes.path)
        #expect(FolderRules(fileURL: box.fileURL).all.isEmpty)
    }

    @Test func nothingIsWrittenUntilSomethingChanges() throws {
        let box = try Box()
        let rules = FolderRules(fileURL: box.fileURL)
        rules.setDefaultModel(nil, for: box.game.path)
        rules.remove(box.game.path)
        #expect(!FileManager.default.fileExists(atPath: box.fileURL.path))
        rules.setDefaultModel(qwen, for: box.game.path)
        let first = try Data(contentsOf: box.fileURL)
        let stamp = try #require(FileManager.default.attributesOfItem(atPath: box.fileURL.path)[.modificationDate] as? Date)
        // The same model again is no change.
        rules.setDefaultModel(qwen, for: box.game.path)
        #expect(try Data(contentsOf: box.fileURL) == first)
        #expect(try #require(FileManager.default.attributesOfItem(atPath: box.fileURL.path)[.modificationDate] as? Date) == stamp)
    }

    @Test func aFileThatCannotBeReadIsKeptAsideAndNotOverwritten() throws {
        let box = try Box()
        try FileManager.default.createDirectory(at: box.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let broken = Data("{ not json".utf8)
        try broken.write(to: box.fileURL)

        let rules = FolderRules(fileURL: box.fileURL)
        #expect(rules.all.isEmpty)
        let message = try #require(rules.loadError)
        #expect(message.contains("folder-rules.unreadable-"))
        #expect(!FileManager.default.fileExists(atPath: box.fileURL.path))
        let kept = try FileManager.default.contentsOfDirectory(atPath: box.fileURL.deletingLastPathComponent().path)
            .filter { $0.hasPrefix("folder-rules.unreadable-") }
        #expect(kept.count == 1)
        let keptURL = box.fileURL.deletingLastPathComponent().appendingPathComponent(try #require(kept.first))
        #expect(try Data(contentsOf: keptURL) == broken)

        // A new rule is saved to the usual file; the unreadable one stays as it was.
        rules.setDefaultModel(qwen, for: box.game.path)
        #expect(FolderRules(fileURL: box.fileURL).all.count == 1)
        #expect(try Data(contentsOf: keptURL) == broken)
    }

    @Test func entriesThatSayNothingAreDroppedOnLoad() throws {
        let box = try Box()
        try FileManager.default.createDirectory(at: box.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let body = """
        {"version": 1, "folders": {
          "/tmp/kept": {"defaultModel": {"providerID": "ollama", "id": "qwen2.5-coder:7b"}},
          "/tmp/empty": {},
          "relative": {"defaultModel": {"providerID": "ollama", "id": "qwen2.5-coder:7b"}}
        }}
        """
        try Data(body.utf8).write(to: box.fileURL)
        let rules = FolderRules(fileURL: box.fileURL)
        #expect(rules.loadError == nil)
        #expect(rules.all.map(\.folder) == ["/tmp/kept"])
        #expect(rules.all.first?.rule.defaultModel == qwen)
    }

    @Test func aSaveThatFailsIsReportedAndTheRuleStaysInMemory() throws {
        let box = try Box()
        // A file where the support folder should be: the folder cannot be made.
        let blocked = box.folder.appendingPathComponent("blocked")
        try Data("x".utf8).write(to: blocked)
        let rules = FolderRules(fileURL: blocked.appendingPathComponent("folder-rules.json"))
        rules.setDefaultModel(qwen, for: box.game.path)
        #expect(rules.saveError?.hasPrefix("Could not save the folder defaults") == true)
        #expect(rules.rule(for: box.game.path)?.rule.defaultModel == qwen)
    }

    // MARK: Where the app keeps it

    @Test func theRealFileIsUsedOnlyInsideTheAppAndNeverInAPreview() throws {
        // A test runner is not an app bundle.
        #expect(FolderRules.defaultURL(isPreview: false) == nil)
        // Any app bundle stands in for Ensemble's: only the name of the file is asked for, nothing is read or written.
        let app = try #require(Bundle(url: URL(fileURLWithPath: "/System/Applications/Calculator.app")))
        let url = try #require(FolderRules.defaultURL(isPreview: false, bundle: app))
        #expect(url.lastPathComponent == "folder-rules.json")
        #expect(url.deletingLastPathComponent().lastPathComponent == "Ensemble")
        #expect(FolderRules.defaultURL(isPreview: true, bundle: app) == nil)
        // A snapshot render is the app on sample data: its stores on wrapping engines are not "preview", and must
        // still never read the real file or move it aside.
        #expect(FolderRules.defaultURL(isPreview: false, bundle: app, sampleData: true) == nil)
        #expect(FolderRules.defaultURL(isPreview: false, bundle: app, sampleData: false) != nil)
    }

    @Test func aStoreInATestRunnerKeepsItsRulesInMemory() {
        let store = SessionStore(engine: RouterFakeEngine(name: "opencode"))
        #expect(store.folderRules.fileURL == nil)
        #expect(SessionStore(engine: PreviewEngine()).folderRules.fileURL == nil)
    }
}
