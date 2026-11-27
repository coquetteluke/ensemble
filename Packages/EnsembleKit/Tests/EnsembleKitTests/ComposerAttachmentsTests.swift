import Foundation
import Testing
@testable import EnsembleKit

@Suite struct ComposerAttachmentsTests {
    private func file(_ path: String) -> URL { URL(fileURLWithPath: path) }

    @Test func aNewFileGoesAtTheEnd() {
        let files = ComposerAttachments.adding([file("/p/b.txt")], to: [file("/p/a.txt")])
        #expect(files == [file("/p/a.txt"), file("/p/b.txt")])
    }

    @Test func aFileThatIsAlreadyAttachedIsNotAddedAgain() {
        let attached = [file("/p/a.txt")]
        #expect(ComposerAttachments.adding([file("/p/a.txt")], to: attached) == attached)
        // Another spelling of the same path is the same file.
        #expect(ComposerAttachments.adding([file("/p/sub/../a.txt")], to: attached) == attached)
        // The same file twice in one drop is taken once.
        #expect(ComposerAttachments.adding([file("/p/b.txt"), file("/p/b.txt")], to: attached) == [file("/p/a.txt"), file("/p/b.txt")])
    }

    @Test func onlyFilesOnThisMacAreTaken() throws {
        let web = try #require(URL(string: "https://example.com/a.txt"))
        #expect(ComposerAttachments.adding([web, file("/p/a.txt")], to: []) == [file("/p/a.txt")])
    }

    @Test func containsKnowsAFileByAnySpellingOfItsPath() {
        let attached = [file("/p/a.txt")]
        #expect(ComposerAttachments.contains(file("/p/./a.txt"), in: attached))
        #expect(!ComposerAttachments.contains(file("/p/b.txt"), in: attached))
    }

    @Test func removingTakesOutOnlyTheNamedFiles() {
        let attached = [file("/p/a.txt"), file("/p/b.txt"), file("/p/c.txt")]
        #expect(ComposerAttachments.removing([file("/p/b.txt"), file("/p/missing.txt")], from: attached) == [file("/p/a.txt"), file("/p/c.txt")])
    }
}
