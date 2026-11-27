import Foundation
import Observation

/// Tracks wins and upvotes earned by models across Compete rooms and Debates (LMArena / Windsurf Arena pattern).
public struct ModelScoreEntry: Codable, Hashable, Sendable, Identifiable {
    public var modelID: String
    public var modelName: String
    public var competeWins: Int
    public var competeRuns: Int
    public var debateVotes: Int
    public var lastWonAt: Date?

    public var id: String { modelID }
    public var totalScore: Int { competeWins * 3 + debateVotes }

    public var winRate: Double? {
        guard competeRuns > 0 else { return nil }
        return Double(competeWins) / Double(competeRuns)
    }

    public init(modelID: String, modelName: String, competeWins: Int = 0, competeRuns: Int = 0,
                debateVotes: Int = 0, lastWonAt: Date? = nil) {
        self.modelID = modelID
        self.modelName = modelName
        self.competeWins = competeWins
        self.competeRuns = competeRuns
        self.debateVotes = debateVotes
        self.lastWonAt = lastWonAt
    }
}

/// Persistent local scoreboard of which models win Compete rooms and get your upvotes in Debates.
@MainActor
@Observable
public final class ModelScoreboardStore {
    /// The app's scoreboard. It is saved to `defaultURL` only in the app itself, started normally; in a test runner, a
    /// preview run or a snapshot render it lives in memory, so none of them reads or changes the user's scoreboard.
    public static let shared = ModelScoreboardStore(fileURL: ModelScoreboardStore.appURL())

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Ensemble", isDirectory: true).appendingPathComponent("scoreboard.json")
    }

    /// `defaultURL` for the app itself; nil for sample data runs and for anything that is not the app (`SavedFilesGuard`).
    public static func appURL(isPreview: Bool = SavedFilesGuard.usesSampleData(), bundle: Bundle = .main) -> URL? {
        SavedFilesGuard.appFile(defaultURL, isPreview: isPreview, bundle: bundle)
    }

    public private(set) var entries: [ModelScoreEntry] = []
    /// Where the scoreboard is saved; nil keeps it in memory.
    @ObservationIgnored public let fileURL: URL?

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        load()
    }

    public var ranked: [ModelScoreEntry] {
        entries.sorted {
            if $0.totalScore != $1.totalScore { return $0.totalScore > $1.totalScore }
            if $0.competeWins != $1.competeWins { return $0.competeWins > $1.competeWins }
            return $0.modelName.localizedCaseInsensitiveCompare($1.modelName) == .orderedAscending
        }
    }

    /// Records a Compete winner along with all participating models so win rate is accurate.
    public func recordCompeteResult(winner: (id: String, name: String), participants: [(id: String, name: String)], now: Date = Date()) {
        for participant in participants {
            let idx = indexOrCreate(id: participant.id, name: participant.name)
            entries[idx].competeRuns += 1
        }
        let winIdx = indexOrCreate(id: winner.id, name: winner.name)
        entries[winIdx].competeWins += 1
        entries[winIdx].lastWonAt = now
        save()
    }

    /// Records a user upvote for a model in a Debate or Verdict.
    public func recordVote(modelID: String, modelName: String, now: Date = Date()) {
        let idx = indexOrCreate(id: modelID, name: modelName)
        entries[idx].debateVotes += 1
        entries[idx].lastWonAt = now
        save()
    }

    public func reset() {
        entries.removeAll()
        save()
    }

    private func indexOrCreate(id: String, name: String) -> Int {
        if let idx = entries.firstIndex(where: { $0.modelID == id }) {
            if !name.isEmpty { entries[idx].modelName = name }
            return idx
        }
        entries.append(ModelScoreEntry(modelID: id, modelName: name.isEmpty ? id : name))
        return entries.count - 1
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ModelScoreEntry].self, from: data) else { return }
        entries = decoded
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(entries)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-critical local persistence.
        }
    }
}
