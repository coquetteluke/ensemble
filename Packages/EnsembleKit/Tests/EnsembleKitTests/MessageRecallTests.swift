import Foundation
import Testing
@testable import EnsembleKit

@Suite struct MessageRecallTests {
    private let history = [SentMessage(text: "third"), SentMessage(text: "second"), SentMessage(text: "first")]

    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/ensemble-recall/" + name) }

    private func user(_ id: String, _ text: String) -> TranscriptItem {
        .user(id: id, text: text, date: Date(timeIntervalSince1970: 0))
    }

    // MARK: History

    @Test func historyIsYourMessagesNewestFirst() {
        let items: [TranscriptItem] = [
            user("u1", "first"),
            .agentText(id: "a1", text: "Done.", agentID: nil, streaming: false),
            .notice(id: "n1", text: "Compacting conversation"),
            user("u2", "second"),
            .error(id: "e1", message: "Not sent."),
        ]
        #expect(MessageRecall.history(items: items).map(\.text) == ["second", "first"])
    }

    @Test func queuedMessagesComeBeforeTheTranscript() {
        let queued = [QueuedMessage(text: "queued first"), QueuedMessage(text: "queued last")]
        let recalled = MessageRecall.history(items: [user("u1", "sent")], queued: queued)
        #expect(recalled.map(\.text) == ["queued last", "queued first", "sent"])
    }

    @Test func aMessageSentTwiceInARowCountsOnce() {
        let items = [user("u1", "go on"), user("u2", "run the tests"), user("u3", "go on"), user("u4", "go on")]
        #expect(MessageRecall.history(items: items).map(\.text) == ["go on", "run the tests", "go on"])
    }

    @Test func historyCarriesTheFilesStillOnThisMac() {
        let kept = url("kept.png")
        let gone = url("gone.png")
        let attachments = ["u1": MessageAttachments.forFiles([kept, gone])]
        let recalled = MessageRecall.history(items: [user("u1", "look")], attachments: attachments,
                                             fileExists: { $0 == kept.path })
        #expect(recalled == [SentMessage(text: "look", files: [kept])])
    }

    @Test func aMessageWithNothingLeftIsSkipped() {
        let gone = url("gone.png")
        let attachments = ["u2": MessageAttachments.forFiles([gone]), "u3": MessageAttachments.forFiles([url("here.png")])]
        let items = [user("u1", "text"), user("u2", ""), user("u3", "  ")]
        let recalled = MessageRecall.history(items: items, attachments: attachments, fileExists: { !$0.hasSuffix("gone.png") })
        #expect(recalled == [SentMessage(text: "", files: [url("here.png")]), SentMessage(text: "text")])
    }

    // MARK: Walking back and forward

    @Test func commandUpInAnEmptyBoxShowsTheLastMessageThenOlderOnes() {
        var recall = MessageRecall()
        #expect(recall.older(draft: "", attached: [], history: history) == .show(.init(text: "third")))
        #expect(recall.position == 0)
        #expect(recall.older(draft: "third", attached: [], history: history) == .show(.init(text: "second")))
        #expect(recall.older(draft: "second", attached: [], history: history) == .show(.init(text: "first")))
        #expect(recall.position == 2)
    }

    @Test func theOldestMessageStaysWhenThereIsNothingOlder() {
        var recall = MessageRecall()
        _ = recall.older(draft: "", attached: [], history: [SentMessage(text: "only")])
        #expect(recall.older(draft: "only", attached: [], history: [SentMessage(text: "only")]) == .unchanged)
        #expect(recall.position == 0)
    }

    @Test func commandDownGoesForwardAndEndsOnTheEmptyBox() {
        var recall = MessageRecall()
        _ = recall.older(draft: "", attached: [], history: history)
        _ = recall.older(draft: "third", attached: [], history: history)
        #expect(recall.newer(draft: "second", attached: [], history: history) == .show(.init(text: "third")))
        #expect(recall.newer(draft: "third", attached: [], history: history) == .show(.init(text: "")))
        #expect(recall.position == nil)
        // Out of recall, Command-Down is the usual key again.
        #expect(recall.newer(draft: "", attached: [], history: history) == .notHandled)
    }

    @Test func aBoxWithTypedTextIsLeftAlone() {
        var recall = MessageRecall()
        #expect(recall.older(draft: "half a thought", attached: [], history: history) == .notHandled)
        #expect(recall.newer(draft: "half a thought", attached: [], history: history) == .notHandled)
        #expect(recall.position == nil)
    }

    @Test func aBoxWithOnlySpacesCountsAsEmpty() {
        var recall = MessageRecall()
        #expect(recall.older(draft: " \n", attached: [], history: history) == .show(.init(text: "third")))
    }

    @Test func nothingSentMeansNothingToRecall() {
        var recall = MessageRecall()
        #expect(recall.older(draft: "", attached: [], history: []) == .notHandled)
        #expect(recall.position == nil)
    }

    @Test func typingInARecalledMessageLeavesRecall() {
        var recall = MessageRecall()
        _ = recall.older(draft: "", attached: [], history: history)
        // The recalled text was edited: both keys move the cursor again and the edit is kept.
        #expect(!recall.isRecalling(draft: "third, but shorter", attached: []))
        #expect(recall.older(draft: "third, but shorter", attached: [], history: history) == .notHandled)
        #expect(recall.position == nil)
        #expect(recall.newer(draft: "third, but shorter", attached: [], history: history) == .notHandled)
    }

