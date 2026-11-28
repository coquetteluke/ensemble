import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// Fixes from the bug hunt in the kit's UI and remote files: the @ menu, code fences, the Mac's attachment inbox and
/// a room chat's activity on the phone.
@MainActor @Suite struct BugHuntKituiremoteTests {
    // MARK: @ menu and session copies

    /// A project in a temporary folder, removed when the test ends.
    private final class Project {
        let root: String

        init(files: [String]) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-bughunt-" + UUID().uuidString).path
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

    @Test func theAtMenuLeavesOutOtherSessionsCopies() throws {
        let project = try Project(files: [
            "Sources/App/main.swift",
            ".ensemble/launch.json",
            ".ensemble/worktrees/session-ab12cd34/Sources/App/main.swift",
            ".ensemble/worktrees/session-cd34ef56/Sources/App/main.swift",
            ".ensemble/worktrees/feature-x/README.md",
        ])
        #expect(project.relative(FileMentions.candidates(root: project.root, query: "main")) == ["Sources/App/main.swift"])
        #expect(FileMentions.candidates(root: project.root, query: "README").isEmpty)
        // Ensemble's own files in `.ensemble` can still be mentioned.
        #expect(project.relative(FileMentions.candidates(root: project.root, query: "launch")) == [".ensemble/launch.json"])

        let browsed = project.relative(FileMentions.browse(root: project.root, limit: 50))
        #expect(browsed.contains("Sources/App/main.swift"))
        #expect(browsed.contains(".ensemble/launch.json"))
        #expect(!browsed.contains { $0.hasPrefix(".ensemble/worktrees/") })
    }

