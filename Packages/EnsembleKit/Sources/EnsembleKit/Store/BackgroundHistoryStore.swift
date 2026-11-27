import Foundation
import Observation

/// The Background list's Finished group, kept across launches.
///
/// Saved as JSON in `~/Library/Application Support/Ensemble/background-finished.json` whenever the group changes: a row
/// finished, or Clear. Only what a finished row shows is saved (what it was, its title, how long it ran, the session to
/// open), not the engine task behind it. Rows that finished more than `keepFor` ago are dropped when the file is read.
/// Pass `fileURL: nil` for a store that lives only in memory (previews, snapshot renders, tests).
@Observable @MainActor
public final class BackgroundHistoryStore {
    public private(set) var history: BackgroundHistory
    public let fileURL: URL?
    /// The last save that failed, in a line.
    public private(set) var saveError: String?

    /// How long a finished row is kept: a week.
    public static let keepFor: TimeInterval = 7 * 24 * 3600

    /// The app's file; nil for previews and for anything that is not the app itself (test runners, tools), so tests
    /// never read or write the user's real file.
    nonisolated public static func defaultURL(isPreview: Bool, bundle: Bundle = .main) -> URL? {
        SavedFilesGuard.appFile(EnsembleSupportFolder.url.appendingPathComponent("background-finished.json"),
                                isPreview: isPreview, bundle: bundle)
    }

    public init(fileURL: URL? = nil, limit: Int = 30, now: Date = Date()) {
        self.fileURL = fileURL
        history = BackgroundHistory(limit: limit, finished: fileURL.map { Self.load($0, now: now) } ?? [])
    }

    /// Takes the rows running now (`BackgroundHistory.update`) and saves when a row finished.
    @discardableResult
    public func update(running: [BackgroundWorkItem], at date: Date = Date()) -> Bool {
        guard history.update(running: running, at: date) else { return false }
        save()
        return true
    }

    /// Empties the Finished group, here and in the file.
    public func clearFinished() {
        guard !history.finished.isEmpty else { return }
        history.clearFinished()
        save()
    }

    // MARK: File

    struct FileBody: Codable, Equatable {
        var version = 1
        var finished: [Row] = []
    }

    /// One finished row as saved.
    struct Row: Codable, Equatable {
        var id: String
        var kind: String
        var title: String
        var detail: String?
        var openSessionID: String?
        var rootSessionID: String?
        var started: Date?
        var finished: Date

        init(_ entry: FinishedBackgroundItem) {
            id = entry.item.id
            kind = entry.item.kind.rawValue
            title = entry.item.title
            detail = entry.item.detail
            openSessionID = entry.item.openSessionID
            rootSessionID = entry.item.rootSessionID
            started = entry.item.started
            finished = entry.finished
        }

        /// Nil for a kind this version does not know.
        var entry: FinishedBackgroundItem? {
            guard let kind = BackgroundWorkItem.Kind(rawValue: kind) else { return nil }
            return FinishedBackgroundItem(item: BackgroundWorkItem(id: id, kind: kind, title: title, detail: detail,
                                                                   openSessionID: openSessionID, rootSessionID: rootSessionID,
                                                                   started: started),
                                          finished: finished)
        }
    }

    /// The saved rows that are still young enough, in the saved order (newest first). A missing or unreadable file
    /// gives none.
    static func load(_ url: URL, now: Date) -> [FinishedBackgroundItem] {
        guard let data = try? Data(contentsOf: url), let body = try? JSONDecoder().decode(FileBody.self, from: data) else { return [] }
        let cutoff = now.addingTimeInterval(-keepFor)
        return body.finished.compactMap(\.entry).filter { $0.finished >= cutoff }
    }

    private func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            try EnsembleSupportFolder.write(try encoder.encode(FileBody(finished: history.finished.map(Row.init))), to: fileURL)
            saveError = nil
        } catch {
            saveError = "Could not save the finished background work: \(error.localizedDescription)"
        }
    }
}
