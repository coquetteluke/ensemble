import Foundation
import Observation

/// What Ensemble does differently in one folder.
public struct FolderRule: Codable, Hashable, Sendable {
    /// The model new sessions in the folder start on. Nil leaves the app's default model.
    public var defaultModel: ModelRef?

    public init(defaultModel: ModelRef? = nil) {
        self.defaultModel = defaultModel
    }

    /// True when the rule changes nothing. Such a rule is not kept.
    public var isEmpty: Bool { defaultModel == nil }
}

/// A folder and its rule.
public struct FolderRuleEntry: Hashable, Sendable, Identifiable {
    /// The folder's path with every link resolved.
    public var folder: String
    public var rule: FolderRule
    public var id: String { folder }

    public init(folder: String, rule: FolderRule) {
        self.folder = folder
        self.rule = rule
    }
}

/// Rules by folder: today the model new sessions start on (`SessionStore.defaultModel(forFolder:)`).
///
/// - A rule applies to its folder and to every folder inside it. Where several apply, the nearest folder wins.
/// - Paths are kept resolved (`WorkspaceTrust.resolvedPath`), so a link to a folder and the folder are one entry.
/// - Saved as JSON in `~/Library/Application Support/Ensemble/folder-rules.json` after every change:
///   `{ "version": 1, "folders": { "<path>": { "defaultModel": { "providerID": ..., "id": ... } } } }`.
/// - Pass `fileURL: nil` for rules that live only in memory (previews, snapshots, tests).
@Observable @MainActor
public final class FolderRules {
    /// `folder-rules.json` in Ensemble's support folder for the app. Nil for previews, for a run on sample data (a
    /// snapshot render builds stores on engines that are not the preview engine) and outside an app bundle (test
    /// runners), so those never read the real file or move an unreadable one aside (`SavedFilesGuard`).
    public nonisolated static func defaultURL(isPreview: Bool, bundle: Bundle = .main,
                                              sampleData: Bool = SavedFilesGuard.usesSampleData()) -> URL? {
        SavedFilesGuard.appFile(EnsembleSupportFolder.url.appendingPathComponent("folder-rules.json"),
                                isPreview: isPreview || sampleData, bundle: bundle)
    }

    public let fileURL: URL?
    /// Rules by resolved folder path. Empty rules are not kept.
    public private(set) var folders: [String: FolderRule] = [:]
    /// The last save that failed, in a line.
    public private(set) var saveError: String?
    /// Set when the saved file could not be read. It was moved aside and the rules start empty.
    public private(set) var loadError: String?

    struct FileBody: Codable, Equatable {
        var version = 1
        var folders: [String: FolderRule] = [:]
    }

    public init(fileURL: URL?) {
        self.fileURL = fileURL
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let body = try JSONDecoder().decode(FileBody.self, from: try Data(contentsOf: fileURL))
            folders = body.folders.filter { $0.key.hasPrefix("/") && !$0.value.isEmpty }
        } catch {
            // Kept under another name, so the next save cannot overwrite what could not be read.
            let stamp = Int(Date().timeIntervalSince1970)
            let aside = fileURL.deletingPathExtension().appendingPathExtension("unreadable-\(stamp).json")
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            loadError = "The folder defaults could not be read. The file was kept as \(aside.lastPathComponent)."
        }
    }

    // MARK: Reading

    /// Every folder with a rule, sorted by path.
    public var all: [FolderRuleEntry] {
        folders.map { FolderRuleEntry(folder: $0.key, rule: $0.value) }.sorted { $0.folder < $1.folder }
    }

    /// The rule set on exactly this folder, if it has one.
    public func ownRule(for directory: String) -> FolderRule? {
        Self.key(directory).flatMap { folders[$0] }
    }

    /// The rule that applies in `directory`: its own, else the rule of the nearest folder above it.
    public func rule(for directory: String) -> FolderRuleEntry? {
        guard var path = Self.key(directory) else { return nil }
        while true {
            if let rule = folders[path] { return FolderRuleEntry(folder: path, rule: rule) }
            let parent = (path as NSString).deletingLastPathComponent
            guard parent != path, !parent.isEmpty else { return nil }
            path = parent
        }
    }

    // MARK: Changes (each saves when something changed)

    /// Sets the model new sessions in `directory` start on. Nil removes it.
    public func setDefaultModel(_ model: ModelRef?, for directory: String) {
        guard let path = Self.key(directory) else { return }
        var rule = folders[path] ?? FolderRule()
        guard rule.defaultModel != model else { return }
        rule.defaultModel = model
        folders[path] = rule.isEmpty ? nil : rule
        save()
    }

    /// Removes the folder's own rule. A rule on a folder above it still applies.
    public func remove(_ directory: String) {
        // A listed entry is removed by the path it is listed under, even when that folder is gone or moved.
        let path = folders[directory] != nil ? directory : Self.key(directory)
        guard let path, folders[path] != nil else { return }
        folders[path] = nil
        save()
    }

    // MARK: Paths

    /// The path a folder's rule is kept under: absolute, links resolved. Nil for a path that is not absolute.
    static func key(_ directory: String) -> String? {
        guard directory.hasPrefix("/") else { return nil }
        if let resolved = WorkspaceTrust.resolvedPath(directory) { return resolved }
        let standardized = (directory as NSString).standardizingPath
        return standardized.hasPrefix("/") ? standardized : nil
    }

    // MARK: Saving

    private func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try EnsembleSupportFolder.write(try encoder.encode(FileBody(folders: folders)), to: fileURL)
            saveError = nil
        } catch {
            saveError = "Could not save the folder defaults: \(error.localizedDescription)"
        }
    }
}
