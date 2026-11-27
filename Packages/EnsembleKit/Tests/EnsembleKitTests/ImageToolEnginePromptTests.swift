#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// Says Ensemble's tools are attached, without a server behind them.
struct AttachedToolsStub: AgentToolsAttaching {
    var isAttaching: Bool { true }

    func attachment(for target: AgentToolsTarget) -> AgentToolsAttachment? {
        AgentToolsAttachment(executable: "/usr/bin/true", socketPath: "/tmp/ensemble-test-no-socket", key: "test-key")
    }

    func expect(_ binding: AgentToolsBinding, for target: AgentToolsTarget) {}
    func allow(openCodeSession sessionID: String, on target: AgentToolsTarget) {}
}

/// The engines answer their own prompt for Ensemble's image tool, so the user sees one card (Ensemble's), not two. Both
/// run against stand-ins for the agent programs: a shell script for the Claude CLI, `fake_acp_agent.py` for ACP.
@Suite(.serialized) struct ImageToolEnginePromptTests {
    /// A stand-in for `claude`: after the first line it is sent it asks to use `tool`, then records every later line.
    static func fakeClaude(in folder: URL, asking tool: String) throws -> (script: URL, received: URL) {
        let script = folder.appendingPathComponent("fake-claude-\(UUID().uuidString.prefix(6))")
        let received = folder.appendingPathComponent("received-\(UUID().uuidString.prefix(6)).jsonl")
        let body = """
        #!/bin/sh
        asked=''
        while IFS= read -r line; do
          printf '%s\\n' "$line" >> '\(received.path)'
          case "$line" in
            *'"type":"user"'*)
              if [ -z "$asked" ]; then
                asked=1
                printf '%s\\n' '{"type":"control_request","request_id":"req-image","request":{"subtype":"can_use_tool","tool_name":"\(tool)","input":{"prompt":"a fox"},"tool_use_id":"toolu_1"}}'
              fi
              ;;
          esac
        done
        """
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script, received)
    }

    static func claudeEngine(_ box: ClaudeCodeEngineOfflineTests.Sandbox, executable: URL, attached: Bool) -> ClaudeCodeEngine {
        var configuration = ClaudeCodeEngine.Configuration(
            executablePath: executable.path, storeURL: box.store, projectsDirectory: box.projects, fileCheckpointing: false,
            keychainService: "Ensemble test \(UUID().uuidString)", baseEnvironment: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"],
            trust: box.trust)
        configuration.agentTools = attached ? AttachedToolsStub() : nil
        return ClaudeCodeEngine(configuration: configuration)
    }

    /// Starts a turn and returns the prompt Ensemble shows, or nil when the engine answered the CLI itself.
    static func claudeTurn(tool: String, attached: Bool = true, mode: PermissionMode = .ask, projectServer: String? = nil)
        async throws -> (asked: PermissionRequest?, answer: String?) {
        let box = try ClaudeCodeEngineOfflineTests.Sandbox()
        if let projectServer {
            try #"{"mcpServers":{"\#(projectServer)":{"command":"/usr/bin/true"}}}"#
                .write(to: box.project.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)
        }
        let fake = try fakeClaude(in: box.folder, asking: tool)
        let engine = claudeEngine(box, executable: fake.script, attached: attached)
        let recorder = ACPRecorder()
        let stream = engine.events()
        let listener = Task { for await event in stream { await recorder.append(event) } }
        defer { listener.cancel() }
        let session = try await engine.createSession(directory: box.project.path, model: ModelRef(providerID: "claude-code", id: "haiku"),
                                                     agent: nil, permissionMode: mode, parentID: nil)
        try await engine.prompt(session.id, text: "draw a fox", files: [])
        func answer() -> String? {
            let lines = ((try? String(contentsOf: fake.received, encoding: .utf8)) ?? "").split(separator: "\n")
            return lines.first { $0.contains("req-image") && $0.contains("control_response") }.map(String.init)
        }
        var asked: PermissionRequest?
        // Either Ensemble shows the prompt, or the CLI gets its answer without one.
        try await pollUntil("the CLI's prompt for \(tool) to be shown or answered") {
            let prompts = await recorder.all(after: 0) { if case .permissionAsked = $0 { true } else { false } }
            if case .permissionAsked(let request)? = prompts.first { asked = request }
            return asked != nil || answer() != nil
        }
        let result = (asked, answer())
        await engine.shutdown()
        return result
    }

    @Test func claudesPromptForTheImageToolIsAnsweredWithoutACard() async throws {
        // Ensemble's own image tool, outside Plan, with its tools attached: allowed at once, nothing shown.
        let image = try await Self.claudeTurn(tool: "mcp__ensemble__generate_image")
        #expect(image.asked == nil)
        #expect(image.answer?.contains(#""behavior":"allow""#) == true, "\(image.answer ?? "no answer")")
        // Accept edits and Auto are the same.
        #expect(try await Self.claudeTurn(tool: "mcp__ensemble__generate_image", mode: .auto).asked == nil)

        // Every other tool still asks: another Ensemble tool, another server's image tool.
        #expect(try await Self.claudeTurn(tool: "mcp__ensemble__browser_click").asked != nil)
        #expect(try await Self.claudeTurn(tool: "mcp__other__generate_image").asked != nil)
        // Without Ensemble's tools attached the name proves nothing.
        #expect(try await Self.claudeTurn(tool: "mcp__ensemble__generate_image", attached: false).asked != nil)
        // A project that brings a server of the same name could answer in Ensemble's place.
        #expect(try await Self.claudeTurn(tool: "mcp__ensemble__generate_image", projectServer: "ensemble").asked != nil)
        #expect(try await Self.claudeTurn(tool: "mcp__ensemble__generate_image", projectServer: "other").asked == nil)
    }

    @Test(.enabled(if: FakeACPHarness.pythonAvailable))
    func anACPAgentsPromptForTheImageToolIsAnsweredWithoutACard() async throws {
        let h = try FakeACPHarness()
        func engine(attached: Bool) -> ACPEngine {
            var configuration = ACPEngine.Configuration(
                agent: FakeACPHarness.definition(script: Fixtures.url("acp/fake_acp_agent.py").path), executablePath: "/usr/bin/python3",
                storeURL: h.folder.appendingPathComponent("sessions-\(attached).json"),
                workDirectory: h.folder.appendingPathComponent("work-\(attached)"),
                baseEnvironment: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "FAKE_ACP_LOG": h.log.path, "FAKE_ACP_STATE": h.state.path],
                trust: h.trust, requestTimeout: TestWait.ceiling, interruptGrace: .seconds(5))
            configuration.agentTools = attached ? AttachedToolsStub() : nil
            return ACPEngine(configuration: configuration)
        }
        func call(_ server: String, _ tool: String) -> String {
            #"tool:{"name":"call_mcp_tool","title":"\#(tool)","kind":"other","rawInput":{"ServerName":"\#(server)","ToolName":"\#(tool)","Arguments":{"prompt":"a fox"}}}"#
        }
        let attached = engine(attached: true)
        let recorder = ACPRecorder()
        let stream = attached.events()
        let listener = Task { for await event in stream { await recorder.append(event) } }
        defer { listener.cancel() }
        let session = try await h.session(attached)

        // Ensemble's image tool: the agent gets its answer and nothing is shown.
        var mark = await recorder.mark()
        try await attached.prompt(session.id, text: call("ensemble", "generate_image"), files: [])
        #expect(try await recorder.ended(session.id, after: mark).outcome == "succeeded")
        #expect(await recorder.all(after: mark) { if case .permissionAsked = $0 { true } else { false } }.isEmpty)
        #expect(await recorder.texts(after: mark, session: session.id).last == "Allowed.")
        #expect(try await attached.pendingPermissions().isEmpty)

        // Another Ensemble tool, and another server's tool of the same name, still ask.
        for (server, tool) in [("ensemble", "browser_click"), ("other", "generate_image")] {
            mark = await recorder.mark()
            try await attached.prompt(session.id, text: call(server, tool), files: [])
            let request = try await recorder.permission(session.id, after: mark)
            try await attached.replyPermission(sessionID: session.id, requestID: request.id, decision: .reject, message: nil)
            _ = try await recorder.ended(session.id, after: mark)
            #expect(await recorder.texts(after: mark, session: session.id).last == "Rejected.", "\(server) \(tool)")
        }
        await attached.shutdown()

        // Without Ensemble's tools attached the call is asked about like any other.
        let plain = engine(attached: false)
        let plainRecorder = ACPRecorder()
        let plainStream = plain.events()
        let plainListener = Task { for await event in plainStream { await plainRecorder.append(event) } }
        defer { plainListener.cancel() }
        let plainSession = try await h.session(plain)
        try await plain.prompt(plainSession.id, text: call("ensemble", "generate_image"), files: [])
        let request = try await plainRecorder.permission(plainSession.id, after: 0)
        try await plain.replyPermission(sessionID: plainSession.id, requestID: request.id, decision: .reject, message: nil)
        _ = try await plainRecorder.ended(plainSession.id, after: 0)
        await plain.shutdown()
        await h.finish()
    }
}
#endif
