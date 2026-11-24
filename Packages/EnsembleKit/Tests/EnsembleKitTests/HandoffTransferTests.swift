import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// Records every prompt's text.
private final class HandoffRecordingEngine: RouterFakeEngine, @unchecked Sendable {
    let prompts = Mutex<[(sessionID: String, text: String)]>([])

    func recordedPrompts(for sessionID: String) -> [String] {
        prompts.withLock { $0.filter { $0.sessionID == sessionID }.map(\.text) }
    }

    override func prompt(_ sessionID: String, text: String, files: [URL]) async throws {
        prompts.withLock { $0.append((sessionID, text)) }
        try await super.prompt(sessionID, text: text, files: files)
    }
}

/// A throwaway git repository with one commit, and a trust list of its own.
private struct HandoffRepo {
    let folder: URL
    let root: String
    let trust: WorkspaceTrust

    init() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        folder = base.appendingPathComponent("ens-handoff-\(UUID().uuidString.prefix(8))")
        let repo = folder.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        root = repo.path
        trust = WorkspaceTrust(fileURL: folder.appendingPathComponent("trusted.json"), homeDirectory: "/nonexistent-home")
        try git("init", "-q", "-b", "main")
        try git("config", "user.email", "test@example.com")
        try git("config", "user.name", "Test")
        try git("config", "commit.gpgsign", "false")
        try write("Package.swift", "// one\n")
        try git("add", "-A")
        try git("commit", "-q", "-m", "First")
    }

    func write(_ path: String, _ text: String) throws {
        try text.write(toFile: (root as NSString).appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    func git(_ args: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", root] + args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

/// The cross-engine handoff carries the folder's git state and the last failing command, read locally, and a delta
/// back to an engine sends git state again only when it changed.
@MainActor
@Suite struct HandoffTransferTests {
    private let gpt = ModelRef(providerID: "openai", id: "gpt-6")
    private let haiku = ModelRef(providerID: "claude-code", id: "haiku")

    private func makeStore(trust: WorkspaceTrust) -> (SessionStore, HandoffRecordingEngine, HandoffRecordingEngine) {
        let openCode = HandoffRecordingEngine(name: "opencode")
        let claude = HandoffRecordingEngine(name: "claude")
        openCode.state.withLock { $0.models = [ModelInfo(ref: gpt, name: "GPT-6", providerName: "OpenAI")] }
        claude.state.withLock { $0.models = [ModelInfo(ref: haiku, name: "Haiku 5.5", providerName: "Claude")] }
        let router = EngineRouter(fallback: openCode)
        router.register(claude, providers: ["claude-code": .subscription, "claude-code-api": .apiKey], id: "claude", name: "Claude")
        let store = SessionStore(engine: router, threadLinksURL: nil)
        store.worktrees.git = SessionWorktreeGit(trust: trust)
        return (store, openCode, claude)
    }

    /// Ends the running turn on `engine`'s backing session.
    private func finishTurn(_ engine: HandoffRecordingEngine, backing: String, session: SessionModel) async throws {
        engine.send(.executionEnded(sessionID: backing, outcome: "completed", error: nil))
        engine.send(.activity(sessionID: backing, .idle))
        try await waitUntil("turn finished") { !session.isWorking }
    }

    @Test func firstHandoffCarriesGitStateAndTheLastFailingCommand() async throws {
        let repo = try HandoffRepo()
        defer { repo.remove() }
        try repo.trust.trust(repo.root)
        let (store, openCode, claude) = makeStore(trust: repo.trust)
        await store.start()
        defer { store.stopListening() }

        let session = try await store.newSession(directory: repo.root, model: gpt, permissionMode: .ask)
        await store.send("Fix the build", to: session.id)
        openCode.send(.toolUpdated(sessionID: session.id, ToolCallInfo(
            id: "t1", name: "bash", title: "swift build", status: .failed,
            outputPreview: "Compiling\nerror: cannot find 'Foo' in scope")))
        try await waitUntil("tool row") { session.items.contains { if case .tool = $0 { true } else { false } } }
        try await finishTurn(openCode, backing: session.id, session: session)
        try repo.write("Package.swift", "// two\n")

        await store.continueOnModel(haiku, for: session.id)

        let backing = store.backingSessionID(for: session.id)
        let sent = try #require(claude.recordedPrompts(for: backing).first)
        #expect(sent.hasPrefix(CrossEngineHandoff.preambleHeader))
        #expect(sent.contains("Git branch: main"))
        #expect(sent.contains("M Package.swift"))
        #expect(sent.contains("+// two"))
        #expect(sent.contains("Last failing command: swift build"))
        #expect(sent.contains("error: cannot find 'Foo' in scope"))
        #expect(sent.hasSuffix(CrossEngineHandoff.promptSeparator + SessionStore.autoContinueText))
        // The git part sits inside the preamble, so the bubble shows only what was sent.
        #expect(CrossEngineHandoff.stripHandoff(from: sent) == SessionStore.autoContinueText)
        let bubbles = session.items.compactMap { if case .user(_, let text, _) = $0 { text } else { nil } }
        #expect(bubbles == ["Fix the build", SessionStore.autoContinueText])
    }

    @Test func deltaBackSendsGitStateAgainOnlyWhenItChanged() async throws {
        let repo = try HandoffRepo()
        defer { repo.remove() }
        try repo.trust.trust(repo.root)
        let (store, openCode, claude) = makeStore(trust: repo.trust)
        await store.start()
        defer { store.stopListening() }

        let session = try await store.newSession(directory: repo.root, model: gpt, permissionMode: .ask)
        await store.send("Start", to: session.id)
        try await finishTurn(openCode, backing: session.id, session: session)
        try repo.write("Package.swift", "// two\n")

        // To Claude: first handoff, git state goes.
        await store.continueOnModel(haiku, for: session.id)
        let claudeBacking = store.backingSessionID(for: session.id)
        #expect(claude.recordedPrompts(for: claudeBacking).last?.contains("Git branch: main") == true)
        try await finishTurn(claude, backing: claudeBacking, session: session)

        // Back to OpenCode, then to Claude again with nothing changed on disk: no git section the second time.
        await store.continueOnModel(gpt, for: session.id)
        try await finishTurn(openCode, backing: session.id, session: session)
        await store.continueOnModel(haiku, for: session.id)
        #expect(store.backingSessionID(for: session.id) == claudeBacking)
        let unchanged = try #require(claude.recordedPrompts(for: claudeBacking).last)
        #expect(!unchanged.contains("Git branch:"))
        try await finishTurn(claude, backing: claudeBacking, session: session)

        // A change on disk, then back and forth again: Claude gets the git section with the new diff.
        try repo.write("Package.swift", "// three\n")
        await store.continueOnModel(gpt, for: session.id)
        try await finishTurn(openCode, backing: session.id, session: session)
        await store.continueOnModel(haiku, for: session.id)
        let changed = try #require(claude.recordedPrompts(for: claudeBacking).last)
        #expect(changed.contains("Git branch: main"))
        #expect(changed.contains("+// three"))
    }

    @Test func untrustedFolderSendsNoGitState() async throws {
        let repo = try HandoffRepo()
        defer { repo.remove() }
        let (store, openCode, claude) = makeStore(trust: repo.trust)
        await store.start()
        defer { store.stopListening() }

        let session = try await store.newSession(directory: repo.root, model: gpt, permissionMode: .ask)
        await store.send("Start", to: session.id)
        try await finishTurn(openCode, backing: session.id, session: session)
        try repo.write("Package.swift", "// two\n")

        await store.continueOnModel(haiku, for: session.id)

        let sent = try #require(claude.recordedPrompts(for: store.backingSessionID(for: session.id)).first)
        #expect(!sent.contains("Git branch:"))
        #expect(sent.contains("Start"))
    }

    @Test func fingerprintSeesAChangeLateInAnOversizedDiff() async throws {
        let repo = try HandoffRepo()
        defer { repo.remove() }
        try repo.trust.trust(repo.root)
        let (store, _, _) = makeStore(trust: repo.trust)
        let lines = (0..<2_000).map { "line \($0) of a long generated file" }
        try repo.write("Big.txt", lines.joined(separator: "\n") + "\n")
        try repo.git("add", "-A")
        try repo.git("commit", "-q", "-m", "Big")
        var edited = lines.map { $0 + " edited" }
        try repo.write("Big.txt", edited.joined(separator: "\n") + "\n")
        let first = try #require(await store.handoffGitSnapshot(directory: repo.root))
        #expect(first.diff.utf8.count > CrossEngineHandoff.defaultGitDiffMaxBytes)

        // Same files, same line counts: only the last line differs.
        edited[edited.count - 1] += " again"
        try repo.write("Big.txt", edited.joined(separator: "\n") + "\n")
        let second = try #require(await store.handoffGitSnapshot(directory: repo.root))
        #expect(first.diffStat == second.diffStat)
        #expect(first.fingerprint != second.fingerprint)
    }

    @Test func originalRequestIsPinnedOnlyWhenEarlyTurnsWereDropped() async throws {
        let repo = try HandoffRepo()
        defer { repo.remove() }
        let (store, openCode, claude) = makeStore(trust: repo.trust)
        await store.start()
        defer { store.stopListening() }

        // Short conversation: the first prompt is already in the transcript part, so it is not pinned again.
        let short = try await store.newSession(directory: repo.root, model: gpt, permissionMode: .ask)
        await store.send("Fix the build", to: short.id)
        try await finishTurn(openCode, backing: short.id, session: short)
        await store.continueOnModel(haiku, for: short.id)
        let shortSent = try #require(claude.recordedPrompts(for: store.backingSessionID(for: short.id)).first)
        #expect(!shortSent.contains("Original request:"))

        // Long conversation: early turns are dropped, so the first prompt is pinned.
        let long = try await store.newSession(directory: repo.root, model: gpt, permissionMode: .ask)
        await store.send("Fix the build in the parser module", to: long.id)
        try await finishTurn(openCode, backing: long.id, session: long)
        for turn in 0..<12 {
            await store.send("Step \(turn): " + String(repeating: "more detail ", count: 150), to: long.id)
            try await finishTurn(openCode, backing: long.id, session: long)
        }
        await store.continueOnModel(haiku, for: long.id)
        let longSent = try #require(claude.recordedPrompts(for: store.backingSessionID(for: long.id)).first)
        #expect(longSent.contains("(Earlier turns omitted to fit context budget)"))
        #expect(longSent.contains("Original request:\nFix the build in the parser module"))
    }

    @Test func sectionsGoInsideThePreamble() {
        let transcript = CrossEngineHandoff.preambleHeader + "\nUser: hi\n" + CrossEngineHandoff.preambleFooter
        let joined = CrossEngineHandoff.appending("Git branch: main", to: transcript)
        #expect(joined == CrossEngineHandoff.preambleHeader + "\nUser: hi\n\nGit branch: main\n" + CrossEngineHandoff.preambleFooter)
        let alone = CrossEngineHandoff.appending("Git branch: main", to: "")
        #expect(alone == CrossEngineHandoff.preambleHeader + "\nGit branch: main\n" + CrossEngineHandoff.preambleFooter)
        #expect(CrossEngineHandoff.appending("", to: transcript) == transcript)
        let message = alone + CrossEngineHandoff.promptSeparator + "Continue"
        #expect(CrossEngineHandoff.stripHandoff(from: message) == "Continue")
    }
}
