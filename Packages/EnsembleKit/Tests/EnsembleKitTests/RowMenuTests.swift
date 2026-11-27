import Foundation
import Testing
@testable import EnsembleKit

/// The secondary-click menus of the shared views: the groups the Mac app's own menu draws, and a file link's entries.
@MainActor @Suite struct RowMenuTests {
    @Test func runsOfPlainEntriesAndEachSubmenuBecomeGroupsInOrder() {
        let entries = [
            RowMenuEntry(id: "viewer", title: "Open in file viewer") {},
            RowMenuEntry(id: "open-in", title: "Open in", children: [
                RowMenuEntry(id: "zed", title: "Zed") {},
                RowMenuEntry(id: "more", title: "More", children: [RowMenuEntry(id: "xcode", title: "Xcode") {}]),
            ]),
            RowMenuEntry(id: "copy", title: "Copy path") {},
            RowMenuEntry(id: "reveal", title: "Reveal in Finder") {},
        ]
        let groups = RowMenuEntry.groups(entries)
        #expect(groups.map(\.id) == ["run-viewer", "open-in", "run-copy"])
        #expect(groups.map(\.title) == [nil, "Open in", nil])
        #expect(groups.map { $0.entries.map(\.id) } == [["viewer"], ["zed", "xcode"], ["copy", "reveal"]])
        // Every row of the menu without submenus is something to do.
        #expect(groups.allSatisfy { $0.entries.allSatisfy(\.children.isEmpty) })
    }

    @Test func aSubmenuWithNothingInItIsLeftOut() {
        let groups = RowMenuEntry.groups([
            RowMenuEntry(id: "open-in", title: "Open in", children: []),
            RowMenuEntry(id: "copy", title: "Copy path") {},
        ])
        // No editor installed: "Open in" has no children, so it is a plain entry with no action, greyed out.
        #expect(groups.map(\.id) == ["run-open-in"])
        #expect(groups.first?.entries.first?.action == nil)
        #expect(RowMenuEntry.groups([]).isEmpty)
    }

    @Test func aFileLinkEntryActsOnlyWhileTheFileIsThere() {
        let file = FileState()
        let item = FileLinkMenuItem(id: "open-in", title: "Open in", symbol: "arrow.up.forward.app", children: [
            FileLinkMenuItem(id: "zed", title: "Zed") { file.opened.append("zed") },
            FileLinkMenuItem(id: "none", title: "No action"),
        ])
        let entry = RowMenuEntry(item) { file.there }
        #expect(entry.id == "open-in" && entry.title == "Open in" && entry.symbol == "arrow.up.forward.app")
        #expect(entry.children.map(\.id) == ["zed", "none"])
        #expect(entry.children[1].action == nil)

        entry.children[0].action?()
        #expect(file.opened == ["zed"])
        file.there = false
        entry.children[0].action?()
        #expect(file.opened == ["zed"])
    }

    @MainActor private final class FileState {
        var opened: [String] = []
        var there = true
    }
}
