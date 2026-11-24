import Foundation
import Testing
@testable import EnsembleKit

@Suite @MainActor struct RoomCompeteAndBlindTests {
    @Test func competeRunsParallelAttemptsComparesAndPicksWinner() async throws {
        let fake = FakeEngine()
        fake.on("Alpha", "Compete task:", reply: "Built clean recursive parser with unit tests.\nDONE")
        fake.on("Beta", "Compete task:", reply: "Built zero-copy iterative parser.\nDONE")
        fake.on("Alpha", "All Compete attempts are finished", reply: "RECOMMEND @Beta: Zero-copy iterative parser handles large inputs safely.")

        let spec = RoomFixtures.spec(.compete, ["Alpha", "Beta"])
        let engine = try await RoomFixtures.engine(spec, fake: fake)

        await engine.start(task: "Write a JSON tokenizer")
        try await engine.waitFor("winner decision", fake: fake) { $0.state.pendingDecision == .pickWinner }

        let compete = try #require(engine.state.compete)
        #expect(compete.attempts.count == 2)
        #expect(compete.attempts.allSatisfy { $0.status == .approved })
        #expect(compete.recommendedWinnerID == engine.id(of: "Beta"))
        #expect(compete.recommendationReason?.contains("Zero-copy") == true)

        await engine.pickCompeteWinner(engine.id(of: "Beta"))
        #expect(engine.state.pendingDecision == nil)
        #expect(engine.state.phase == .finished)
        #expect(engine.state.compete?.chosenWinnerID == engine.id(of: "Beta"))
        #expect(engine.state.compete?.attempts.first { $0.agentID == engine.id(of: "Beta") }?.status == .merged)
        #expect(engine.state.compete?.attempts.first { $0.agentID == engine.id(of: "Alpha") }?.status == .dropped)
    }

    @Test func blindDebateMasksIdentitiesUntilRevealed() async throws {
        let fake = FakeEngine()
        fake.on("Alpha", "Round 1 of 2", reply: "Choose SwiftData for tight SwiftUI integration.")
        fake.on("Beta", "Round 1 of 2", reply: "Choose SQLite for predictable migrations.")
        fake.on("Alpha", "Round 2 of 2", reply: "Migrations matter; GRDB is a solid compromise.")
        fake.on("Beta", "Round 2 of 2", reply: "Agreed on SQLite with typed wrappers.")
        fake.on("Alpha", "You are the judge", reply: """
        VERDICT: Use SQLite with a lightweight typed wrapper.
        AGREED:
        - Predictable schema migrations matter most
        DISAGREED:
        - SwiftData macro ergonomics vs raw SQL control
        UNIQUE:
        - GRDB bridges both ergonomics and migrations
        DISSENT: SwiftData is faster to prototype for tiny apps.
        """)

        var spec = RoomFixtures.spec(.debate, ["Alpha", "Beta"], rounds: 2)
        spec.blindDebate = true
        let engine = try await RoomFixtures.engine(spec, fake: fake)

        await engine.start(task: "SwiftData or SQLite?")
        try await engine.waitFor("verdict", fake: fake) { $0.state.phase == .verdict }

        let debate = try #require(engine.state.debate)
        #expect(debate.blind)
        #expect(debate.isMasked)
        #expect(debate.blindLabels.count == 2)
        #expect(Set(debate.blindLabels.values) == ["Response A", "Response B"])

        // Round 2 prompt hides real model names and uses Response A/B aliases.
        let alphaRound2 = try #require(fake.wakes(to: "Alpha").first { $0.text.contains("Round 2 of 2") })
        #expect(!alphaRound2.text.contains("Beta (mock/beta)"))
        #expect(alphaRound2.text.contains("Response "))

        let judgePrompt = try #require(fake.wakes(to: "Alpha").first { $0.text.contains("You are the judge") })
        #expect(!judgePrompt.text.contains("mock/beta"))
        #expect(judgePrompt.text.contains("Response A"))
        #expect(judgePrompt.text.contains("Response B"))

        engine.revealBlindDebate()
        #expect(engine.state.debate?.revealed == true)
        #expect(engine.state.debate?.isMasked == false)
    }

    @Test func verdictBreakdownParsesAgreementMapAndFallsBackCleanly() {
        let structured = """
        VERDICT: Ship SQLite with GRDB.
        AGREED:
        - Local-first storage is required
        - Schema migrations must be deterministic
        DISAGREED:
        - ORM ergonomics vs plain SQL queries
        UNIQUE:
        - WAL mode enables concurrent reads
        DISSENT: Pure Core Data saves a dependency.
        """
        let parsed = VerdictBreakdown.parse(structured)
        #expect(parsed.hasMap)
        #expect(parsed.decision == "Ship SQLite with GRDB.")
        #expect(parsed.agreed == ["Local-first storage is required", "Schema migrations must be deterministic"])
        #expect(parsed.disagreed == ["ORM ergonomics vs plain SQL queries"])
        #expect(parsed.uniquePoints == ["WAL mode enables concurrent reads"])
        #expect(parsed.dissent == "Pure Core Data saves a dependency.")

        let plain = VerdictBreakdown.parse("Just pick option A because it is simpler.")
        #expect(!plain.hasMap)
        #expect(plain.decision == "Just pick option A because it is simpler.")
    }

    @Test func privateDirectMessageIsNotSharedWithOtherAgents() async throws {
        let fake = FakeEngine()
        fake.on("Alpha", "secret hint", reply: "Got it, checking edge cases privately.")
        let spec = RoomFixtures.spec(.team, ["Alpha", "Beta"])
        let engine = try await RoomFixtures.engine(spec, fake: fake)

        // Start a minimal idle direct message privately to Alpha.
        let beforeBetaCount = fake.sent(to: "Beta").count
        await engine.send("secret hint about auth token", to: [engine.id(of: "Alpha")], isPrivate: true)
        try await engine.waitFor("alpha reply", fake: fake) {
            $0.state.board.contains { $0.isPrivate && $0.from == .user }
        }

        let privateMsg = try #require(engine.state.board.first { $0.isPrivate })
        #expect(privateMsg.to == [engine.id(of: "Alpha")])
        #expect(fake.sent(to: "Beta").count == beforeBetaCount)
    }

    @Test func legacyRoomJSONDecodesWithoutNewFields() throws {
        let id = UUID()
        let agentID = UUID()
        let json = """
        {
          "id": "\(id.uuidString)",
          "title": "Old Room",
          "directory": "/tmp/project",
          "agents": [
            {
              "id": "\(agentID.uuidString)",
              "name": "Ada",
              "model": { "providerID": "anthropic", "id": "claude-opus" },
              "role": "Lead",
              "colorHex": "#A78BFA"
            }
          ],
          "mode": "debate",
          "permissionMode": "auto",
          "debateRounds": 3,
          "created": 0
        }
        """
        let spec = try JSONDecoder().decode(RoomSpec.self, from: Data(json.utf8))
        #expect(spec.title == "Old Room")
        #expect(spec.blindDebate == false)
    }
}
