import Foundation
import Testing
@testable import EnsembleKit

@Suite struct RoomSummaryTests {
    @Test func keepsUserKeyKindsAndEachAgentsLastWordPerTurnAndRound() {
        let a = UUID(), b = UUID()
        var t = Date(timeIntervalSince1970: 0)
        func msg(_ from: BoardSender, _ kind: BoardMessageKind, _ text: String, round: Int? = nil) -> BoardMessage {
            t = t.addingTimeInterval(1)
            return BoardMessage(from: from, kind: kind, round: round, text: text, date: t)
        }
        let board = [
            msg(.user, .chat, "question"),
            msg(.room, .notice, "round 1 starts"),
            msg(.agent(a), .argument, "a draft", round: 1),
            msg(.agent(b), .argument, "b draft", round: 1),
            msg(.agent(a), .argument, "a final", round: 1),
            msg(.agent(a), .argument, "a round two", round: 2),
            msg(.agent(b), .verdict, "verdict"),
            msg(.user, .chat, "follow up"),
            msg(.agent(a), .chat, "a reply"),
            msg(.agent(a), .chat, "a reply again"),
            msg(.agent(b), .plan, "b plan"),
        ]
        let texts = RoomSummary.messages(board).map(\.text)
        #expect(texts == ["question", "b draft", "a final", "a round two", "verdict", "follow up", "a reply again", "b plan"])
    }
}
