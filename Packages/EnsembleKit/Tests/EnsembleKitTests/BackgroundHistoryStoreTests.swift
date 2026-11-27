import Foundation
import Testing
@testable import EnsembleKit

/// The Finished group of the Background list is still there after a relaunch.
@MainActor
@Suite struct BackgroundHistoryStoreTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000.25)

    private func item(_ id: String, kind: BackgroundWorkItem.Kind = .shell, detail: String? = nil, open: String? = nil,
                      root: String? = "s1", started: TimeInterval? = 0) -> BackgroundWorkItem {
        BackgroundWorkItem(id: id, kind: kind, title: "Title of \(id)", detail: detail, openSessionID: open, rootSessionID: root,
                           started: started.map { start.addingTimeInterval($0) })
    }

    /// A folder of its own for one test, removed afterwards.
    private func withFile(_ body: (URL) throws -> Void) rethrows {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-background-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appendingPathComponent("background-finished.json"))
    }

    @Test func finishedRowsAreThereAgainAfterARelaunch() throws {
        try withFile { url in
            let first = BackgroundHistoryStore(fileURL: url, now: start)
            #expect(first.history.finished.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: url.path), "nothing is written until something finished")
            first.update(running: [item("subagent:c1", kind: .subagent, detail: "general-purpose", open: "c1"),
                                   item("task:sh1", open: "s1", started: 10),
                                   item("task:wf", kind: .task, root: nil, started: nil)], at: start.addingTimeInterval(10))
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #expect(first.update(running: [item("task:sh1", open: "s1", started: 10)], at: start.addingTimeInterval(42.5)))
            #expect(first.update(running: [], at: start.addingTimeInterval(90)))
            #expect(first.history.finished.map(\.item.id) == ["task:sh1", "subagent:c1", "task:wf"])
            #expect(first.saveError == nil)

            // The app is quit and opened again an hour later.
            let second = BackgroundHistoryStore(fileURL: url, now: start.addingTimeInterval(3600))
            #expect(second.history.finished == first.history.finished, "the same rows, in the same order")
            let subagent = try #require(second.history.finished.first { $0.item.id == "subagent:c1" })
            #expect(subagent.item.kind == .subagent)
            #expect(subagent.item.title == "Title of subagent:c1")
            #expect(subagent.item.detail == "general-purpose")
            #expect(subagent.item.openSessionID == "c1")
            #expect(subagent.item.rootSessionID == "s1")
            #expect(subagent.duration == 42.5)
            #expect(subagent.finished == start.addingTimeInterval(42.5))
            let unknownStart = try #require(second.history.finished.first { $0.item.id == "task:wf" })
            #expect(unknownStart.duration == nil)
            #expect(unknownStart.item.rootSessionID == nil)

            // New work that ends after the relaunch goes on top of the saved rows, and is saved with them.
            second.update(running: [item("task:sh2", started: 4000)], at: start.addingTimeInterval(4000))
            second.update(running: [], at: start.addingTimeInterval(4030))
            #expect(second.history.finished.map(\.item.id) == ["task:sh2", "task:sh1", "subagent:c1", "task:wf"])
            #expect(BackgroundHistoryStore(fileURL: url, now: start.addingTimeInterval(5000)).history.finished == second.history.finished)
        }
    }

    @Test func clearEmptiesTheSavedGroupToo() throws {
        try withFile { url in
            let first = BackgroundHistoryStore(fileURL: url, now: start)
            first.update(running: [item("a"), item("b")], at: start)
            first.update(running: [item("b")], at: start.addingTimeInterval(5))
            #expect(BackgroundHistoryStore(fileURL: url, now: start).history.finished.count == 1)
            first.clearFinished()
            #expect(first.history.finished.isEmpty)
            #expect(BackgroundHistoryStore(fileURL: url, now: start).history.finished.isEmpty)
            // What still runs was not forgotten by Clear.
            first.update(running: [], at: start.addingTimeInterval(9))
            #expect(BackgroundHistoryStore(fileURL: url, now: start).history.finished.map(\.item.id) == ["b"])
        }
    }

    @Test func rowsThatFinishedMoreThanAWeekAgoAreNotBroughtBack() throws {
        try withFile { url in
            let first = BackgroundHistoryStore(fileURL: url, now: start)
            first.update(running: [item("old"), item("recent")], at: start)
            first.update(running: [item("recent")], at: start.addingTimeInterval(60))
            first.update(running: [], at: start.addingTimeInterval(3 * 86_400))
            let week = BackgroundHistoryStore.keepFor
            #expect(BackgroundHistoryStore(fileURL: url, now: start.addingTimeInterval(60 + week)).history.finished.map(\.item.id)
                == ["recent", "old"], "exactly a week old is kept")
            #expect(BackgroundHistoryStore(fileURL: url, now: start.addingTimeInterval(61 + week)).history.finished.map(\.item.id)
                == ["recent"])
            #expect(BackgroundHistoryStore(fileURL: url, now: start.addingTimeInterval(4 * 86_400 + week)).history.finished.isEmpty)
        }
    }

    @Test func theLimitHoldsAcrossLaunches() throws {
        try withFile { url in
            let first = BackgroundHistoryStore(fileURL: url, limit: 3, now: start)
            for index in 0..<5 {
                first.update(running: [item("row\(index)", started: Double(index))], at: start.addingTimeInterval(Double(index)))
                first.update(running: [], at: start.addingTimeInterval(Double(index) + 0.5))
            }
            #expect(first.history.finished.map(\.item.id) == ["row4", "row3", "row2"])
            #expect(BackgroundHistoryStore(fileURL: url, limit: 3, now: start).history.finished.map(\.item.id) == ["row4", "row3", "row2"])
            #expect(BackgroundHistoryStore(fileURL: url, limit: 2, now: start).history.finished.map(\.item.id) == ["row4", "row3"])
        }
    }

    @Test func aFileThatCannotBeReadStartsEmptyAndIsReplacedByTheNextSave() throws {
        try withFile { url in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("not json".utf8).write(to: url)
            let store = BackgroundHistoryStore(fileURL: url, now: start)
            #expect(store.history.finished.isEmpty)
            store.update(running: [item("a")], at: start)
            store.update(running: [], at: start.addingTimeInterval(1))
            #expect(BackgroundHistoryStore(fileURL: url, now: start).history.finished.map(\.item.id) == ["a"])

            // A row of a kind this version does not know is skipped; the rest of the file is read.
            let body = #"{"version":1,"finished":[{"id":"x","kind":"hologram","title":"X","finished":0},"#
                + #"{"id":"y","kind":"shell","title":"Y","finished":\#(start.timeIntervalSinceReferenceDate)}]}"#
            try Data(body.utf8).write(to: url)
            #expect(BackgroundHistoryStore(fileURL: url, now: start).history.finished.map(\.item.id) == ["y"])
        }
    }

    @Test func withoutAFileNothingIsSaved() {
        let store = BackgroundHistoryStore()
        #expect(store.fileURL == nil)
        store.update(running: [item("a")], at: start)
        #expect(store.update(running: [], at: start.addingTimeInterval(1)))
        #expect(store.history.finished.map(\.item.id) == ["a"])
        store.clearFinished()
        #expect(store.history.finished.isEmpty)
        #expect(store.saveError == nil)
    }

    @Test func theSavedFileIsReadableOnlyByTheUser() throws {
        try withFile { url in
            let store = BackgroundHistoryStore(fileURL: url, now: start)
            store.update(running: [item("a")], at: start)
            store.update(running: [], at: start.addingTimeInterval(1))
            let mode = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
            #expect(mode.intValue & 0o077 == 0)
        }
    }

    @Test func theRealFileIsOnlyForTheAppItself() throws {
        // The test runner is not an app: no file, whatever else is said.
        #expect(BackgroundHistoryStore.defaultURL(isPreview: false) == nil)
        #expect(BackgroundHistoryStore.defaultURL(isPreview: true) == nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-fake-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let appURL = folder.appendingPathComponent("Ensemble.app")
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        let app = try #require(Bundle(url: appURL))
        #expect(BackgroundHistoryStore.defaultURL(isPreview: false, bundle: app)?.lastPathComponent == "background-finished.json")
        #expect(BackgroundHistoryStore.defaultURL(isPreview: false, bundle: app)?.deletingLastPathComponent().path == EnsembleSupportFolder.url.path)
        #expect(BackgroundHistoryStore.defaultURL(isPreview: true, bundle: app) == nil, "sample data never reaches the real file")
    }
}
