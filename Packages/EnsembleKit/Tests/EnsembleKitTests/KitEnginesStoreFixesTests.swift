import Foundation
import Testing
@testable import EnsembleKit

/// Changed files for turns the engine's diff cannot cover, and which sessions still run after a reconnect.
@Suite struct OpenCodeSyntheticTurnFilesTests {
    private func stubClient(_ handler: @escaping StubURLProtocol.Handler) -> (OpenCodeClient, String) {
        let host = "stub-\(UUID().uuidString.lowercased()).test"
        StubURLProtocol.register(host: host, handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let client = OpenCodeClient(baseURL: URL(string: "http://\(host):4096")!, password: "secret", configuration: configuration)
        return (client, host)
    }

    private static func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
    }

    private static func prompt(_ id: String, _ type: String, at created: Int) -> String {
        #"{"id":"\#(id)","type":"\#(type)","time":{"created":\#(created)},"text":"x"}"#
    }

    private static func idle(_ id: String, at created: Int) -> String {
        #"{"id":"\#(id)","type":"idle","time":{"created":\#(created)},"outcome":"completed"}"#
    }

    /// An assistant reply with one completed edit tool that changed `files` (path, status, additions, deletions).
    private static func edit(_ id: String, at created: Int, _ files: [(String, String, Int, Int)]) -> String {
        let entries = files.map { file, status, added, removed in
            #"{"file":"\#(file)","patch":"patch \#(file) \#(id)","status":"\#(status)","additions":\#(added),"deletions":\#(removed)}"#
        }.joined(separator: ",")
        return #"{"id":"\#(id)","type":"assistant","time":{"created":\#(created)},"content":[{"type":"tool","id":"t-\#(id)","name":"edit","#
            + #""state":{"status":"completed","input":{},"metadata":{"files":[\#(entries)]}}}]}"#
    }

