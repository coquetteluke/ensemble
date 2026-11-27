import Testing
@testable import EnsembleKit

/// Next Session and Previous Session when the sidebar's rows offer nowhere to go: every folder folded, or a search
/// that shows only the open session. They step through every session instead of doing nothing.
@Suite struct SessionCyclingSidebarTests {
    private let all = ["a", "b", "c", "d"]

    @Test func theRowsOnScreenComeFirstWhenTheyOfferAnotherSession() {
        let visible = ["b", "d"]
        #expect(SessionCycling.neighbour(of: "b", visible: visible, all: all, step: 1) == "d")
        #expect(SessionCycling.neighbour(of: "b", visible: visible, all: all, step: -1) == "d")
        #expect(SessionCycling.neighbour(of: "d", visible: visible, all: all, step: 1) == "b")
        // The open session has no row (its folder is folded): the first or last row.
        #expect(SessionCycling.neighbour(of: "a", visible: visible, all: all, step: 1) == "b")
        #expect(SessionCycling.neighbour(of: "a", visible: visible, all: all, step: -1) == "d")
    }

    @Test func everyFolderFoldedStepsThroughEverySession() {
        #expect(SessionCycling.neighbour(of: "b", visible: [], all: all, step: 1) == "c")
        #expect(SessionCycling.neighbour(of: "b", visible: [], all: all, step: -1) == "a")
        #expect(SessionCycling.neighbour(of: "d", visible: [], all: all, step: 1) == "a")
        #expect(SessionCycling.neighbour(of: nil, visible: [], all: all, step: -1) == "d")
    }

    @Test func aSearchShowingOnlyTheOpenSessionStepsThroughEverySession() {
        #expect(SessionCycling.neighbour(of: "c", visible: ["c"], all: all, step: 1) == "d")
        #expect(SessionCycling.neighbour(of: "c", visible: ["c"], all: all, step: -1) == "b")
    }

    @Test func withNoOtherSessionThereIsNowhereToGo() {
        #expect(SessionCycling.neighbour(of: "a", visible: ["a"], all: ["a"], step: 1) == nil)
        #expect(SessionCycling.neighbour(of: "a", visible: [], all: ["a"], step: -1) == nil)
        #expect(SessionCycling.neighbour(of: nil, visible: [], all: [], step: 1) == nil)
    }
}
