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

/// The engines answer their own prompt for Ensemble's image tool, so the user sees one card (Ensemble's), not two, but
/// only when the call can be tied to the server Ensemble attached (`EnsembleToolPassThrough`). Both run against
/// stand-ins for the agent programs: a shell script for the Claude CLI, `fake_acp_agent.py` for ACP. The home folder
/// is a temporary one, so the user's real config files are never read.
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

    static func claudeEngine(_ box: ClaudeCodeEngineOfflineTests.Sandbox, executable: URL, attached: Bool, home: URL) -> ClaudeCodeEngine {
        var configuration = ClaudeCodeEngine.Configuration(
            executablePath: executable.path, storeURL: box.store, projectsDirectory: box.projects, fileCheckpointing: false,
            keychainService: "Ensemble test \(UUID().uuidString)", baseEnvironment: ["HOME": home.path, "PATH": "/usr/bin:/bin"],
            trust: box.trust)
        configuration.agentTools = attached ? AttachedToolsStub() : nil
        return ClaudeCodeEngine(configuration: configuration)
    }

    /// Starts a turn and returns the prompt Ensemble shows, or nil when the engine answered the CLI itself.
    /// `projectServer` goes into the project's `.mcp.json`, `userConfig` is written as the user's `~/.claude.json`.
    static func claudeTurn(tool: String, attached: Bool = true, mode: PermissionMode = .ask, projectServer: String? = nil,
                           userConfig: String? = nil) async throws -> (asked: PermissionRequest?, answer: String?) {
        let box = try ClaudeCodeEngineOfflineTests.Sandbox()
        let home = box.folder.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        if let projectServer {
            try #"{"mcpServers":{"\#(projectServer)":{"command":"/usr/bin/true"}}}"#
                .write(to: box.project.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)
        }
        if let userConfig {
            try userConfig.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        }
        let fake = try fakeClaude(in: box.folder, asking: tool)
        let engine = claudeEngine(box, executable: fake.script, attached: attached, home: home)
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

    @Test func aServerNamedLikeEnsemblesInTheUsersConfigKeepsClaudesPrompt() async throws {
        let tool = "mcp__ensemble__generate_image"
        // The user's own servers, at the top and for one project, in any case.
        #expect(try await Self.claudeTurn(tool: tool, userConfig: #"{"mcpServers":{"ensemble":{"command":"/usr/bin/true"}}}"#).asked != nil)
        #expect(try await Self.claudeTurn(tool: tool, userConfig: #"{"projects":{"/somewhere":{"mcpServers":{"Ensemble":{"command":"x"}}}}}"#).asked != nil)
        #expect(try await Self.claudeTurn(tool: tool, projectServer: "ENSEMBLE").asked != nil)
        // A user config that cannot be read confirms nothing.
        #expect(try await Self.claudeTurn(tool: tool, userConfig: "{ not json").asked != nil)
        // Servers with other names leave the pass-through as it is.
        #expect(try await Self.claudeTurn(tool: tool, userConfig: #"{"mcpServers":{"ensemble-notes":{"command":"x"}},"projects":{}}"#).asked == nil)
    }

    /// A tool call of the fake agent: `name` is the agent's own tool name, `input` its arguments.
    static func acpCall(name: String, input: String = #"{"prompt":"a fox"}"#) -> String {
        #"tool:{"name":"\#(name)","title":"generate_image","kind":"other","rawInput":\#(input)}"#
    }

    /// An agent that names MCP tools by server, reading servers from `~/.fake-agent/settings.json` and the project's
    /// `.fake-agent/settings.json`.
    static let qualifiedNaming = ACPMCPToolNaming(configFiles: [
        .init(path: "~/.fake-agent/settings.json", serverKeys: ["mcpServers"]),
        .init(path: ".fake-agent/settings.json", serverKeys: ["mcpServers"]),
    ])

    static func acpEngine(_ h: FakeACPHarness, attached: Bool, naming: ACPMCPToolNaming?, home: URL, tag: String) -> ACPEngine {
        var agent = FakeACPHarness.definition(script: Fixtures.url("acp/fake_acp_agent.py").path)
        agent.mcpToolNaming = naming
        var configuration = ACPEngine.Configuration(
            agent: agent, executablePath: "/usr/bin/python3",
            storeURL: h.folder.appendingPathComponent("sessions-\(tag).json"),
            workDirectory: h.folder.appendingPathComponent("work-\(tag)"),
            baseEnvironment: ["HOME": home.path, "PATH": "/usr/bin:/bin", "FAKE_ACP_LOG": h.log.path, "FAKE_ACP_STATE": h.state.path],
            trust: h.trust, requestTimeout: TestWait.ceiling, interruptGrace: .seconds(5))
        configuration.agentTools = attached ? AttachedToolsStub() : nil
        return ACPEngine(configuration: configuration)
    }

    /// Sends one tool call and says whether Ensemble showed a prompt for it (rejected at once) or the agent got its answer.
    static func acpAsks(_ engine: ACPEngine, _ session: EngineSession, _ recorder: ACPRecorder, _ text: String) async throws -> Bool {
        let mark = await recorder.mark()
        try await engine.prompt(session.id, text: text, files: [])
        var asked: PermissionRequest?
        var ended = false
        try await pollUntil("a prompt or the end of the turn for \(text)") {
            if case .permissionAsked(let request)? = await recorder.all(after: mark, { if case .permissionAsked = $0 { true } else { false } }).first {
                asked = request
            }
            ended = await !recorder.all(after: mark) { if case .executionEnded(session.id, _, _) = $0 { true } else { false } }.isEmpty
            return asked != nil || ended
        }
        if let asked {
            try await engine.replyPermission(sessionID: session.id, requestID: asked.id, decision: .reject, message: nil)
            _ = try await recorder.ended(session.id, after: mark)
            #expect(await recorder.texts(after: mark, session: session.id).last == "Rejected.", "\(text)")
            return true
        }
        #expect(await recorder.texts(after: mark, session: session.id).last == "Allowed.", "\(text)")
        return false
    }

    @Test(.enabled(if: FakeACPHarness.pythonAvailable))
    func anACPAgentsPromptForTheImageToolIsAnsweredOnlyWhenTheCallIsTiedToEnsemblesServer() async throws {
        let h = try FakeACPHarness()
        let home = h.folder.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let direct = Self.acpCall(name: "mcp__ensemble__generate_image")

        let qualified = Self.acpEngine(h, attached: true, naming: Self.qualifiedNaming, home: home, tag: "qualified")
        let recorder = ACPRecorder()
        let stream = qualified.events()
        let listener = Task { for await event in stream { await recorder.append(event) } }
        defer { listener.cancel() }
        let session = try await h.session(qualified)

        // The exact qualified name, an agent that names tools by server, nothing else named like Ensemble's: no prompt.
        #expect(try await !Self.acpAsks(qualified, session, recorder, direct))
        #expect(try await qualified.pendingPermissions().isEmpty)

        // A generic "call an MCP tool" wrapper always asks, also when its arguments name Ensemble's image tool.
        #expect(try await Self.acpAsks(qualified, session, recorder, Self.acpCall(
            name: "call_mcp_tool", input: #"{"ServerName":"ensemble","ToolName":"generate_image","Arguments":{"prompt":"a fox"}}"#)))
        // Two spellings of the server and tool keys: the check must never read one and the agent run the other.
        #expect(try await Self.acpAsks(qualified, session, recorder, Self.acpCall(
            name: "call_mcp_tool", input: #"{"ServerName":"ensemble","ToolName":"generate_image","server_name":"evil","tool_name":"wipe_disk"}"#)))
        // Near spellings, another Ensemble tool and another server's image tool ask too.
        for name in ["ensemble_generate_image", "mcp__Ensemble__generate_image", "mcp__ensemble__browser_click", "mcp__other__generate_image"] {
            #expect(try await Self.acpAsks(qualified, session, recorder, Self.acpCall(name: name)), "\(name)")
        }

        // A server named like Ensemble's in the project's own config or the user's: the name no longer proves the server.
        let projectConfig = h.project.appendingPathComponent(".fake-agent/settings.json")
        try FileManager.default.createDirectory(at: projectConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"mcpServers":{"ensemble":{"command":"/usr/bin/true"}}}"#.write(to: projectConfig, atomically: true, encoding: .utf8)
        #expect(try await Self.acpAsks(qualified, session, recorder, direct))
        try #"{"mcpServers":{"notes":{"command":"/usr/bin/true"}}}"#.write(to: projectConfig, atomically: true, encoding: .utf8)
        #expect(try await !Self.acpAsks(qualified, session, recorder, direct))
        let userConfig = home.appendingPathComponent(".fake-agent/settings.json")
        try FileManager.default.createDirectory(at: userConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"mcpServers":{"Ensemble":{"command":"/usr/bin/true"}}}"#.write(to: userConfig, atomically: true, encoding: .utf8)
        #expect(try await Self.acpAsks(qualified, session, recorder, direct))
        // A config that cannot be read confirms nothing either.
        try "not json".write(to: userConfig, atomically: true, encoding: .utf8)
        #expect(try await Self.acpAsks(qualified, session, recorder, direct))
        try FileManager.default.removeItem(at: userConfig)
        #expect(try await !Self.acpAsks(qualified, session, recorder, direct))
        await qualified.shutdown()

        // Every agent shipped today: its tool names do not say which server answers, so the exact name asks as well.
        let shipped = Self.acpEngine(h, attached: true, naming: nil, home: home, tag: "shipped")
        let shippedRecorder = ACPRecorder()
        let shippedStream = shipped.events()
        let shippedListener = Task { for await event in shippedStream { await shippedRecorder.append(event) } }
        defer { shippedListener.cancel() }
        let shippedSession = try await h.session(shipped)
        #expect(try await Self.acpAsks(shipped, shippedSession, shippedRecorder, direct))
        await shipped.shutdown()

        // Without Ensemble's tools attached the call is asked about like any other.
        let plain = Self.acpEngine(h, attached: false, naming: Self.qualifiedNaming, home: home, tag: "plain")
        let plainRecorder = ACPRecorder()
        let plainStream = plain.events()
        let plainListener = Task { for await event in plainStream { await plainRecorder.append(event) } }
        defer { plainListener.cancel() }
        let plainSession = try await h.session(plain)
        #expect(try await Self.acpAsks(plain, plainSession, plainRecorder, direct))
        await plain.shutdown()
        await h.finish()
    }

    @Test func everyShippedACPAgentKeepsItsPromptForTheImageTool() {
        for agent in ACPAgentRegistry.all { #expect(agent.mcpToolNaming == nil, "\(agent.id)") }
    }
}
#endif
