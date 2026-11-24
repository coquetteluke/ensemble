import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// Records every prompt's text, and ends the running turn when interrupted, like a real engine does.
private final class ContinueFakeEngine: RouterFakeEngine, @unchecked Sendable {
    let prompts = Mutex<[(sessionID: String, text: String)]>([])

    func recordedPrompts(for sessionID: String) -> [String] {
        prompts.withLock { $0.filter { $0.sessionID == sessionID }.map(\.text) }
    }

    override func prompt(_ sessionID: String, text: String, files: [URL]) async throws {
        prompts.withLock { $0.append((sessionID, text)) }
        try await super.prompt(sessionID, text: text, files: files)
    }

    enum InterruptBehaviour { case stops, fails, ignored }
    let interruptBehaviour = Mutex(InterruptBehaviour.stops)

    override func interrupt(_ sessionID: String) async throws {
        try await super.interrupt(sessionID)
        switch interruptBehaviour.withLock({ $0 }) {
        case .stops:
            send(.executionEnded(sessionID: sessionID, outcome: "interrupted", error: nil))
            send(.activity(sessionID: sessionID, .idle))
        case .fails:
            throw URLError(.cannotConnectToHost)
        case .ignored:
            break
        }
    }
}

@MainActor
@Suite struct ContinueOnModelTests {
    private let gpt = ModelRef(providerID: "openai", id: "gpt-6")
    private let grok = ModelRef(providerID: "xai", id: "grok-5")
    private let haiku = ModelRef(providerID: "claude-code", id: "haiku")

    private func makeRouter() -> (EngineRouter, ContinueFakeEngine, ContinueFakeEngine) {
        let openCode = ContinueFakeEngine(name: "opencode")
        let claude = ContinueFakeEngine(name: "claude")
        openCode.state.withLock {
            $0.models = [
                ModelInfo(ref: gpt, name: "GPT-6", providerName: "OpenAI"),
                ModelInfo(ref: grok, name: "Grok 5", providerName: "xAI"),
            ]
        }
        claude.state.withLock { $0.models = [ModelInfo(ref: haiku, name: "Haiku 5.5", providerName: "Claude")] }
        let router = EngineRouter(fallback: openCode)
        router.register(claude, providers: ["claude-code": .subscription, "claude-code-api": .apiKey], id: "claude", name: "Claude")
        return (router, openCode, claude)
    }

    /// A session on OpenCode with one finished turn.
    private func sessionWithOneTurn(_ store: SessionStore, _ openCode: ContinueFakeEngine) async throws -> SessionModel {
        let session = try await store.newSession(directory: "/tmp/proj", model: gpt, permissionMode: .ask)
        await store.send("Fix the build", to: session.id)
        openCode.send(.textDelta(sessionID: session.id, itemID: "a1", delta: "Half way through the build fix."))
        openCode.send(.executionEnded(sessionID: session.id, outcome: "completed", error: nil))
        openCode.send(.activity(sessionID: session.id, .idle))
        try await waitUntil("first turn finished") {
            !session.isWorking && session.items.contains { if case .agentText = $0 { true } else { false } }
        }
        return session
    }

    private func userBubbles(_ session: SessionModel) -> [String] {
        session.items.compactMap { if case .user(_, let text, _) = $0 { text } else { nil } }
    }

