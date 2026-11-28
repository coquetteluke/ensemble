#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import EnsembleKit

/// Fixes from the agent tools bug hunt: hidden helpers' subagents, Try again's model, review labels in Markdown, the
/// agent process binding and subagents of switched threads.
@MainActor
@Suite(.serialized) struct BugHuntKitagentsTests {
    static let gemini = ModelRef(providerID: "antigravity", id: "gemini-3-pro")

    // MARK: Subagents of hidden helpers

    @Test func aSubagentOfAHiddenHelperIsRefusedLikeTheHelper() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.secondOpinion = (Self.gemini, "Gemini 3 Pro")
        app.add("A", mode: .bypass)
        // "helper" is hidden: the app gives out no session for it, but its subagent is known and points up to it.
        app.add("child", mode: .bypass, parent: "helper")
        let coordinator = app.coordinator()
        let caller = AgentToolsCaller(sessionID: "child")
        let asked = await coordinator.handle(.askAgent(AskAgentInput(model: "", question: "Is this right?")), caller: caller)
        #expect(asked.isError && asked.text == "Ensemble has no session for this call.")
        let picture = await coordinator.handle(.generateImage(GenerateImageInput(prompt: "A red fox")), caller: caller)
        #expect(picture.isError && picture.text == "Ensemble has no session for this call.")
        let proposed = await coordinator.handle(.propose(SessionProposalInput(title: "t", brief: "b")), caller: caller)
        #expect(proposed.isError)
        #expect(app.asked.isEmpty && app.requests.isEmpty)
        #expect(coordinator.imageCards(for: "child").isEmpty && coordinator.proposals(for: "child").isEmpty)

