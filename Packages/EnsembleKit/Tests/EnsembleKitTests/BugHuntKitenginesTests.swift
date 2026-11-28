import Foundation
import Testing
@testable import EnsembleKit

/// Fixes from the bug hunt in the engine, OpenCode and engine manager files.
@Suite struct BugHuntKitenginesTests {
    private func decodeMessages(_ json: String) throws -> [Wire.Message] {
        try JSONDecoder().decode(Wire.Page<Wire.Message>.self, from: Data(json.utf8)).data
    }

    private func tools(_ items: [TranscriptItem]) -> [ToolCallInfo] {
        items.compactMap { if case .tool(let info) = $0 { info } else { nil } }
    }

    private func notices(_ items: [TranscriptItem]) -> [String] {
        items.compactMap { if case .notice(_, let text) = $0 { text } else { nil } }
    }

    private func errors(_ items: [TranscriptItem]) -> [String] {
        items.compactMap { if case .error(_, let message) = $0 { message } else { nil } }
    }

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

    // MARK: Requests

    @Test func pathSegmentsAreEncodedOnce() throws {
        let (client, _) = stubClient { _ in (200, "{}") }
        let segment = OpenCodeClient.pathComponent("my server/é")
        let request = try client.makeRequest("POST", "/api/experimental/mcp/\(segment)/disconnect")
        let url = try #require(request.url?.absoluteString)
        #expect(url.hasSuffix("/api/experimental/mcp/my%20server%2F%C3%A9/disconnect"))
        #expect(!url.contains("%25"))
        // A path that is not encoded yet is still encoded, once.
        let raw = try client.makeRequest("GET", "/api/a b")
        #expect(raw.url?.absoluteString.hasSuffix("/api/a%20b") == true)
    }

    // MARK: Shell results

    @Test func shellMessagesThatExitedWithAnErrorFail() throws {
        let messages = try decodeMessages("""
        {"data":[
          {"id":"m1","type":"shell","time":{"created":1},"shellID":"s1","command":"npm test","status":"exited","exit":1},
          {"id":"m2","type":"shell","time":{"created":2},"shellID":"s2","command":"true","status":"exited","exit":0},
          {"id":"m3","type":"shell","time":{"created":3},"shellID":"s3","command":"odd","status":"exited","exit":"NaN"},
          {"id":"m4","type":"shell","time":{"created":4},"shellID":"s4","command":"old","status":"exited"}
        ]}
        """)
        #expect(tools(TranscriptMapper.items(from: messages)).map(\.status) == [.failed, .succeeded, .failed, .succeeded])
    }

    @Test func shellToolCallsThatFailedShowAsFailed() {
        func card(_ metadata: JSONValue?, name: String = "shell") -> ToolStatus {
            ToolCards.make(id: "t", name: name, state: Wire.ToolState(status: "completed", input: ["command": "make"],
                                                                      content: nil, metadata: metadata, error: nil)).status
        }
        #expect(card(["status": "completed", "truncated": false, "exit": 0]) == .succeeded)
        #expect(card(["status": "completed", "truncated": false, "exit": 2]) == .failed)
        #expect(card(["status": "completed", "truncated": false, "signal": "SIGTERM"]) == .failed)
        #expect(card(["status": "completed", "truncated": false, "timeout": true]) == .failed)
        #expect(card(["status": "completed", "truncated": false, "killed": true]) == .failed)
        // Moved to the background: still running there, not failed.
        #expect(card(["status": "running", "truncated": false, "timeout": true]) == .succeeded)
        #expect(card(["exit": 1], name: "read") == .succeeded)
        #expect(card(nil) == .succeeded)
    }

