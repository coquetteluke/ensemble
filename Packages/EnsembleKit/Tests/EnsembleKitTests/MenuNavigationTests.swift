import Foundation
import Testing
@testable import EnsembleKit

@Suite struct MenuNavigationTests {
    private let rows = ["project", "state", "date"]

    @Test func arrowKeysReturnAndSpaceAreTheOnlyKeysThatMove() {
        #expect(MenuNavigation.move(for: "\u{F700}") == .up)
        #expect(MenuNavigation.move(for: "\u{F701}") == .down)
        #expect(MenuNavigation.move(for: "\r") == .activate)
        #expect(MenuNavigation.move(for: "\u{3}") == .activate)
        #expect(MenuNavigation.move(for: " ") == .activate)
        // Left, Right and letters stay with whatever has the keyboard (the message box keeps typing).
        for key in ["\u{F702}", "\u{F703}", "a", "p", "1", "\t"] as [Character] {
            #expect(MenuNavigation.move(for: key) == nil, "\(key.unicodeScalars.map(\.value))")
        }
    }

    @Test func downFromNothingLandsOnTheFirstRowAndUpOnTheLast() {
        #expect(MenuNavigation.highlight(after: .down, from: nil, in: rows) == "project")
        #expect(MenuNavigation.highlight(after: .up, from: nil, in: rows) == "date")
    }

    @Test func downAndUpMoveOneRow() {
        #expect(MenuNavigation.highlight(after: .down, from: "project", in: rows) == "state")
        #expect(MenuNavigation.highlight(after: .down, from: "state", in: rows) == "date")
        #expect(MenuNavigation.highlight(after: .up, from: "date", in: rows) == "state")
        #expect(MenuNavigation.highlight(after: .up, from: "state", in: rows) == "project")
    }

    @Test func theHighlightWrapsAtBothEnds() {
        #expect(MenuNavigation.highlight(after: .down, from: "date", in: rows) == "project")
        #expect(MenuNavigation.highlight(after: .up, from: "project", in: rows) == "date")
    }

    @Test func aHighlightThatLeftTheListStartsOver() {
        // The row was greyed out or removed while the menu was open.
        #expect(MenuNavigation.highlight(after: .down, from: "gone", in: rows) == "project")
        #expect(MenuNavigation.highlight(after: .up, from: "gone", in: rows) == "date")
    }

    @Test func activateKeepsTheHighlightAndNeverInventsOne() {
        #expect(MenuNavigation.highlight(after: .activate, from: "state", in: rows) == "state")
        #expect(MenuNavigation.highlight(after: .activate, from: nil, in: rows) == nil)
        #expect(MenuNavigation.highlight(after: .activate, from: "gone", in: rows) == nil)
    }

    @Test func anEmptyMenuHasNoHighlight() {
        let none: [String] = []
        for move in [MenuNavigation.Move.up, .down, .activate] {
            #expect(MenuNavigation.highlight(after: move, from: "project", in: none) == nil)
            #expect(MenuNavigation.highlight(after: move, from: nil, in: none) == nil)
        }
    }

    @Test func aMenuOfOneRowStaysOnIt() {
        #expect(MenuNavigation.highlight(after: .down, from: "only", in: ["only"]) == "only")
        #expect(MenuNavigation.highlight(after: .up, from: "only", in: ["only"]) == "only")
    }
}
