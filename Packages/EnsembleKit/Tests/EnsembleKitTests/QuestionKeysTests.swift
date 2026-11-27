import Foundation
import Testing
@testable import EnsembleKit

@Suite struct QuestionKeysTests {
    @Test func returnAndEnterConfirm() {
        #expect(QuestionKeys.answer(for: "\r") == .confirm)
        #expect(QuestionKeys.answer(for: "\u{3}") == .confirm)
    }

    @Test func escapeCancels() {
        #expect(QuestionKeys.answer(for: "\u{1B}") == .cancel)
        #expect(QuestionKeys.answer(for: "\u{1B}", typing: true) == .cancel)
    }

    @Test func spaceAndOtherKeysDoNotAnswer() {
        // Space is too easy to hit for a question that deletes or trusts something.
        for key in [" ", "y", "n", "d", "\t", "\u{F700}", "\u{F701}", "1"] as [Character] {
            #expect(QuestionKeys.answer(for: key) == nil, "\(key.unicodeScalars.map(\.value))")
        }
    }

    @Test func returnWhileTypingBelongsToTheField() {
        // The message box or a text field has the keyboard: Return sends or submits there, it does not answer.
        #expect(QuestionKeys.answer(for: "\r", typing: true) == nil)
        #expect(QuestionKeys.answer(for: "\u{3}", typing: true) == nil)
    }

    @Test func escapeClosesAPageOnlyWithNoPopoverOverIt() {
        #expect(QuestionKeys.escapeClosesPage(popoverOpen: false))
        #expect(!QuestionKeys.escapeClosesPage(popoverOpen: true))
    }
}