    @Test func idleSessionContinuesOnAnotherEngineWithHandoff() async throws {
        let (router, openCode, claude) = makeRouter()
        let store = SessionStore(engine: router, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        let session = try await sessionWithOneTurn(store, openCode)

        await store.continueOnModel(haiku, for: session.id)

        let backing = store.backingSessionID(for: session.id)
        #expect(backing != session.id)
        #expect(store.sessions.map(\.id) == [session.id])
        #expect(session.info.model == haiku)
        #expect(store.stagedModel(for: session.id) == nil)
        let sent = try #require(claude.recordedPrompts(for: backing).first)
        #expect(sent.contains(CrossEngineHandoff.preambleHeader))
        #expect(sent.contains("Fix the build"))
        #expect(sent.contains("Half way through the build fix."))
        #expect(sent.hasSuffix(CrossEngineHandoff.promptSeparator + SessionStore.autoContinueText))
        #expect(userBubbles(session) == ["Fix the build", SessionStore.autoContinueText])
        // Nothing more went to the old engine.
        #expect(openCode.recordedPrompts(for: session.id) == ["Fix the build"])
    }

    @Test func runningTurnStopsFirstThenContinuesOnAnotherEngine() async throws {
        let (router, openCode, claude) = makeRouter()
        let store = SessionStore(engine: router, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: "/tmp/proj", model: gpt, permissionMode: .ask)
        await store.send("Fix the build", to: session.id)
        #expect(session.isWorking)
        #expect(store.sendNowBehavior(for: session.id) != .send)

        await store.continueOnModel(haiku, for: session.id)

        #expect(openCode.calls.contains("interrupt:\(session.id)"))
        let backing = store.backingSessionID(for: session.id)
        #expect(backing != session.id)
        let sent = try #require(claude.recordedPrompts(for: backing).first)
        #expect(sent.hasSuffix(CrossEngineHandoff.promptSeparator + SessionStore.autoContinueText))
        #expect(store.queue(for: session.id).isEmpty)
        #expect(openCode.recordedPrompts(for: session.id) == ["Fix the build"])
    }

    @Test func idleSessionContinuesOnAnotherModelOfTheSameEngine() async throws {
        let (router, openCode, claude) = makeRouter()
        let store = SessionStore(engine: router, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        let session = try await sessionWithOneTurn(store, openCode)

        await store.continueOnModel(grok, for: session.id)

        #expect(session.info.model == grok)
        #expect(store.backingSessionID(for: session.id) == session.id)
        #expect(openCode.calls.contains("switch:\(session.id):xai/grok-5"))
        #expect(openCode.recordedPrompts(for: session.id) == ["Fix the build", SessionStore.autoContinueText])
        #expect(claude.recordedPrompts(for: session.id).isEmpty)
    }

    @Test func failedStopSendsNothingAndPutsTheStagedModelBack() async throws {
        let (router, openCode, claude) = makeRouter()
        let store = SessionStore(engine: router, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: "/tmp/proj", model: gpt, permissionMode: .ask)
        await store.send("Fix the build", to: session.id)
        openCode.interruptBehaviour.withLock { $0 = .fails }

        await store.continueOnModel(haiku, for: session.id)

        #expect(openCode.calls.contains("interrupt:\(session.id)"))
        #expect(store.lastError?.hasPrefix("Could not stop the agent") == true)
        #expect(store.stagedModel(for: session.id) == nil)
        #expect(session.info.model == gpt)
        #expect(store.queue(for: session.id).isEmpty)
        #expect(claude.prompts.withLock { $0.isEmpty })
        #expect(openCode.recordedPrompts(for: session.id) == ["Fix the build"])
    }

    @Test func turnThatNeverStopsSendsNothing() async throws {
        let (router, openCode, claude) = makeRouter()
        let store = SessionStore(engine: router, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: "/tmp/proj", model: gpt, permissionMode: .ask)
        await store.send("Fix the build", to: session.id)
        // Picked earlier for the next message; a failed Continue on puts it back.
        #expect(await store.changeModel(grok, for: session.id) == .stagedForNextMessage(grok))
        openCode.interruptBehaviour.withLock { $0 = .ignored }
        let before = SessionStore.continueOnStopTimeout
        SessionStore.continueOnStopTimeout = .milliseconds(300)
        defer { SessionStore.continueOnStopTimeout = before }

        await store.continueOnModel(haiku, for: session.id)

        #expect(session.isWorking)
        #expect(store.lastError == "The agent did not stop, so nothing was sent to Haiku 5.5")
        #expect(store.stagedModel(for: session.id) == grok)
        #expect(store.queue(for: session.id).isEmpty)
        #expect(claude.prompts.withLock { $0.isEmpty })
        #expect(openCode.recordedPrompts(for: session.id) == ["Fix the build"])
    }

    @Test func theCurrentModelIsRefusedWithAReason() async throws {
        let (router, openCode, claude) = makeRouter()
        let store = SessionStore(engine: router, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        let session = try await store.newSession(directory: "/tmp/proj", model: gpt, permissionMode: .ask)
        await store.send("Fix the build", to: session.id)
        #expect(await store.changeModel(grok, for: session.id) == .stagedForNextMessage(grok))

        await store.continueOnModel(gpt, for: session.id)

        #expect(store.lastError == "This conversation is already on GPT-6")
        #expect(session.isWorking)
        #expect(store.stagedModel(for: session.id) == grok)
        #expect(!openCode.calls.contains("interrupt:\(session.id)"))
        #expect(openCode.recordedPrompts(for: session.id) == ["Fix the build"])
        #expect(claude.prompts.withLock { $0.isEmpty })
    }

    @Test func subagentIsRefusedWithAReason() async throws {
        let (router, openCode, claude) = makeRouter()
        let store = SessionStore(engine: router, threadLinksURL: nil)
        store.seed(StoreSeed(sessions: [
            EngineSession(id: "root", title: "Root", directory: "/tmp/proj", model: gpt),
            EngineSession(id: "child", parentID: "root", title: "Helper", directory: "/tmp/proj", model: gpt),
        ]))
        let child = try #require(store.session("child"))
        #expect(child.isSubagent)

        await store.continueOnModel(haiku, for: "child")

        #expect(store.lastError == "A subagent uses the model its parent picked")
        #expect(store.stagedModel(for: "child") == nil)
        #expect(openCode.prompts.withLock { $0.isEmpty })
        #expect(claude.prompts.withLock { $0.isEmpty })
    }

    @Test func roomAgentSessionIsRefusedWithAReason() async throws {
        let (router, openCode, claude) = makeRouter()
        let store = SessionStore(engine: router, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }
        let session = try await sessionWithOneTurn(store, openCode)
        store.sessionAgentIDs[session.id] = [UUID()]

        await store.continueOnModel(haiku, for: session.id)

        #expect(store.lastError == "A room agent uses the model its room picked")
        #expect(session.info.model == gpt)
        #expect(store.stagedModel(for: session.id) == nil)
        #expect(claude.prompts.withLock { $0.isEmpty })
        #expect(openCode.recordedPrompts(for: session.id) == ["Fix the build"])
    }

    @Test func unknownSessionDoesNothing() async throws {
        let (router, openCode, claude) = makeRouter()
        let store = SessionStore(engine: router, threadLinksURL: nil)
        await store.start()
        defer { store.stopListening() }

        await store.continueOnModel(haiku, for: "no-such-session")

        #expect(openCode.prompts.withLock { $0.isEmpty })
        #expect(claude.prompts.withLock { $0.isEmpty })
    }
}
