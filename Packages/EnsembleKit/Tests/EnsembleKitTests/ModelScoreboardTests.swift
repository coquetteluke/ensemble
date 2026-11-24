import Foundation
import Testing
@testable import EnsembleKit

@Suite @MainActor struct ModelScoreboardTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ensemble-scoreboard-\(UUID().uuidString).json")
    }

    @Test func recordsCompeteWinsWinRateAndRanking() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let store = ModelScoreboardStore(fileURL: url)
        let opus = (id: "claude/opus", name: "Opus 5.5")
        let gemini = (id: "google/gemini", name: "Gemini 3.1 Pro")

        store.recordCompeteResult(winner: opus, participants: [opus, gemini])
        store.recordCompeteResult(winner: opus, participants: [opus, gemini])
        store.recordCompeteResult(winner: gemini, participants: [opus, gemini])
        store.recordVote(modelID: gemini.id, modelName: gemini.name)

        let ranked = store.ranked
        #expect(ranked.count == 2)
        #expect(ranked[0].modelID == opus.id)
        #expect(ranked[0].competeWins == 2)
        #expect(ranked[0].competeRuns == 3)
        #expect(abs((ranked[0].winRate ?? 0) - (2.0 / 3.0)) < 0.001)
        #expect(ranked[0].totalScore == 6)

        #expect(ranked[1].modelID == gemini.id)
        #expect(ranked[1].competeWins == 1)
        #expect(ranked[1].debateVotes == 1)
        #expect(ranked[1].totalScore == 4)

        let reloaded = ModelScoreboardStore(fileURL: url)
        #expect(reloaded.ranked.count == 2)
        #expect(reloaded.ranked[0].competeWins == 2)

        reloaded.reset()
        #expect(reloaded.ranked.isEmpty)
        #expect(ModelScoreboardStore(fileURL: url).ranked.isEmpty)
    }
}
