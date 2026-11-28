import Foundation
import Testing
@testable import EnsembleKit

/// Room sessions stay out of the session list, and the room fixes from the 2026-11-27 handoff.
@Suite @MainActor struct RoomSessionVisibilityTests {
    // MARK: Which sessions belong to a room

    @Test func roomSessionsAndTheirCopiesAreHidden() {
        let rooms: Set<String> = ["agent-a", "agent-b"]
        // A fork of agent-a, and a copy of that fork; "mine" is the user's own chat with a fork of its own.
        let parents = ["fork-a": "agent-a", "fork-of-fork": "fork-a", "mine-fork": "mine"]
        let hidden = RoomSessionVisibility.hidden(["agent-a", "agent-b", "fork-a", "fork-of-fork", "mine", "mine-fork"],
                                                  roomSessions: rooms, parents: parents)
        #expect(hidden == ["agent-a", "agent-b", "fork-a", "fork-of-fork"])
    }

    @Test func backingSessionsFollowTheirPrimary() {
        // The engine switched on agent-a: its new backing session resolves to agent-a through the thread links.
        let primary: (String) -> String = { $0 == "backing" ? "agent-a" : $0 }
        #expect(RoomSessionVisibility.belongs("backing", roomSessions: ["agent-a"], primary: primary))
        #expect(!RoomSessionVisibility.belongs("other", roomSessions: ["agent-a"], primary: primary))
    }

    @Test func noRoomsHidesNothingAndCyclesStop() {
        #expect(RoomSessionVisibility.hidden(["a"], roomSessions: []).isEmpty)
        #expect(!RoomSessionVisibility.belongs("a", roomSessions: ["z"], parents: ["a": "b", "b": "a"]))
    }

    // MARK: Engine fixes

    /// A deleted room's engine finishing a turn must not save the room again (it came back on the next reload).
    @Test func aClosedEngineNeverSavesTheRoomAgain() async throws {
        let fake = FakeEngine()
        let store = InMemoryRoomStore()
        let spec = RoomFixtures.spec(.solo, ["Alpha"])
        let engine = try await RoomFixtures.engine(spec, fake: fake, store: store)
        engine.close()
        try store.delete(spec.id)
        engine.persist()
        #expect(engine.closed)
        #expect(try store.load(spec.id) == nil)
    }

    /// A room deleted while its lead's turn is ending sends nobody a new turn: the assignments never go out.
    @Test func aClosedEngineSendsNoMoreTurns() async throws {
        let fake = FakeEngine()
        fake.on("Alpha", "Task for the room", reply: "PLAN: p\nASSIGN @Alpha: a\nASSIGN @Beta: b", hold: true)
        fake.on("Alpha", "Your assignment", reply: "DONE")
        fake.on("Beta", "Your assignment", reply: "DONE")
        let engine = try await RoomFixtures.engine(RoomFixtures.spec(.team, ["Alpha", "Beta"]), fake: fake)
        await engine.start(task: "Build it")
        try await engine.waitFor("Alpha to plan", fake: fake) { _ in fake.isHeld("Alpha") }
        engine.close()
        await fake.release("Alpha")
        try await Task.sleep(for: .milliseconds(200))
        #expect(!fake.wakes(to: "Beta").contains { $0.text.contains("Your assignment") })
        #expect(!fake.wakes(to: "Alpha").contains { $0.text.contains("Your assignment") })
        // A turn that ends after close (the listener was mid-event) sends nothing on either.
        await engine.turnEnded(engine.id(of: "Alpha"), outcome: "completed", error: nil)
        let before = fake.sent.count
        await engine.send("Anyone there?", to: [engine.id(of: "Beta")])
        #expect(fake.sent.count == before)
    }

    /// Each user action starts without the last error, so a repeated failure shows again.
    @Test func userActionsClearTheLastError() async throws {
        let fake = FakeEngine()
        fake.on("Alpha", "", reply: "Ok.")
        let engine = try await RoomFixtures.engine(RoomFixtures.spec(.solo, ["Alpha"]), fake: fake)
        engine.lastError = "Could not reach Alpha."
        await engine.send("Hello")
        #expect(engine.lastError == nil)
    }

    /// Make judge on a masked debater names the alias on the board, never the model.
    @Test func setLeadInABlindDebateNamesTheAlias() async throws {
        let fake = FakeEngine()
        fake.on("Alpha", "Round 1 of 1", reply: "A.")
        fake.on("Beta", "Round 1 of 1", reply: "B.")
        fake.on("Alpha", "You are the judge", reply: "VERDICT: B.")
        var spec = RoomFixtures.spec(.debate, ["Alpha", "Beta"], rounds: 1)
        spec.blindDebate = true
        let engine = try await RoomFixtures.engine(spec, fake: fake)
        await engine.start(task: "A or B?")
        try await engine.waitFor("verdict", fake: fake) { $0.state.phase == .verdict }
        let beta = engine.id(of: "Beta")
        let alias = try #require(engine.state.debate?.alias(for: beta))
        engine.setLead(beta)
        #expect(engine.notices.last == "\(alias) leads now.")
        #expect(!engine.notices.contains("Beta leads now."))
    }
}
