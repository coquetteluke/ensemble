import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// Records what it was asked to run and answers with a set result; never starts a process.
private final class FakeOfficialAppRunner: OfficialAppCommandRunning {
    private let requests = Mutex<[OfficialAppCommandRequest]>([])
    let chunks: [String]
    let result: OfficialAppCommandResult

    init(chunks: [String] = [], result: OfficialAppCommandResult) {
        self.chunks = chunks
        self.result = result
    }

    var recorded: [OfficialAppCommandRequest] { requests.withLock { $0 } }

    func run(_ request: OfficialAppCommandRequest, onOutput: @escaping @Sendable (String) -> Void) async -> OfficialAppCommandResult {
        requests.withLock { $0.append(request) }
        for chunk in chunks { onOutput(chunk) }
        return result
    }
}

private final class FoundPages: Sendable {
    private let urls = Mutex<[URL]>([])
    func add(_ url: URL) { urls.withLock { $0.append(url) } }
    var all: [URL] { urls.withLock { $0 } }
}

@Suite struct OfficialAppSignInTests {
    private let claude = OfficialAppLaunch(executable: URL(fileURLWithPath: "/Users/me/.local/bin/claude"),
                                           environment: ["HOME": "/Users/me", "PATH": "/usr/bin"])
    private let agy = OfficialAppLaunch(executable: URL(fileURLWithPath: "/opt/homebrew/bin/agy"), environment: ["HOME": "/Users/me"])

    @Test func commandsAreTheOnesEachAppsHelpLists() throws {
        let claudeOut = try #require(OfficialAppAuthCommand.command(.claude, .signOut))
        #expect(claudeOut.arguments == ["auth", "logout"])
        #expect(claudeOut.displayText == "claude auth logout")
        let claudeIn = try #require(OfficialAppAuthCommand.command(.claude, .signIn))
        #expect(claudeIn.arguments == ["auth", "login", "--claudeai"])
        let agyIn = try #require(OfficialAppAuthCommand.command(.antigravity, .signIn))
        #expect(agyIn.displayText == "agy acp --login")
        // agy has no sign-out command, so none is made up.
        #expect(OfficialAppAuthCommand.command(.antigravity, .signOut) == nil)
        // A sign-in waits for the browser; a sign-out does not.
        #expect(claudeIn.timeout > claudeOut.timeout)
    }

