import Foundation
import Testing
@testable import EnsembleKit

/// The `@` menu keeps the file picked with the arrow keys when the search's answer lands after the key press.
@Suite struct FileMentionChoiceTests {
    private func file(_ name: String) -> FileTreeEntry {
        FileTreeEntry(path: "/tmp/project/Sources/" + name, name: name, isDirectory: false)
    }

    @Test func theFileChosenWithTheKeysStaysHighlightedInTheNewList() {
        let answer = [file("Upload.swift"), file("UploadQueue.swift"), file("UploadTests.swift")]
        #expect(FileMentions.selection(keeping: "/tmp/project/Sources/UploadQueue.swift", in: answer) == 1)
        #expect(FileMentions.selection(keeping: "/tmp/project/Sources/UploadTests.swift", in: answer) == 2)
    }

    @Test func withoutAChoiceOrWhenTheAnswerDropsItTheFirstRowIsHighlighted() {
        let answer = [file("Upload.swift"), file("UploadQueue.swift")]
        #expect(FileMentions.selection(keeping: nil, in: answer) == 0)
        #expect(FileMentions.selection(keeping: "/tmp/project/Sources/Gone.swift", in: answer) == 0)
        #expect(FileMentions.selection(keeping: "/tmp/project/Sources/Upload.swift", in: []) == 0)
    }
}
