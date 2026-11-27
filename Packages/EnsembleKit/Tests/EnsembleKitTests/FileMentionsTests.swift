import Foundation
import Testing
@testable import EnsembleKit

@Suite struct FileMentionsTests {
    /// A small project in a temporary folder, removed when the test ends.
    private final class Project {
        let root: String

        init(files: [String] = ["README.md", "Package.swift", ".env", "Sources/App/Main.swift", "Sources/App/MainView.swift",
                                "Sources/App/Domain/Remainder.swift", "Sources/Kit/Store.swift", "docs/main-ideas.md",
                                "docs/My Notes/plan one.md", "node_modules/left-pad/main.js", ".git/HEAD"]) throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-mentions-" + UUID().uuidString)
            root = base.path
            for file in files {
                let path = root + "/" + file
                try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                        withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: path, contents: Data("x".utf8))
            }
        }

        deinit { try? FileManager.default.removeItem(atPath: root) }

        func relative(_ entries: [FileTreeEntry]) -> [String] {
            entries.map { FileMentions.relativePath($0.path, root: root) }
        }
    }

    private func query(_ draft: String, at cursor: Int? = nil) -> FileMentionQuery? {
        FileMentions.query(in: draft, cursor: cursor ?? draft.utf16.count)
    }

    // MARK: Finding the mention at the cursor

    @Test func anAtSignStartsAMentionAtTheStartAndAfterASpace() {
        #expect(query("@") == FileMentionQuery(text: "", location: 0, length: 1))
        #expect(query("@Main") == FileMentionQuery(text: "Main", location: 0, length: 5))
        #expect(query("look at @Sources/App") == FileMentionQuery(text: "Sources/App", location: 8, length: 12))
        #expect(query("first line\n@do") == FileMentionQuery(text: "do", location: 11, length: 3))
        #expect(query("see\t@x") == FileMentionQuery(text: "x", location: 4, length: 2))
    }

    @Test func anAtSignInsideAWordIsNotAMention() {
        #expect(query("mail luke@example.com") == nil)
        #expect(query("icon@2x") == nil)
        #expect(query("a@") == nil)
        #expect(query("no mention here") == nil)
        #expect(query("") == nil)
    }

    @Test func aMentionMayFollowAnOpeningBracketOrQuote() {
        #expect(query("(@Main") == FileMentionQuery(text: "Main", location: 1, length: 5))
        #expect(query("see [\"@do") == FileMentionQuery(text: "do", location: 6, length: 3))
        #expect(query("call(@Main") == nil)
    }

    @Test func aFileNameMayHoldAnAtSignAndBrackets() {
        #expect(query("@icon@2x.png")?.text == "icon@2x.png")
        #expect(query("@app/[id]/page")?.text == "app/[id]/page")
    }

    @Test func theWordEndsAtASpaceSoTheMenuClosesWhenTypingGoesOn() {
        #expect(query("@Main ") == nil)
        #expect(query("@Main and more") == nil)
        #expect(query("meet @ 5pm") == nil)
    }

    @Test func theQueryIsWhatIsTypedUpToTheCursorAndTheRangeIsTheWholeWord() {
        // The cursor sits after "@So" in "@Sources/App.swift, then".
        let draft = "open @Sources/App.swift, then"
        #expect(query(draft, at: 8) == FileMentionQuery(text: "So", location: 5, length: 18))
        // Right after the `@`, before a comma: only the `@` is replaced.
        #expect(query("x @, y", at: 3) == FileMentionQuery(text: "", location: 2, length: 1))
        // Before the `@` there is no mention.
        #expect(query(draft, at: 5) == nil)
    }

    @Test func positionsAreCountedInUTF16UnitsLikeATextView() {
        // The emoji is two units, the accented letter one.
        let draft = "\u{1F600} caf\u{E9} @Ma"
        #expect(query(draft) == FileMentionQuery(text: "Ma", location: 8, length: 3))
        #expect(query("@r\u{E9}sum\u{E9}")?.text == "r\u{E9}sum\u{E9}")
        #expect(query("@a\u{1F600}b", at: 2) == FileMentionQuery(text: "a", location: 0, length: 5))
    }

    @Test func aCursorOutsideTheTextFindsNothing() {
        #expect(FileMentions.query(in: "@Main", cursor: 6) == nil)
        #expect(FileMentions.query(in: "@Main", cursor: -1) == nil)
    }

    // MARK: Ranking

    private func entry(_ path: String, root: String = "/p") -> FileTreeEntry {
        FileTreeEntry(path: root + "/" + path, name: (path as NSString).lastPathComponent, isDirectory: false)
    }

    @Test func theExactNameComesFirstThenAPrefixThenTheMiddleThenTheFolder() {
        let entries = [entry("main/notes.txt"), entry("Sources/Domain/Remainder.swift"), entry("Sources/App/MainView.swift"),
                       entry("Sources/App/Deep/Down/Main.swift"), entry("main")]
        let ranked = FileMentions.rank(entries, query: "main", root: "/p").map { FileMentions.relativePath($0.path, root: "/p") }
        #expect(ranked == ["main", "Sources/App/Deep/Down/Main.swift", "Sources/App/MainView.swift",
                           "Sources/Domain/Remainder.swift", "main/notes.txt"])
    }

    @Test func tiesGoToTheShorterPathThenByPath() {
        let entries = [entry("b/Store.swift"), entry("deep/down/Store.swift"), entry("a/Store.swift")]
        let ranked = FileMentions.rank(entries, query: "store", root: "/p").map { FileMentions.relativePath($0.path, root: "/p") }
        #expect(ranked == ["a/Store.swift", "b/Store.swift", "deep/down/Store.swift"])
    }

    @Test func aTypedPathIsJudgedByItsLastPart() {
        let entries = [entry("App/Domain/Remainder.swift"), entry("App/MainView.swift"), entry("App/Main.swift")]
        let ranked = FileMentions.rank(entries, query: "App/main", root: "/p").map(\.name)
        #expect(ranked == ["Main.swift", "MainView.swift", "Remainder.swift"])
        // A path that ends in a slash has no name to judge by: the shorter path first.
        #expect(FileMentions.rank(entries, query: "App/", root: "/p").map(\.name) == ["Main.swift", "MainView.swift", "Remainder.swift"])
    }

    @Test func anEarlierAnswerIsNarrowedToWhatIsTypedNow() {
        let earlier = [entry("README.md"), entry("Sources/App/MainView.swift"), entry("Sources/App/Main.swift"), entry("docs/remains.md")]
        let narrowed = FileMentions.narrow(earlier, to: "Main", root: "/p").map { FileMentions.relativePath($0.path, root: "/p") }
        #expect(narrowed == ["Sources/App/Main.swift", "Sources/App/MainView.swift", "docs/remains.md"])
        // A typed folder narrows by the path, and nothing typed keeps the answer as it was.
        #expect(FileMentions.narrow(earlier, to: "app/", root: "/p").map(\.name) == ["Main.swift", "MainView.swift"])
        #expect(FileMentions.narrow(earlier, to: "", root: "/p") == earlier)
        #expect(FileMentions.narrow(earlier, to: "zzz", root: "/p").isEmpty)
    }

    // MARK: Finding files on disk

    @Test func candidatesAreRankedFilesFromTheFolder() throws {
        let project = try Project()
        let found = project.relative(FileMentions.candidates(root: project.root, query: "main"))
        #expect(found == ["Sources/App/Main.swift", "docs/main-ideas.md", "Sources/App/MainView.swift",
                          "Sources/App/Domain/Remainder.swift"])
        #expect(project.relative(FileMentions.candidates(root: project.root, query: "App/Main"))
                == ["Sources/App/Main.swift", "Sources/App/MainView.swift"])
        #expect(FileMentions.candidates(root: project.root, query: "nothing-like-this").isEmpty)
    }

    @Test func candidatesStopAtTheLimit() throws {
        let project = try Project()
        #expect(project.relative(FileMentions.candidates(root: project.root, query: "main", limit: 2))
                == ["Sources/App/Main.swift", "docs/main-ideas.md"])
    }

    @Test func nothingTypedListsTheTopLevelFirstAndHiddenFilesLast() throws {
        let project = try Project()
        let found = project.relative(FileMentions.candidates(root: project.root, query: ""))
        // Level by level: the top, then docs and Sources (no files of its own), then their folders in that order.
        #expect(found == ["Package.swift", "README.md", ".env", "docs/main-ideas.md", "docs/My Notes/plan one.md",
                          "Sources/App/Main.swift", "Sources/App/MainView.swift", "Sources/Kit/Store.swift",
                          "Sources/App/Domain/Remainder.swift"])
        #expect(project.relative(FileMentions.candidates(root: project.root, query: "", limit: 3)) == ["Package.swift", "README.md", ".env"])
    }

    @Test func buildOutputAndVersionControlAreNeverOffered() throws {
        let project = try Project()
        let all = project.relative(FileMentions.candidates(root: project.root, query: "", limit: 100))
        #expect(!all.contains { $0.hasPrefix("node_modules") || $0.hasPrefix(".git/") })
        #expect(!project.relative(FileMentions.candidates(root: project.root, query: "main.js")).contains("node_modules/left-pad/main.js"))
    }

    @Test func linksAreNotOffered() throws {
        let project = try Project()
        try FileManager.default.createSymbolicLink(atPath: project.root + "/MainLink.swift",
                                                   withDestinationPath: project.root + "/Sources/App/Main.swift")
        #expect(!project.relative(FileMentions.candidates(root: project.root, query: "MainLink")).contains("MainLink.swift"))
        #expect(!project.relative(FileMentions.candidates(root: project.root, query: "")).contains("MainLink.swift"))
    }

    @Test func aCancelledSearchStops() throws {
        let project = try Project()
        #expect(FileMentions.candidates(root: project.root, query: "main", isCancelled: { true }).isEmpty)
        #expect(FileMentions.candidates(root: project.root, query: "", isCancelled: { true }).isEmpty)
    }

    // MARK: Writing the mention

    @Test func aPickedFileIsWrittenAsItsPathBelowTheFolder() {
        #expect(FileMentions.reference(to: "/p/Sources/App/Main.swift", root: "/p") == "@Sources/App/Main.swift")
        #expect(FileMentions.reference(to: "/p/Sources/App/Main.swift", root: "/p/") == "@Sources/App/Main.swift")
        #expect(FileMentions.reference(to: "/p/docs/My Notes/plan one.md", root: "/p") == "@\"docs/My Notes/plan one.md\"")
        // A file outside the folder keeps its whole path, and a folder that only shares a prefix is outside.
        #expect(FileMentions.reference(to: "/elsewhere/a.txt", root: "/p") == "@/elsewhere/a.txt")
        #expect(FileMentions.reference(to: "/project/a.txt", root: "/p") == "@/project/a.txt")
    }

    @Test func thePickReplacesTheTypedWordAndASpaceFollowsAtTheEnd() throws {
        let draft = "look at @Mai"
        let found = try #require(query(draft))
        let insertion = try #require(FileMentions.insert("@Sources/App/Main.swift", for: found, in: draft))
        #expect(insertion.text == "look at @Sources/App/Main.swift ")
        #expect(insertion.replacement == "@Sources/App/Main.swift ")
        #expect(insertion.cursor == insertion.text.utf16.count)
    }

    @Test func aSpaceIsAddedBeforeALineBreakToo() throws {
        let draft = "@Mai\nsecond line"
        let found = try #require(query(draft, at: 4))
        let insertion = try #require(FileMentions.insert("@Main.swift", for: found, in: draft))
        #expect(insertion.text == "@Main.swift \nsecond line")
        #expect(insertion.cursor == 12)
    }

    @Test func anExistingSpaceIsKeptAndTheCursorMovesPastIt() throws {
        let draft = "open @Ma and run it"
        let found = try #require(query(draft, at: 8))
        let insertion = try #require(FileMentions.insert("@Main.swift", for: found, in: draft))
        #expect(insertion.text == "open @Main.swift and run it")
        #expect(insertion.replacement == "@Main.swift")
        #expect(insertion.cursor == 17)
    }

    @Test func beforePunctuationTheCursorStaysAfterTheFile() throws {
        let draft = "(see @Ma)"
        let found = try #require(query(draft, at: 8))
        let insertion = try #require(FileMentions.insert("@Main.swift", for: found, in: draft))
        #expect(insertion.text == "(see @Main.swift)")
        #expect(insertion.cursor == 16)
    }

    @Test func thePickReplacesTheWholeWordAlsoPastTheCursor() throws {
        let draft = "open @Sources/App.swift, then"
        let found = try #require(query(draft, at: 8))
        let insertion = try #require(FileMentions.insert("@Sources/App/Main.swift", for: found, in: draft))
        #expect(insertion.text == "open @Sources/App/Main.swift, then")
    }

    @Test func aQueryThatNoLongerFitsTheDraftInsertsNothing() {
        let stale = FileMentionQuery(text: "Mai", location: 8, length: 4)
        #expect(FileMentions.insert("@Main.swift", for: stale, in: "short") == nil)
        #expect(FileMentions.insert("@Main.swift", for: stale, in: "look at something else") == nil)
    }

    // MARK: When the menu is open

    @Test func theMenuOpensWhileTypingAndFollowsTheWord() {
        var state = FileMentionState()
        state.textChanged("see @", cursor: 5)
        #expect(state.query == FileMentionQuery(text: "", location: 4, length: 1))
        state.cursorMoved("see @M", cursor: 6)
        state.textChanged("see @M", cursor: 6)
        #expect(state.query?.text == "M")
        // A space ends the word.
        state.textChanged("see @M ", cursor: 7)
        #expect(state.query == nil)
    }

    @Test func theOrderOfTheTwoNoticesDoesNotMatter() {
        var textFirst = FileMentionState()
        textFirst.textChanged("@a", cursor: 2)
        textFirst.cursorMoved("@a", cursor: 2)
        var cursorFirst = FileMentionState()
        cursorFirst.cursorMoved("@a", cursor: 2)
        cursorFirst.textChanged("@a", cursor: 2)
        #expect(textFirst == cursorFirst)
        #expect(textFirst.query?.text == "a")
    }

    @Test func movingTheCursorIntoAnOldMentionDoesNotOpenTheMenu() {
        var state = FileMentionState()
        state.cursorMoved("see @Main.swift there", cursor: 9)
        #expect(state.query == nil)
        // Typing in it does.
        state.textChanged("see @Mainx.swift there", cursor: 10)
        #expect(state.query?.text == "Mainx")
    }

    @Test func movingTheCursorOutOfTheWordClosesTheMenu() {
        var state = FileMentionState()
        state.textChanged("see @Main", cursor: 9)
        state.cursorMoved("see @Main", cursor: 7)
        #expect(state.query?.text == "Ma")
        state.cursorMoved("see @Main", cursor: 2)
        #expect(state.query == nil)
        // Selecting text closes it as well.
        state.textChanged("see @Main", cursor: 9)
        state.cursorMoved("see @Main", cursor: nil)
        #expect(state.query == nil)
    }

    @Test func escapeKeepsTheMenuClosedForThatWord() {
        var state = FileMentionState()
        state.textChanged("ping @lu", cursor: 8)
        state.dismiss()
        #expect(state.query == nil)
        state.cursorMoved("ping @luk", cursor: 9)
        state.textChanged("ping @luk", cursor: 9)
        #expect(state.query == nil)
        // A new word opens the menu again.
        state.textChanged("ping @luk ", cursor: 10)
        state.textChanged("ping @luk @", cursor: 11)
        #expect(state.query == FileMentionQuery(text: "", location: 10, length: 1))
    }

    @Test func leavingADismissedWordAndComingBackOpensItAgain() {
        var state = FileMentionState()
        state.textChanged("ping @lu", cursor: 8)
        state.dismiss()
        state.cursorMoved("ping @lu", cursor: 0)
        state.cursorMoved("ping @lu", cursor: 8)
        #expect(state.query == nil)
        state.textChanged("ping @luk", cursor: 9)
        #expect(state.query?.text == "luk")
    }

    @Test func aDraftChangedFromOutsideClosesTheMenuUnlessTheWordIsStillThere() {
        var state = FileMentionState()
        state.textChanged("see @Ma", cursor: 7)
        state.reconcile(with: "see @Ma")
        #expect(state.query?.text == "Ma")
        state.reconcile(with: "")
        #expect(state.query == nil)
        state.textChanged("see @Ma", cursor: 7)
        state.reconcile(with: "say @Mo and more")
        #expect(state.query == nil)
    }

    @Test func closeForgetsEverything() {
        var state = FileMentionState()
        state.textChanged("@a", cursor: 2)
        state.dismiss()
        state.close()
        #expect(state == FileMentionState())
    }
}