    @Test func signOutRunsTheAppsOwnCommandWithTheAgentsEnvironment() async throws {
        let runner = FakeOfficialAppRunner(result: OfficialAppCommandResult(exitCode: 0, output: "Successfully logged out\r\n"))
        let command = try #require(OfficialAppAuthCommand.command(.claude, .signOut))
        let outcome = await OfficialAppAuth(runner: runner).perform(command, launch: claude)
        #expect(outcome == .succeeded)
        #expect(runner.recorded == [OfficialAppCommandRequest(executable: claude.executable, arguments: ["auth", "logout"],
                                                              environment: claude.environment, timeout: .seconds(30))])
    }

    @Test func aFailedCommandShowsItsLastLineWithoutTerminalCodes() async throws {
        let output = "Signing out\r\n\u{1B}[31mError:\u{1B}[0m could not reach the keychain\r\n\r\n"
        let runner = FakeOfficialAppRunner(result: OfficialAppCommandResult(exitCode: 1, output: output))
        let command = try #require(OfficialAppAuthCommand.command(.claude, .signOut))
        let outcome = await OfficialAppAuth(runner: runner).perform(command, launch: claude)
        #expect(outcome == .failed("claude auth logout failed (exit code 1): Error: could not reach the keychain"))
    }

    @Test func aSignInThatRunsOutOfTimeSaysSo() async throws {
        let runner = FakeOfficialAppRunner(result: OfficialAppCommandResult(output: "\u{1B}]8;;https://x.test\u{07}Waiting\u{1B}]8;;\u{07}\n", timedOut: true))
        let command = try #require(OfficialAppAuthCommand.command(.antigravity, .signIn))
        let outcome = await OfficialAppAuth(runner: runner).perform(command, launch: agy)
        #expect(outcome == .failed("agy acp --login did not finish within 10 minutes and was stopped: Waiting"))
        #expect(runner.recorded.first?.arguments == ["acp", "--login"])
        #expect(runner.recorded.first?.executable == agy.executable)
    }

    @Test func aCommandThatDoesNotStartOrIsCancelled() async throws {
        let command = try #require(OfficialAppAuthCommand.command(.antigravity, .signIn))
        let notStarted = FakeOfficialAppRunner(result: OfficialAppCommandResult(launchError: "Permission denied"))
        #expect(await OfficialAppAuth(runner: notStarted).perform(command, launch: agy) == .failed("Could not start agy: Permission denied"))
        let cancelled = FakeOfficialAppRunner(result: OfficialAppCommandResult(output: "Opening browser", cancelled: true))
        #expect(await OfficialAppAuth(runner: cancelled).perform(command, launch: agy) == .cancelled)
        let stopped = FakeOfficialAppRunner(result: OfficialAppCommandResult())
        #expect(await OfficialAppAuth(runner: stopped).perform(command, launch: agy) == .failed("agy acp --login stopped."))
    }

    @Test func theSignInPageIsTheFirstAddressInAWholeLineReportedOnce() async throws {
        // The address arrives in two pieces, in colour, ending a sentence; a later address is not reported.
        let runner = FakeOfficialAppRunner(chunks: [
            "Opening browser to sign in\r\n",
            "If the browser did not open, visit: \u{1B}[4mhttps://claude.ai/oauth/auth",
            "orize?code=true&state=abc\u{1B}[0m.\r\n",
            "Or https://example.com/other\r\n",
        ], result: OfficialAppCommandResult(exitCode: 0))
        let found = FoundPages()
        let command = try #require(OfficialAppAuthCommand.command(.claude, .signIn))
        let outcome = await OfficialAppAuth(runner: runner).perform(command, launch: claude) { found.add($0) }
        #expect(outcome == .succeeded)
        #expect(found.all == [URL(string: "https://claude.ai/oauth/authorize?code=true&state=abc")!])
    }

    @Test func onlyHTTPSAddressesCount() {
        #expect(OfficialAppAuth.firstWebAddress(in: "visit http://example.com/login\n") == nil)
        #expect(OfficialAppAuth.firstWebAddress(in: "(see https://accounts.google.com/o/oauth2/auth?x=1)") ==
            URL(string: "https://accounts.google.com/o/oauth2/auth?x=1"))
    }

    // MARK: The terminal runner, with system commands only (never claude or agy)

    @Test func theTerminalRunnerReportsTheExitCodeAndOutput() async {
        let lock = Mutex<[String]>([])
        let request = OfficialAppCommandRequest(executable: URL(fileURLWithPath: "/bin/sh"),
                                                arguments: ["-c", "printf 'Signed out of nothing\\n'; exit 3"],
                                                environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(20))
        let result = await OfficialAppTerminalRunner().run(request) { chunk in lock.withLock { $0.append(chunk) } }
        let printed = lock.withLock { $0 }
        #expect(result.exitCode == 3)
        #expect(result.output.contains("Signed out of nothing"))
        #expect(printed.joined().contains("Signed out of nothing"))
        #expect(!result.timedOut && !result.cancelled && result.launchError == nil)
    }

    @Test func theTerminalRunnerStopsACommandThatRunsTooLong() async {
        let request = OfficialAppCommandRequest(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                environment: [:], timeout: .milliseconds(300))
        let started = ContinuousClock.now
        let result = await OfficialAppTerminalRunner().run(request) { _ in }
        #expect(result.timedOut)
        #expect(result.exitCode == nil)
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func cancellingTheTaskStopsTheCommand() async {
        let request = OfficialAppCommandRequest(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                environment: [:], timeout: .seconds(60))
        let started = ContinuousClock.now
        let task = Task { await OfficialAppTerminalRunner().run(request) { _ in } }
        try? await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let result = await task.value
        #expect(result.cancelled)
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func aMissingExecutableIsALaunchError() async {
        let request = OfficialAppCommandRequest(executable: URL(fileURLWithPath: "/nonexistent/claude"), arguments: ["auth", "logout"],
                                                environment: [:], timeout: .seconds(5))
        let result = await OfficialAppTerminalRunner().run(request) { _ in }
        #expect(result.launchError != nil)
    }

    // MARK: Launch environments

    @Test func theLaunchesUseTheEnginesExecutableAndDropAPIKeys() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("official-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let base = ["HOME": folder.path, "PATH": "/usr/bin", "ANTHROPIC_API_KEY": "sk-test", "GEMINI_API_KEY": "g-test"]

        let claudeEngine = ClaudeCodeEngine(configuration: .init(executablePath: "/bin/echo", storeURL: folder.appendingPathComponent("claude.json"),
                                                                 projectsDirectory: folder, baseEnvironment: base))
        let claudeLaunch = try #require(await claudeEngine.officialAppLaunch())
        #expect(claudeLaunch.executable.path == "/bin/echo")
        #expect(claudeLaunch.environment["ANTHROPIC_API_KEY"] == nil)
        #expect(claudeLaunch.environment["HOME"] == folder.path)

        let acp = ACPEngine(configuration: .init(agent: ACPAgentRegistry.antigravity, executablePath: "/bin/echo",
                                                 storeURL: folder.appendingPathComponent("acp.json"), workDirectory: folder, baseEnvironment: base))
        let agyLaunch = try #require(await acp.officialAppLaunch())
        #expect(agyLaunch.executable.path == "/bin/echo")
        #expect(agyLaunch.environment["GEMINI_API_KEY"] == nil)
        // Nothing is running, so the agent can be restarted.
        #expect(await acp.restartAfterSignIn())

        let missing = ClaudeCodeEngine(configuration: .init(executablePath: folder.appendingPathComponent("claude").path,
                                                            storeURL: folder.appendingPathComponent("claude2.json"), projectsDirectory: folder,
                                                            baseEnvironment: base))
        #expect(await missing.officialAppLaunch() == nil)

        let found = OfficialAppLaunch.antigravity(executablePath: "/opt/homebrew/bin/agy", baseEnvironment: base)
        #expect(found.environment["GEMINI_API_KEY"] == nil)
        #expect(found.environment["ANTHROPIC_API_KEY"] == nil)
    }
}
