import Foundation
import Testing
@testable import EnsembleKit

/// OpenCode fails a turn on a model whose context is below about 10k with "Compaction summary did not match the
/// required template". The transcript says what that means instead, wherever the error comes from: the live event, a
/// failed turn in the history, the assistant message's own error, or a failed compaction.
@Suite struct EngineErrorTextTests {
    private let engineText = "Compaction summary did not match the required template"

    @Test func theTemplateErrorBecomesAPlainSentenceAndOthersStayAsTheyAre() {
        #expect(EngineErrorText.shown(engineText) == EngineErrorText.contextTooSmall)
        #expect(EngineErrorText.shown("Error: \(engineText).") == EngineErrorText.contextTooSmall)
        #expect(EngineErrorText.contextTooSmall
            == "This model's context is too small for the engine's instructions. Use a model with a larger context, or raise its context in the runtime's settings.")
        #expect(EngineErrorText.shown("401 Unauthorized") == "401 Unauthorized")
        #expect(!EngineErrorText.contextTooSmall.contains("\u{2014}"))
    }

    @Test func theLiveFailedEventCarriesThePlainSentence() {
        var decoder = EngineEventDecoder()
        let line = #"{"id":"e5","created":1,"type":"session.execution.failed","data":{"sessionID":"ses_1","error":{"type":"unknown","message":"Compaction summary did not match the required template"}},"durable":{"aggregateID":"ses_1","seq":3,"version":1}}"#
        #expect(decoder.decode(line)
            == [.event(.executionEnded(sessionID: "ses_1", outcome: "failed", error: EngineErrorText.contextTooSmall)),
                .event(.activity(sessionID: "ses_1", .failed))])
    }

    @Test func theHistoryShowsThePlainSentence() throws {
        let json = """
        {"data":[
          {"id":"msg_a","time":{"created":1,"completed":2},"type":"assistant","content":[],
           "error":{"type":"unknown","message":"\(engineText)"}},
          {"id":"msg_c","time":{"created":3},"type":"compaction","status":"failed",
           "error":{"type":"unknown","message":"\(engineText)"}},
          {"id":"msg_d","time":{"created":4},"type":"compaction","status":"failed",
           "error":{"type":"unknown","message":"out of memory"}},
          {"id":"msg_i","time":{"created":5},"type":"idle","outcome":"failed",
           "error":{"type":"unknown","message":"\(engineText)"}}
        ]}
        """
        let messages = try JSONDecoder().decode(Wire.Page<Wire.Message>.self, from: Data(json.utf8)).data
        let errors = TranscriptMapper.items(from: messages).compactMap { item -> String? in
            if case .error(_, let message) = item { return message }
            return nil
        }
        #expect(errors == [EngineErrorText.contextTooSmall, EngineErrorText.contextTooSmall,
                           "Compaction failed: out of memory", EngineErrorText.contextTooSmall])
    }
}