    @Test func afterSendingTheNextCommandUpStartsAtTheNewestAgain() {
        var recall = MessageRecall()
        _ = recall.older(draft: "", attached: [], history: history)
        _ = recall.older(draft: "third", attached: [], history: history)
        // "second" was sent again: the box is empty and the history has a new first entry.
        let after = [SentMessage(text: "second")] + history
        #expect(recall.older(draft: "", attached: [], history: after) == .show(.init(text: "second")))
        #expect(recall.position == 0)
    }

    // MARK: A history that changes under the recall

    @Test func commandDownAfterEveryMessageWentAwayEndsOnTheEmptyBox() {
        let notes = url("notes.md")
        let withFiles = [SentMessage(text: "third"), SentMessage(text: "second", files: [notes]), SentMessage(text: "first")]
        var recall = MessageRecall()
        _ = recall.older(draft: "", attached: [], history: withFiles)
        _ = recall.older(draft: "third", attached: [], history: withFiles)
        // The conversation was rewound to its start while "second" was in the box: there is no newer message left.
        #expect(recall.newer(draft: "second", attached: [notes], history: []) == .show(.init(text: "", removeFiles: [notes])))
        #expect(recall.position == nil)
    }

    @Test func commandDownInAShorterHistoryShowsItsNearestMessage() {
        var recall = MessageRecall()
        _ = recall.older(draft: "", attached: [], history: history)
        _ = recall.older(draft: "third", attached: [], history: history)
        _ = recall.older(draft: "second", attached: [], history: history)
        // Two of the three messages are gone; the one left is the newest there is.
        #expect(recall.newer(draft: "first", attached: [], history: [SentMessage(text: "third")]) == .show(.init(text: "third")))
        #expect(recall.position == 0)
    }

    @Test func commandUpInAShorterHistoryStaysOnTheMessageShown() {
        var recall = MessageRecall()
        _ = recall.older(draft: "", attached: [], history: history)
        _ = recall.older(draft: "third", attached: [], history: history)
        #expect(recall.older(draft: "second", attached: [], history: []) == .unchanged)
        #expect(recall.older(draft: "second", attached: [], history: [SentMessage(text: "third")]) == .unchanged)
    }

    // MARK: Files

    @Test func aRecalledMessageBringsItsFilesAndTheNextOneTakesThemOut() {
        let picture = url("design.png")
        let notes = url("notes.md")
        let withFiles = [SentMessage(text: "newest", files: [notes]), SentMessage(text: "older", files: [picture])]
        var recall = MessageRecall()
        #expect(recall.older(draft: "", attached: [], history: withFiles) == .show(.init(text: "newest", addFiles: [notes])))
        #expect(recall.older(draft: "newest", attached: [notes], history: withFiles)
                == .show(.init(text: "older", removeFiles: [notes], addFiles: [picture])))
        #expect(recall.newer(draft: "older", attached: [picture], history: withFiles)
                == .show(.init(text: "newest", removeFiles: [picture], addFiles: [notes])))
        #expect(recall.newer(draft: "newest", attached: [notes], history: withFiles)
                == .show(.init(text: "", removeFiles: [notes])))
    }

    @Test func filesAttachedBeforeRecallAreNeverTakenOut() {
        let mine = url("mine.txt")
        let withFiles = [SentMessage(text: "newest", files: [mine]), SentMessage(text: "older")]
        var recall = MessageRecall()
        // The file was attached by hand before Command-Up: recall adds nothing and removes nothing.
        #expect(recall.older(draft: "", attached: [mine], history: withFiles) == .show(.init(text: "newest")))
        #expect(recall.older(draft: "newest", attached: [mine], history: withFiles) == .show(.init(text: "older")))
        #expect(recall.newer(draft: "older", attached: [mine], history: withFiles) == .show(.init(text: "newest")))
        #expect(recall.newer(draft: "newest", attached: [mine], history: withFiles) == .show(.init(text: "")))
    }

    @Test func aFileBothMessagesCarryStaysAttached() {
        let shared = url("shared.png")
        let extra = url("extra.png")
        let withFiles = [SentMessage(text: "newest", files: [shared]), SentMessage(text: "older", files: [shared, extra])]
        var recall = MessageRecall()
        _ = recall.older(draft: "", attached: [], history: withFiles)
        #expect(recall.older(draft: "newest", attached: [shared], history: withFiles)
                == .show(.init(text: "older", addFiles: [extra])))
        // Leaving recall takes out both files it brought.
        _ = recall.newer(draft: "older", attached: [shared, extra], history: withFiles)
        #expect(recall.newer(draft: "newest", attached: [shared], history: withFiles) == .show(.init(text: "", removeFiles: [shared])))
    }

    @Test func removingARecalledFileLeavesRecall() {
        let picture = url("design.png")
        let withFiles = [SentMessage(text: "newest", files: [picture]), SentMessage(text: "older")]
        var recall = MessageRecall()
        _ = recall.older(draft: "", attached: [], history: withFiles)
        #expect(recall.isRecalling(draft: "newest", attached: [picture]))
        #expect(!recall.isRecalling(draft: "newest", attached: []))
        #expect(recall.older(draft: "newest", attached: [], history: withFiles) == .notHandled)
    }

    @Test func resetForgetsTheRecall() {
        var recall = MessageRecall()
        _ = recall.older(draft: "", attached: [], history: history)
        recall.reset()
        #expect(recall == MessageRecall())
        #expect(recall.newer(draft: "third", attached: [], history: history) == .notHandled)
    }
}