    private static func decode(_ messages: [String]) throws -> [Wire.Message] {
        try JSONDecoder().decode(Wire.Page<Wire.Message>.self, from: Data(#"{"data":[\#(messages.joined(separator: ","))]}"#.utf8)).data
    }

    /// A session stub over `messages` (oldest first) whose turn diff answers `diff`.
    private func sessionClient(_ messages: [(id: String, type: String, json: String)], diff: String) -> (OpenCodeClient, String) {
        stubClient { request in
            let query = Self.query(request.url)
            switch request.url.path {
            case "/api/session/ses_1":
                return (200, #"{"data":{"id":"ses_1","time":{"created":1,"updated":1}}}"#)
            case "/api/session/ses_1/message":
                var picked = messages.filter { query["type"] == nil || $0.type == query["type"] }
                if query["order"] == "desc" { picked.reverse() }
                if let limit = query["limit"].flatMap(Int.init) { picked = Array(picked.prefix(limit)) }
                return (200, #"{"data":[\#(picked.map(\.json).joined(separator: ","))]}"#)
            case "/api/session/ses_1/diff":
                return (200, diff)
            default:
                return (404, #"{"_tag":"NotFound","message":"no stub"}"#)
            }
        }
    }

    @Test func aSessionWithOnlySyntheticPromptsListsWhatItsEditsChanged() async throws {
        let (client, host) = sessionClient([
            ("s1", "synthetic", Self.prompt("s1", "synthetic", at: 1)),
            ("a1", "assistant", Self.edit("a1", at: 2, [("Sources/App.swift", "modified", 3, 1), ("new.txt", "added", 5, 0)])),
            ("i1", "idle", Self.idle("i1", at: 3)),
        ], diff: #"{"data":[]}"#)
        let changes = try await client.changedFiles("ses_1")
        #expect(changes.map(\.path) == ["Sources/App.swift", "new.txt"])
        #expect(changes.map(\.kind) == [.modified, .added])
        #expect(changes.first?.additions == 3)
        #expect(changes.first?.diff == "patch Sources/App.swift a1")
        #expect(!StubURLProtocol.requests(host: host).contains { $0.url.path.hasSuffix("/diff") })
    }

    @Test func aTurnASyntheticPromptStartedAfterYourLastOneIsAdded() async throws {
        let (client, host) = sessionClient([
            ("u1", "user", Self.prompt("u1", "user", at: 1)),
            ("a1", "assistant", Self.edit("a1", at: 2, [("app.swift", "modified", 1, 0)])),
            ("i1", "idle", Self.idle("i1", at: 3)),
            ("s1", "synthetic", Self.prompt("s1", "synthetic", at: 4)),
            ("a2", "assistant", Self.edit("a2", at: 5, [("app.swift", "modified", 2, 2), ("b.txt", "added", 4, 0)])),
            ("i2", "idle", Self.idle("i2", at: 6)),
        ], diff: #"{"data":[{"file":"app.swift","patch":"turn diff","additions":1,"deletions":0,"status":"modified"}]}"#)
        let changes = try await client.changedFiles("ses_1")
        #expect(changes.map(\.path) == ["app.swift", "b.txt"])
        let app = try #require(changes.first)
        #expect(app.additions == 3)
        #expect(app.deletions == 2)
        #expect(app.diff == "turn diff\npatch app.swift a2")
        #expect(changes.last?.kind == .added)
        let diffRequest = try #require(StubURLProtocol.requests(host: host).last { $0.url.path.hasSuffix("/diff") })
        #expect(Self.query(diffRequest.url)["from"] == "u1")
        #expect(Self.query(diffRequest.url)["to"] == "u1")
    }

    @Test func aSessionWithoutSyntheticPromptsReadsOnlyTheTurnDiff() async throws {
        let (client, host) = sessionClient([
            ("u1", "user", Self.prompt("u1", "user", at: 1)),
            ("a1", "assistant", Self.edit("a1", at: 2, [("app.swift", "modified", 1, 0)])),
            ("i1", "idle", Self.idle("i1", at: 3)),
        ], diff: #"{"data":[{"file":"app.swift","additions":1,"deletions":0,"status":"modified"}]}"#)
        #expect(try await client.changedFiles("ses_1").map(\.path) == ["app.swift"])
        // Only the three limited lookups: the whole message list is not read.
        let listReads = StubURLProtocol.requests(host: host).filter { $0.url.path == "/api/session/ses_1/message" }
        #expect(listReads.allSatisfy { Self.query($0.url)["limit"] == "1" })
    }

    @Test func aSyntheticPromptThatSteeredYourTurnIsAlreadyInTheTurnDiff() throws {
        let messages = try Self.decode([
            Self.prompt("u1", "user", at: 1),
            Self.edit("a1", at: 2, [("app.swift", "modified", 1, 0)]),
            Self.prompt("s1", "synthetic", at: 3),
            Self.edit("a2", at: 4, [("app.swift", "modified", 1, 0)]),
            Self.idle("i1", at: 5),
        ])
        #expect(OpenCodeClient.toolChangesAfterTurnDiff(messages).isEmpty)
    }

    @Test func editsInOneFileAddUpAndADeleteWins() {
        let merged = OpenCodeClient.merging(
            [FileChange(path: "a", kind: .added, additions: 2, diff: "p1"), FileChange(path: "b", kind: .modified, additions: 1)],
            [FileChange(path: "a", kind: .modified, additions: 1, deletions: 1, diff: "p2"), FileChange(path: "b", kind: .deleted, deletions: 4)])
        #expect(merged.map(\.kind) == [.added, .deleted])
        #expect(merged.first?.additions == 3)
        #expect(merged.first?.diff == "p1\np2")
        #expect(merged.last?.deletions == 4)
    }

    @Test func sessionsTheEngineNoLongerRunsAreIdle() async {
        let (client, _) = stubClient { request in
            guard request.url.path == "/api/session/active" else { return (404, #"{"_tag":"NotFound","message":"no stub"}"#) }
            return (200, #"{"data":{"ses_a":{"type":"busy"}}}"#)
        }
        #expect(await client.idleSessions(among: ["ses_a", "ses_b"]) == ["ses_b"])
        #expect(await client.idleSessions(among: []).isEmpty)
    }

    @Test func noSessionIsCalledIdleWhenTheEngineDoesNotAnswer() async {
        let (client, _) = stubClient { _ in (500, #"{"_tag":"Unknown","message":"down"}"#) }
        #expect(await client.idleSessions(among: ["ses_a"]).isEmpty)
    }
}

@Suite struct BackgroundHistoryMissedPollTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func shell(_ id: String, started: TimeInterval = 0) -> BackgroundWorkItem {
        BackgroundWorkItem(id: id, kind: .shell, title: id, rootSessionID: "s1", started: start.addingTimeInterval(started))
    }

    @Test func aShellMissingFromOnePollIsRecordedOnceWhenItReallyEnds() {
        var history = BackgroundHistory()
        history.update(running: [shell("dev")], at: start)
        // One poll could not be read: the shell looks finished for a moment.
        let missed = history.update(running: [], at: start.addingTimeInterval(130))
        #expect(missed)
        #expect(history.finished.count == 1)
        // The next poll sees it running: the Finished row is taken back.
        let back = history.update(running: [shell("dev")], at: start.addingTimeInterval(140))
        #expect(back)
        #expect(history.finished.isEmpty)
        history.update(running: [], at: start.addingTimeInterval(600))
        #expect(history.finished.map(\.item.id) == ["dev"])
        #expect(history.finished.first?.duration == 600)
    }

    @Test func aNewRunWithTheSameIDKeepsTheEarlierFinishedRow() {
        var history = BackgroundHistory()
        history.update(running: [shell("job")], at: start)
        history.update(running: [], at: start.addingTimeInterval(10))
        let changed = history.update(running: [shell("job", started: 20)], at: start.addingTimeInterval(20))
        #expect(!changed)
        #expect(history.finished.map(\.item.id) == ["job"])
    }

    @Test @MainActor func theTakenBackRowIsSavedToo() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("background-finished.json")
        let store = BackgroundHistoryStore(fileURL: file, now: start)
        store.update(running: [shell("dev")], at: start)
        store.update(running: [], at: start.addingTimeInterval(5))
        store.update(running: [shell("dev")], at: start.addingTimeInterval(8))
        #expect(BackgroundHistoryStore(fileURL: file, now: start.addingTimeInterval(9)).history.finished.isEmpty)
    }
}