    @Test func aLiveShellToolThatExitedWithAnErrorFails() {
        var decoder = EngineEventDecoder()
        _ = decoder.decode(#"{"type":"session.tool.input.started","data":{"sessionID":"ses_1","id":"t1","name":"shell"}}"#)
        let output = decoder.decode(#"""
        {"type":"session.tool.success","data":{"sessionID":"ses_1","id":"t1","content":[{"type":"text","text":"Exit code: 1"}],
         "metadata":{"status":"completed","truncated":false,"exit":1}}}
        """#)
        let statuses = output.compactMap { output -> ToolStatus? in
            if case .event(.toolUpdated(_, let info)) = output { return info.status }
            return nil
        }
        #expect(statuses == [.failed])
    }

    // MARK: Reloaded transcripts

    @Test func aFailedTurnShowsItsErrorOnceAfterAReload() throws {
        let messages = try decodeMessages("""
        {"data":[
          {"id":"u1","type":"user","time":{"created":1},"text":"hi"},
          {"id":"a1","type":"assistant","time":{"created":2,"completed":3},"finish":"error","content":[],
           "error":{"type":"unknown","message":"401 Unauthorized"}},
          {"id":"i1","type":"idle","time":{"created":4},"outcome":"failed","error":{"type":"unknown","message":"401 Unauthorized"}},
          {"id":"u2","type":"user","time":{"created":5},"text":"again"},
          {"id":"a2","type":"assistant","time":{"created":6,"completed":7},"finish":"error","content":[],
           "error":{"type":"unknown","message":"step failed"}},
          {"id":"i2","type":"idle","time":{"created":8},"outcome":"failed","error":{"type":"unknown","message":"run failed"}}
        ]}
        """)
        #expect(errors(TranscriptMapper.items(from: messages)) == ["401 Unauthorized", "step failed", "run failed"])
        #expect(errors(TranscriptMapper.attached(from: messages).items) == ["401 Unauthorized", "step failed", "run failed"])
    }

    @Test func modeAndModelSwitchesReadLikeTheLiveView() throws {
        let messages = try decodeMessages("""
        {"data":[
          {"id":"s1","type":"agent-switched","time":{"created":1},"agent":"plan"},
          {"id":"s2","type":"agent-switched","time":{"created":2},"agent":"build"},
          {"id":"s3","type":"agent-switched","time":{"created":3},"agent":"reviewer"},
          {"id":"s4","type":"model-switched","time":{"created":4},"model":{"id":"qwen2.5-coder:7b","providerID":"ollama"}},
          {"id":"s5","type":"model-switched","time":{"created":5},"model":{"id":"big-model","providerID":"cloud"}}
        ]}
        """)
        let rows = notices(TranscriptMapper.items(from: messages, modelNames: ["cloud/big-model": "Big Model"]))
        #expect(rows == ["Switched to agent reviewer", "Switched to qwen2.5-coder:7b", "Switched to Big Model"])
        #expect(TranscriptExport.switchedModelName(fromNotice: rows[2]) == "Big Model")
    }

    // MARK: Context

    @Test func freeSpaceEndsAtTheModelsInputCap() throws {
        let messages = try JSONDecoder().decode([Wire.Message].self, from: Data("""
        [{"id":"a1","type":"assistant","time":{"created":1},"content":[],
          "tokens":{"input":250000,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}}]
        """.utf8))
        let capped = ContextEstimator.breakdown(messages: messages, modelLimit: .init(context: 400_000, input: 272_000, output: 128_000))
        let byKey = Dictionary(uniqueKeysWithValues: capped.categories.map { ($0.key, $0.tokens) })
        #expect(capped.limitTokens == 272_000)
        #expect(byKey["buffer"] == 0)
        #expect(byKey["free"] == 22_000)
        // Without an input cap the buffer stays the reply's room, at most 32k.
        let plain = ContextEstimator.breakdown(messages: messages, modelLimit: .init(context: 400_000, input: nil, output: 128_000))
        #expect(plain.categories.first { $0.key == "buffer" }?.tokens == 32_000)
    }

    @Test func contextUsesTheModelTheNextTurnRunsOn() async throws {
        let (client, _) = stubClient { request in
            switch request.url.path {
            case "/api/session/ses_1":
                return (200, #"{"data":{"id":"ses_1","time":{"created":1,"updated":1},"model":{"id":"small","providerID":"ollama"},"location":{"directory":"/tmp/p"}}}"#)
            case "/api/session/ses_1/context":
                return (200, #"""
                {"data":[{"id":"a1","type":"assistant","time":{"created":1},"content":[],"model":{"id":"big","providerID":"cloud"},
                  "tokens":{"input":20000,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}}]}
                """#)
            case "/api/model":
                return (200, #"""
                {"location":{"directory":"/tmp/p"},"data":[
                  {"id":"small","providerID":"ollama","name":"Small","limit":{"context":32768}},
                  {"id":"big","providerID":"cloud","name":"Big","limit":{"context":200000,"output":32000}}]}
                """#)
            default:
                return (404, #"{"_tag":"NotFound","message":"no stub"}"#)
            }
        }
        let context = try await client.context("ses_1")
        #expect(context.limitTokens == 32768)
    }

    // MARK: Changed files

    /// A session with prompts u1, u2, u3 and, when `staged` is set, a rewind staged at that prompt.
    private func changedFilesClient(staged: String?) -> (OpenCodeClient, String) {
        stubClient { request in
            let query = Self.query(request.url)
            switch request.url.path {
            case "/api/session/ses_2":
                let revert = staged.map { #","revert":{"messageID":"\#($0)"}"# } ?? ""
                return (200, #"{"data":{"id":"ses_2","time":{"created":1,"updated":1}\#(revert)}}"#)
            case "/api/session/ses_2/message":
                let all = ["u1", "u2", "u3"]
                let ids = query["limit"] == "1" ? (query["order"] == "desc" ? ["u3"] : ["u1"]) : all
                let data = ids.map { #"{"id":"\#($0)","type":"user","time":{"created":1},"text":"x"}"# }.joined(separator: ",")
                return (200, #"{"data":[\#(data)]}"#)
            case "/api/session/ses_2/diff":
                return (200, #"{"data":[{"file":"app.swift","additions":1,"deletions":0,"status":"modified"}]}"#)
            default:
                return (404, #"{"_tag":"NotFound","message":"no stub"}"#)
            }
        }
    }

    private func diffRange(_ host: String) -> (from: String?, to: String?)? {
        guard let request = StubURLProtocol.requests(host: host).last(where: { $0.url.path.hasSuffix("/diff") }) else { return nil }
        let query = Self.query(request.url)
        return (query["from"], query["to"])
    }

    @Test func changedFilesLeaveOutTurnsARewindTookBack() async throws {
        let (plain, plainHost) = changedFilesClient(staged: nil)
        #expect(try await plain.changedFiles("ses_2").map(\.path) == ["app.swift"])
        #expect(diffRange(plainHost)?.from == "u1")
        #expect(diffRange(plainHost)?.to == "u3")

        let (rewound, rewoundHost) = changedFilesClient(staged: "u3")
        _ = try await rewound.changedFiles("ses_2")
        #expect(diffRange(rewoundHost)?.from == "u1")
        #expect(diffRange(rewoundHost)?.to == "u2")

        let (allBack, allBackHost) = changedFilesClient(staged: "u1")
        #expect(try await allBack.changedFiles("ses_2").isEmpty)
        #expect(diffRange(allBackHost) == nil)
    }

    // MARK: Gemini through ACP

    @Test func agysTimerIsDoneWhenTheTurnEndsNormally() throws {
        func replay(normally: Bool) throws -> [ToolCallInfo] {
            var state = ACPTranscriptState(sessionID: "s", directory: ACPFixtures.directory, generation: "g")
            for message in try ACPFixtures.incoming(AntigravityImageCaptureTests.name) {
                switch message {
                case .notification("session/update", let params):
                    if let update = params["update"].flatMap(ACPSessionUpdate.init) { _ = state.apply(update) }
                case .response(_, let result) where result["stopReason"] != nil:
                    _ = state.endTurn(normally: normally)
                default:
                    break
                }
            }
            return tools(state.items)
        }
        let ended = try replay(normally: true)
        #expect(ended.map(\.name) == ["invoke_subagent", "schedule"])
        #expect(ended.map(\.status) == [.succeeded, .succeeded])
        // A turn that failed or was stopped still fails what it left open.
        #expect(try replay(normally: false).last?.status == .failed)
    }

    // MARK: Claude

    @Test func claudeErrorsDoNotNameTheProduct() {
        let errors: [ClaudeCodeError] = [.notInstalled, .notSignedIn, .processFailed("gone"), .controlFailed("no answer in time")]
        for error in errors {
            #expect(error.errorDescription?.contains("Claude Code") == false)
        }
        #expect(!ClaudeStreamDecoder.friendlyError("Not logged in · Please run /login").contains("Claude Code"))
    }
}

#if os(macOS)
@Suite("Bug hunt fixes with fake agents and files", .serialized)
struct BugHuntKitenginesProcessTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ens-bughunt-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test @MainActor func aRemovedOpencodeIsLookedUpAgain() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("first")
        let second = folder.appendingPathComponent("second")
        for directory in [first, second] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        func install(in directory: URL) throws {
            let binary = directory.appendingPathComponent("opencode")
            try "#!/bin/sh\necho opencode v9.9.9\n".write(to: binary, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        }
        try install(in: first)
        let manager = EngineManager(serviceFileURL: folder.appendingPathComponent("service.json"), searchPaths: [first.path, second.path])
        manager.startupAttempts = 0
        #expect(await manager.checkNow() == false)
        #expect(manager.executableURL?.deletingLastPathComponent().lastPathComponent == "first")
        // An upgrade removed the copy that was found and put the new one elsewhere.
        try FileManager.default.removeItem(at: first.appendingPathComponent("opencode"))
        try install(in: second)
        _ = await manager.checkNow()
        #expect(manager.executableURL?.deletingLastPathComponent().lastPathComponent == "second")
    }

    @Test func renamedAndArchivedClaudeSubagentsAreSaved() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = folder.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let storeURL = folder.appendingPathComponent("claude-sessions.json")
        let configuration = ClaudeCodeEngine.Configuration(
            executablePath: "/nonexistent/claude", storeURL: storeURL, projectsDirectory: folder.appendingPathComponent("projects"),
            baseEnvironment: ["HOME": folder.path, "PATH": "/usr/bin:/bin"],
            trust: WorkspaceTrust(fileURL: folder.appendingPathComponent("trusted-folders.json"), homeDirectory: "/nonexistent-home"))
        let engine = ClaudeCodeEngine(configuration: configuration)
        let session = try await engine.createSession(directory: project.path, model: nil, agent: nil, permissionMode: .ask, parentID: nil)
        let child = ClaudeSessionIDs.child(root: session.id, toolUseID: "toolu_1")
        try await engine.renameSession(child, title: "Image helper")
        try await engine.setArchived(child, archived: true)
        let saved = ClaudeSessionStore(fileURL: storeURL)[session.id]
        #expect(saved?.childTitles[child] == "Image helper")
        #expect(saved?.archivedChildren == [child])
        try await engine.setArchived(child, archived: false)
        #expect(ClaudeSessionStore(fileURL: storeURL)[session.id]?.archivedChildren.isEmpty == true)
    }

    @Test(.enabled(if: FakeACPHarness.pythonAvailable)) func geminiKeepsQueuedBoardMessagesWhenATurnCannotStart() async throws {
        let h = try FakeACPHarness()
        let engine = h.engine(env: ["FAKE_ACP_SIGNED_OUT": "1"])
        let session = try await h.session(engine)
        try await engine.injectSynthetic(session.id, text: "[Board] build is green", wake: false)
        let mark = await h.recorder.mark()
        try await engine.prompt(session.id, text: "hi", files: [])
        #expect(try await h.recorder.ended(session.id, after: mark).outcome == "failed")
        #expect(ACPSessionStore(fileURL: h.store, agentID: "fake")[session.id]?.queuedSynthetic == ["[Board] build is green"])
        await h.finish()
    }

    @Test(.enabled(if: FakeACPHarness.pythonAvailable)) func geminiPutsBackAModeTheAgentDidNotTake() async throws {
        let h = try FakeACPHarness()
        let engine = h.engine(env: ["FAKE_ACP_IGNORE_MODE": "1"])
        let session = try await h.session(engine, mode: .ask)
        var mark = await h.recorder.mark()
        try await engine.prompt(session.id, text: "hello", files: [])
        #expect(try await h.recorder.ended(session.id, after: mark).outcome == "succeeded")
        await #expect(throws: (any Error).self) { try await engine.setPermissionMode(session.id, mode: .acceptEdits) }
        #expect(ACPSessionStore(fileURL: h.store, agentID: "fake")[session.id]?.permissionMode == .ask)
        // The next turn runs in the mode the session still shows.
        mark = await h.recorder.mark()
        try await engine.prompt(session.id, text: "hello again", files: [])
        #expect(try await h.recorder.ended(session.id, after: mark).outcome == "succeeded")
        await h.finish()
    }
}
#endif