    @Test func aRootWithATrailingSlashSkipsTheCopiesToo() throws {
        let project = try Project(files: ["main.swift", ".ensemble/worktrees/session-ab12cd34/main.swift"])
        let root = project.root + "/"
        #expect(FileMentions.candidates(root: root, query: "main").map { FileMentions.relativePath($0.path, root: root) }
                == ["main.swift"])
        #expect(FileMentions.browse(root: root, limit: 50).map { FileMentions.relativePath($0.path, root: root) }
                == ["main.swift"])
    }

    // MARK: Code fences

    @Test func aLongerFenceHoldsShorterFencesInside() {
        let source = "````markdown\n# Title\n```swift\nlet x = 1\n```\nMore text\n````\nAfter"
        #expect(MarkdownParser.parse(source) == [
            .code(language: "markdown", code: "# Title\n```swift\nlet x = 1\n```\nMore text"),
            .paragraph("After"),
        ])
    }

    @Test func aFenceLineWithAnInfoStringDoesNotCloseABlock() {
        #expect(MarkdownParser.parse("```\na\n```swift\nb\n```\nAfter") == [
            .code(language: nil, code: "a\n```swift\nb"),
            .paragraph("After"),
        ])
        // A tilde fence closes only on tildes, and a longer closing run is fine.
        #expect(MarkdownParser.parse("~~~\n```\n~~~~\nAfter") == [.code(language: nil, code: "```"), .paragraph("After")])
        // An unclosed fence still runs to the end (streaming text).
        #expect(MarkdownParser.parse("````\nstill ``` going") == [.code(language: nil, code: "still ``` going")])
    }

    // MARK: Attachment inbox

    /// A clock the test moves by hand.
    private final class FakeClock: Sendable {
        private let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        var now: Date { time.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { time.withLock { $0 = $0.addingTimeInterval(seconds) } }
    }

    private func temporaryInboxFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-inbox-" + UUID().uuidString, isDirectory: true)
    }

    private func firstChunk(_ id: String, totalBytes: Int = 1024) -> RemoteAttachmentChunk {
        RemoteAttachmentChunk(uploadID: id, name: "photo.jpg", kind: .image, offset: 0, totalBytes: totalBytes,
                              data: Data(repeating: 7, count: 16))
    }

    @Test func abandonedUploadsStopCountingAgainstThePendingLimit() async throws {
        let dir = temporaryInboxFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = FakeClock()
        let inbox = RemoteAttachmentInbox(directory: dir, staleAfter: 600, now: { clock.now })

        // A phone starts as many uploads as the Mac keeps and never finishes them.
        let abandoned = (0..<RemoteAttachments.maxPendingUploads).map { _ in UUID().uuidString.lowercased() }
        for id in abandoned { try await inbox.receive(firstChunk(id)) }
        let next = firstChunk(UUID().uuidString.lowercased())
        await #expect(throws: RemoteError.self) { try await inbox.receive(next) }

        // Still refused just before they go stale; accepted once they have.
        clock.advance(599)
        await #expect(throws: RemoteError.self) { try await inbox.receive(next) }
        clock.advance(2)
        try await inbox.receive(next)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(abandoned[0]).path))
    }

    @Test func abandonedUploadsStopCountingAgainstTheByteLimit() async throws {
        let dir = temporaryInboxFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = FakeClock()
        let inbox = RemoteAttachmentInbox(directory: dir, staleAfter: 600, now: { clock.now })
        let full = RemoteAttachments.maxStagedBytes / RemoteAttachments.maxFileBytes
        for _ in 0..<full { try await inbox.receive(firstChunk(UUID().uuidString.lowercased(), totalBytes: RemoteAttachments.maxFileBytes)) }
        let next = firstChunk(UUID().uuidString.lowercased(), totalBytes: RemoteAttachments.maxFileBytes)
        await #expect(throws: RemoteError.self) { try await inbox.receive(next) }
        clock.advance(601)
        try await inbox.receive(next)
    }

    @Test func anUploadThatKeepsGoingIsNeverDropped() async throws {
        let dir = temporaryInboxFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = FakeClock()
        let inbox = RemoteAttachmentInbox(directory: dir, staleAfter: 600, now: { clock.now })
        let id = UUID().uuidString.lowercased()
        try await inbox.receive(firstChunk(id, totalBytes: 32))
        clock.advance(500)
        try await inbox.receive(RemoteAttachmentChunk(uploadID: id, name: "photo.jpg", kind: .image, offset: 16, totalBytes: 32,
                                                      data: Data(repeating: 8, count: 16)))
        // Another upload starts 900 seconds after the first chunk, 400 after the last: the finished one stays.
        clock.advance(400)
        try await inbox.receive(firstChunk(UUID().uuidString.lowercased()))
        let files = try await inbox.claim([id])
        #expect(files.count == 1)
        #expect(try Data(contentsOf: files[0].url).count == 32)
    }

    // MARK: Room chat activity on the phone

    @Test func aRoomChatFollowsTheRoomsRunningState() async throws {
        let host = DemoRemoteHost(data: .showcase())
        let client = RemoteClient(inProcessHost: host)
        client.start()
        defer { client.stop() }
        let teamID = RemoteDemoData.IDs.teamRoomID
        try await waitUntil("the rooms to load") { client.room(id: teamID) != nil }
        var room = try #require(client.room(id: teamID))
        try await client.open(sessionID: room.sessionID)
        #expect(client.openTranscript?.roomID == teamID)
        #expect(client.openTranscript?.activity == .idle)

        room.state = .running
        await host.emit(.roomUpserted(room: room))
        try await waitUntil("the chat to show the run") { client.openTranscript?.activity == .working }

        room.state = .idle
        await host.emit(.roomUpserted(room: room))
        try await waitUntil("the chat to show the run ended") { client.openTranscript?.activity == .idle }

        room.state = .running
        await host.emit(.roomUpserted(room: room))
        try await waitUntil("the chat to show the next run") { client.openTranscript?.activity == .working }
        room.state = .paused
        await host.emit(.roomUpserted(room: room))
        try await waitUntil("a paused room to show as not working") { client.openTranscript?.activity == .idle }
    }
}