        // A subagent of a session the app gives out still speaks for that session.
        app.add("child", mode: .bypass, parent: "A")
        let answered = await coordinator.handle(.askAgent(AskAgentInput(model: "", question: "Is this right?")), caller: caller)
        #expect(answered.text == "Answer from Gemini 3 Pro.")
        #expect(app.asked.count == 1)
    }

    // MARK: Try again

    @Test func tryAgainSendsTheRequestToTheModelTheCardNames() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .bypass)
        let coordinator = app.coordinator()
        let caller = AgentToolsCaller(sessionID: "A")
        app.answer = { _ in .failure(.provider("Rate limit reached")) }
        _ = await coordinator.handle(.generateImage(GenerateImageInput(prompt: "A red fox", path: "fox.png")), caller: caller)
        let card = try #require(coordinator.imageCards(for: "A").last)
        #expect(card.canRetry && card.model == ImageToolApp.mock)

        // The user then picks another image model, billed to an API key. Try again still goes to the card's model.
        let other = ModelRef(providerID: "openai", id: "gpt-image-2")
        app.route = .route(ImageRoute(model: other, name: "GPT Image 2", providerName: "OpenAI", billing: .apiKey))
        app.answer = { _ in .success(GeneratedImageData(data: TestPictures.png, mime: "image/png")) }
        await coordinator.retryImage(card.id)
        #expect(app.requests.map(\.model) == [ImageToolApp.mock, ImageToolApp.mock])
        let retried = try #require(coordinator.imageCards(for: "A").first { $0.id == card.id })
        #expect(retried.status == .saved && retried.model == ImageToolApp.mock && retried.modelName == "Mock Image 1")
        #expect(retried.billing == .free)

        // A card whose model cannot make pictures takes the model chosen now.
        app.answer = { _ in .failure(.cannotMakeImages("no pictures")) }
        _ = await coordinator.handle(.generateImage(GenerateImageInput(prompt: "An owl", path: "owl.png")), caller: caller)
        let cannot = try #require(coordinator.imageCards(for: "A").last)
        #expect(cannot.needsAnotherModel && cannot.model == other)
        app.route = .route(ImageRoute(model: ImageToolApp.mock, name: "Mock Image 1", providerName: "Mock images", billing: .free))
        app.answer = { _ in .success(GeneratedImageData(data: TestPictures.png, mime: "image/png")) }
        await coordinator.retryImage(cannot.id)
        #expect(app.requests.last?.model == ImageToolApp.mock)
        #expect(coordinator.imageCards(for: "A").last?.status == .saved)
    }

    // MARK: Review labels

    @Test func reviewLabelsInBoldOrHeadingsAreRead() {
        let bold = SecondOpinionParser.parse("""
        **VERDICT:** DISAGREE

        **SUMMARY:** The fix misses the nil case.

        **CONCERNS:**
        - Crash when the list is empty
        """)
        #expect(bold.verdict == .disagrees)
        #expect(bold.summary == "The fix misses the nil case.")
        #expect(bold.concerns == ["Crash when the list is empty"])

        let headings = SecondOpinionParser.parse("""
        ## VERDICT: AGREE
        > **Summary**: Looks right.
        ### Concerns: none
        """)
        #expect(headings.verdict == .agrees)
        #expect(headings.summary == "Looks right.")
        #expect(headings.concerns.isEmpty)

        let wrapped = SecondOpinionParser.parse("**Verdict: Mixed**\n__Summary: Half of it holds.__\n*Concerns:* - The test is missing")
        #expect(wrapped.verdict == .mixed)
        #expect(wrapped.summary == "Half of it holds.")
        #expect(wrapped.concerns == ["The test is missing"])

        // Plain labels work as before, a bullet is not a label, and words in a value keep their underscores.
        let plain = SecondOpinionParser.parse("""
        VERDICT: DISAGREE
        SUMMARY: __init__ runs twice.
        CONCERNS:
        * Summary: the log says so
        - Verdicts: none given
        """)
        #expect(plain.verdict == .disagrees)
        #expect(plain.summary == "__init__ runs twice.")
        #expect(plain.concerns == ["Summary: the log says so", "Verdicts: none given"])
        #expect(SecondOpinionParser.labelValue("SUMMARY", in: "**Summary of the change:** x") == nil)
    }

    // MARK: The agent process binding

    @Test func anAgentProcessBindingRefusesAHelperAnotherAgentStarts() {
        // agy (pid 2000) and claude (pid 4000) were both started by the app (pid 1000); pid 3000 is a shell inside agy.
        var processes = AgentToolsFakeProcesses(parents: [2000: 1000, 4000: 1000, 3000: 2000])
        let peer = AgentToolsPeer(pid: getpid(), auditToken: nil)
        func refusal(_ binding: AgentToolsBinding, parent: Int32) -> String? {
            processes.helperParent = parent
            return AgentToolsPeerCheck.refusal(peer, binding: binding, processes: processes)
        }
        #expect(refusal(.agentProcess(pid: 2000), parent: 2000) == nil)
        // A helper that claude's shell `exec`s has claude as its parent: any child of the app passes `appChild`, but
        // not the binding that names agy.
        #expect(refusal(.appChild, parent: 4000) == nil)
        #expect(refusal(.agentProcess(pid: 2000), parent: 4000) == "the helper was not started by this session's agent")
        #expect(refusal(.agentProcess(pid: 2000), parent: 3000) != nil)
        // The pid alone is not enough: the process must still be one the app started.
        processes.parents[2000] = 1
        #expect(refusal(.agentProcess(pid: 2000), parent: 2000) != nil)
        #expect(!AgentToolsBinding.agentProcess(pid: 2000).isExact)
    }

    @Test func anAgyKeyIsRefusedFromAClaudeProcessTheAppStarted() throws {
        // claude (pid 4000) was started with its session's private `--mcp-config`; agy (pid 2000) with none. Both are
        // children of the app (pid 1000). The Claude agent's shell `exec`s the helper with agy's borrowed key.
        let config = "/tmp/ensemble-claude-settings-z/agent-tools.json"
        var processes = AgentToolsFakeProcesses(parents: [2000: 1000, 4000: 1000],
                                                arguments: [4000: ["-p", "--mcp-config", config, "--verbose"]])
        let peer = AgentToolsPeer(pid: getpid(), auditToken: nil)
        func refusal(parent: Int32, claudeConfigs: Set<String>) -> String? {
            processes.helperParent = parent
            return AgentToolsPeerCheck.refusal(peer, binding: .appChild, processes: processes, claudeConfigs: claudeConfigs)
        }
        #expect(refusal(parent: 4000, claudeConfigs: [config]) == "the helper was started by another session's agent")
        #expect(refusal(parent: 2000, claudeConfigs: [config]) == nil)
        // Claude's own key still works from its own process.
        processes.helperParent = 4000
        #expect(AgentToolsPeerCheck.refusal(peer, binding: .claude(configPath: config), processes: processes,
                                            claudeConfigs: [config]) == nil)

        // Through the server: the Claude binding it was told about is enough to refuse the agy key from claude.
        let live = AgentToolsLiveParent(4000)
        processes.liveHelperParent = live
        let (server, host, path) = try makeAgentToolsServer(processes: processes)
        defer { server.stop() }
        _ = try #require(server.attachment(for: .session("claude")))
        server.expect(.claude(configPath: config), for: .session("claude"))
        let agyKey = try #require(server.attachment(for: .session("agy"))).key
        func agyCallGetsThrough(from parent: Int32, id: Int) throws -> Bool {
            live.pid = parent
            let client = try AgentToolsRawClient(path: path)
            client.hello(agyKey)
            client.request(id, "ping")
            return client.next(timeout: 5)?["result"] == [:]
        }
        #expect(try !agyCallGetsThrough(from: 4000, id: 1))
        #expect(try agyCallGetsThrough(from: 2000, id: 2))
        #expect(host.calls.isEmpty)
    }

    // MARK: Subagents of switched threads

    @Test func aSubagentOfAThreadSwitchedToOpenCodeSpeaksThroughTheFolderBridge() async throws {
        // A Claude thread whose OpenCode session is "ses_backing", that session's subagent (the store points it at the
        // thread), and a subagent of another thread, all in the same folder.
        let folders = ["claude-thread": "/work/app", "ses_backing": "/work/app", "ses_sub": "/work/app", "ses_stray": "/work/app"]
        let roots = ["ses_backing": "claude-thread", "ses_sub": "claude-thread", "ses_stray": "claude-other"]
        let (server, host, path) = try makeAgentToolsServer(folders: folders, roots: roots)
        defer { server.stop() }
        let target = AgentToolsTarget.folder("/work/app", server: "http://127.0.0.1:4096")
        let key = try #require(server.attachment(for: target)).key
        server.allow(openCodeSession: "ses_backing", on: target)
        let client = try AgentToolsRawClient(path: path)
        client.hello(key)
        // The thread's own id and a subagent of another thread are still refused.
        client.call(1, "browser_snapshot", meta: ["ai.opencode/sessionID": "claude-thread"])
        #expect(client.next()?["result"]?["isError"] == true)
        client.call(2, "browser_snapshot", meta: ["ai.opencode/sessionID": "ses_stray"])
        #expect(client.next()?["result"]?["isError"] == true)
        #expect(host.calls.isEmpty)
        client.call(3, "browser_snapshot", meta: ["ai.opencode/sessionID": "ses_sub"])
        #expect(client.next()?["result"]?["isError"] == false)
        #expect(host.calls.map(\.caller.sessionID) == ["ses_sub"])
    }
}
#endif
