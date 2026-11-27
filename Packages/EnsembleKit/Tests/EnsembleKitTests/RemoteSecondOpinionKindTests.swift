import Foundation
import Testing
@testable import EnsembleKit

/// A "Review of this turn" card keeps its title on the phone. The kind was added after protocol 3 shipped, so a Mac
/// that sends none means a second opinion, and an older phone reads the new payload without it.
@Suite struct RemoteSecondOpinionKindTests {
    @Test func anOlderMacsPayloadWithoutAKindIsASecondOpinion() throws {
        let json = """
        {"id":"7B0A6C1E-4B7F-4C55-9C8E-2E4C9F0B6A11","itemID":"text-1","modelName":"GPT-6","makerName":"OpenAI",
         "status":"ready","verdict":"Agrees","summary":"Looks right.","concerns":[],"details":"Full text"}
        """
        let opinion = try RemoteCoding.decoder().decode(RemoteSecondOpinion.self, from: Data(json.utf8))
        #expect(opinion.kind == nil)
        #expect(!opinion.isTurnReview)
        #expect(opinion.title == "Second opinion")
        #expect(opinion.workingLine == "Getting a second opinion from GPT-6")
        #expect(opinion.failedLine == "Second opinion failed.")
        #expect(opinion.verdict == "Agrees" && opinion.details == "Full text")
    }

    @Test func aTurnReviewKeepsItsTitleAcrossTheWire() throws {
        let sent = RemoteSecondOpinion(itemID: "text-2", modelName: "Qwen 2.5 Coder", makerName: "Alibaba", status: "running",
                                       kind: RemoteSecondOpinion.turnReviewKind)
        let data = try RemoteCoding.encoder().encode(sent)
        let received = try RemoteCoding.decoder().decode(RemoteSecondOpinion.self, from: data)
        #expect(received == sent)
        #expect(received.title == "Review of this turn")
        #expect(received.workingLine == "Qwen 2.5 Coder is reviewing the changes of this turn")
        #expect(received.failedLine == "The review of this turn failed.")
        // The Mac's own card uses the same words.
        #expect(received.title == SecondOpinion.Kind.turnReview.title)
        #expect(received.workingLine == SecondOpinion.Kind.turnReview.workingLine(modelName: "Qwen 2.5 Coder"))
    }

    @Test func anOlderPhoneReadsTheNewPayload() throws {
        // What an older phone decodes: the same fields without `kind`. Extra keys are ignored by its decoder.
        struct OlderPhoneOpinion: Decodable {
            var id: UUID
            var itemID: String
            var modelName: String
            var status: String
        }
        let sent = RemoteSecondOpinion(itemID: "text-3", modelName: "GPT-6", makerName: "OpenAI", status: "ready",
                                       kind: RemoteSecondOpinion.secondOpinionKind)
        let data = try RemoteCoding.encoder().encode(sent)
        let old = try RemoteCoding.decoder().decode(OlderPhoneOpinion.self, from: data)
        #expect(old.itemID == "text-3" && old.status == "ready")
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["kind"] as? String == "secondOpinion")
        // A payload without a kind sends no kind key at all.
        let plain = try RemoteCoding.encoder().encode(RemoteSecondOpinion(itemID: "x", modelName: "m", makerName: "", status: "ready"))
        let plainObject = try #require(try JSONSerialization.jsonObject(with: plain) as? [String: Any])
        #expect(plainObject["kind"] == nil)
    }
}
