import Foundation
import Synchronization

/// The official command line apps Ensemble runs signed in as the user (Settings > Accounts, "Official apps").
public enum OfficialApp: String, Sendable, CaseIterable {
    case claude
    case antigravity

    /// The command's name in Terminal.
    public var executableName: String {
        switch self {
        case .claude: "claude"
        case .antigravity: "agy"
        }
    }
}

public enum OfficialAppAuthAction: String, Sendable {
    case signIn
    case signOut
}

/// A sign-in or sign-out command an official app offers, from its own help. Ensemble signs in and out only by running
/// these; it never reads, writes or deletes a token, credential file or keychain item itself.
public struct OfficialAppAuthCommand: Equatable, Sendable {
    public var app: OfficialApp
    public var action: OfficialAppAuthAction
    /// After the command's name.
    public var arguments: [String]
    /// How long it may run. A sign-in waits for the person in the browser.
    public var timeout: Duration

    /// The command as typed in Terminal (`claude auth logout`).
    public var displayText: String { ([app.executableName] + arguments).joined(separator: " ") }

    /// The command `app` offers for `action`, or nil when it offers none.
    ///
    /// - `claude auth logout` and `claude auth login --claudeai` (`claude auth --help`; `--claudeai` is the Claude
    ///   subscription sign-in, the default, written out so an API Console login is never picked).
    /// - `agy acp --login` ("Log in with Google interactively, then exit", `agy help acp`). agy 1.5 has no sign-out
    ///   command: its help lists none, so there is no sign-out for Google AI.
    public static func command(_ app: OfficialApp, _ action: OfficialAppAuthAction) -> OfficialAppAuthCommand? {
        switch (app, action) {
        case (.claude, .signOut):
            OfficialAppAuthCommand(app: app, action: action, arguments: ["auth", "logout"], timeout: .seconds(30))
        case (.claude, .signIn):
            OfficialAppAuthCommand(app: app, action: action, arguments: ["auth", "login", "--claudeai"], timeout: .seconds(600))
        case (.antigravity, .signIn):
            OfficialAppAuthCommand(app: app, action: action, arguments: ["acp", "--login"], timeout: .seconds(600))
        case (.antigravity, .signOut):
            nil
        }
    }
}

/// Where an official app is and the environment Ensemble runs it with (the same as its agents get, so the command
/// signs in or out the same account they use).
public struct OfficialAppLaunch: Equatable, Sendable {
    public var executable: URL
    public var environment: [String: String]

    public init(executable: URL, environment: [String: String]) {
        self.executable = executable
        self.environment = environment
    }
}

/// One run of a command, as the runner is asked for it.
public struct OfficialAppCommandRequest: Equatable, Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var timeout: Duration

    public init(executable: URL, arguments: [String], environment: [String: String], timeout: Duration) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.timeout = timeout
    }
}

/// How a command run ended.
public struct OfficialAppCommandResult: Equatable, Sendable {
    /// Nil when it did not start, ran out of time or was stopped.
    public var exitCode: Int32?
    /// The last of what it printed (output and errors together, as in Terminal).
    public var output: String
    public var timedOut: Bool
    /// Stopped because the task that ran it was cancelled.
    public var cancelled: Bool
    /// Why it could not be started.
    public var launchError: String?

    public init(exitCode: Int32? = nil, output: String = "", timedOut: Bool = false, cancelled: Bool = false, launchError: String? = nil) {
        self.exitCode = exitCode
        self.output = output
        self.timedOut = timedOut
        self.cancelled = cancelled
        self.launchError = launchError
    }
}

/// Runs a command for `OfficialAppAuth`. The app's runner uses a terminal of its own (`OfficialAppTerminalRunner`);
/// tests use a fake that records what it was asked to run.
public protocol OfficialAppCommandRunning: Sendable {
    /// Runs `request` until it exits, its time is up, or the calling task is cancelled (which stops it). `onOutput`
    /// gets what it prints as it prints it.
    func run(_ request: OfficialAppCommandRequest, onOutput: @escaping @Sendable (String) -> Void) async -> OfficialAppCommandResult
}

public enum OfficialAppAuthOutcome: Equatable, Sendable {
    case succeeded
    case cancelled
    /// The sentence the row shows.
    case failed(String)
}

/// Runs an official app's own sign-in or sign-out command and says how it went.
public struct OfficialAppAuth: Sendable {
    public let runner: any OfficialAppCommandRunning

    public init(runner: any OfficialAppCommandRunning) {
        self.runner = runner
    }

    /// Runs `command` with `launch`. `onSignInPage` gets the first web address the command prints (a sign-in prints
    /// the page it opens, for when the browser did not come up), once.
    public func perform(_ command: OfficialAppAuthCommand, launch: OfficialAppLaunch,
                        onSignInPage: @escaping @Sendable (URL) -> Void = { _ in }) async -> OfficialAppAuthOutcome {
        let finder = SignInPageFinder(onFound: onSignInPage)
        let request = OfficialAppCommandRequest(executable: launch.executable, arguments: command.arguments,
                                                environment: launch.environment, timeout: command.timeout)
        let result = await runner.run(request) { finder.append($0) }
        return Self.outcome(of: result, command: command)
    }

    static func outcome(of result: OfficialAppCommandResult, command: OfficialAppAuthCommand) -> OfficialAppAuthOutcome {
        if result.cancelled { return .cancelled }
        if let launchError = result.launchError {
            return .failed("Could not start \(command.app.executableName): \(launchError)")
        }
        let detail = lastLine(of: result.output).map { ": \($0)" } ?? "."
        if result.timedOut {
            let minutes = Int(command.timeout.components.seconds / 60)
            let limit = minutes >= 1 ? (minutes == 1 ? "1 minute" : "\(minutes) minutes") : "\(command.timeout.components.seconds) seconds"
            return .failed("\(command.displayText) did not finish within \(limit) and was stopped\(detail)")
        }
        guard let code = result.exitCode else { return .failed("\(command.displayText) stopped\(detail)") }
        if code == 0 { return .succeeded }
        return .failed("\(command.displayText) failed (exit code \(code))\(detail)")
    }

    /// Terminal output without colour codes and with the carriage returns of progress lines as line breaks.
    static func plainText(_ output: String) -> String {
        var text = output
        // OSC sequences (titles, hyperlinks), then CSI sequences (colours, cursor moves), then any other escape pair.
        text = text.replacing(/\x{1B}\][^\x{07}\x{1B}]*(\x{07}|\x{1B}\\)?/, with: "")
        text = text.replacing(/\x{1B}\[[0-9;?<=>]*[ -\/]*[@-~]/, with: "")
        text = text.replacing(/\x{1B}[@-_]/, with: "")
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return text
    }

    /// The last line with words in it, shortened for a row.
    static func lastLine(of output: String) -> String? {
        let lines = plainText(output).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let line = lines.last(where: { !$0.isEmpty }) else { return nil }
        return line.count > 300 ? String(line.prefix(299)) + "…" : line
    }

    /// The first `https` address in `text`, without punctuation that ends a sentence.
    static func firstWebAddress(in text: String) -> URL? {
        guard let match = plainText(text).firstMatch(of: /https:\/\/[^\s"'<>`]+/) else { return nil }
        var address = String(match.output)
        while let last = address.last, ".,;:)]}".contains(last) { address.removeLast() }
        guard let url = URL(string: address), url.scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }
}

/// Collects a command's output and reports the first web address in a finished line, once.
final class SignInPageFinder: Sendable {
    private struct State {
        var pending = ""
        var found = false
    }
    private let state = Mutex(State())
    private let onFound: @Sendable (URL) -> Void

    init(onFound: @escaping @Sendable (URL) -> Void) {
        self.onFound = onFound
    }

    func append(_ chunk: String) {
        let url: URL? = state.withLock { state in
            guard !state.found else { return nil }
            state.pending += chunk
            // Only whole lines: an address can arrive in pieces.
            guard let end = state.pending.lastIndex(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) else {
                if state.pending.count > 65_536 { state.pending = String(state.pending.suffix(8_192)) }
                return nil
            }
            let complete = String(state.pending[...end])
            state.pending = String(state.pending[state.pending.index(after: end)...])
            guard let url = OfficialAppAuth.firstWebAddress(in: complete) else { return nil }
            state.found = true
            return url
        }
        if let url { onFound(url) }
    }
}

#if os(macOS)
import Darwin

/// Runs a command on a terminal of its own (`PseudoTerminal`), as if typed in Terminal: sign-in commands that ask
/// for a terminal get one, and stopping the run hangs the terminal up. Nothing is typed into it.
public struct OfficialAppTerminalRunner: OfficialAppCommandRunning {
    public init() {}

    public func run(_ request: OfficialAppCommandRequest, onOutput: @escaping @Sendable (String) -> Void) async -> OfficialAppCommandResult {
        let output = OfficialAppOutputTail()
        let exited = OfficialAppExit()
        var environment = request.environment
        if environment["TERM"] == nil { environment["TERM"] = "xterm-256color" }
        let terminal: PseudoTerminal
        do {
            // Wide, so a long sign-in address is printed on one line.
            terminal = try PseudoTerminal(
                configuration: .init(executable: request.executable.path, arguments: [request.executable.path] + request.arguments,
                                     environment: environment, directory: NSTemporaryDirectory(), columns: 1000, rows: 50),
                onOutput: { bytes in
                    output.append(bytes)
                    onOutput(String(decoding: bytes, as: UTF8.self))
                },
                onExit: { status in exited.fire(status) })
        } catch {
            return OfficialAppCommandResult(launchError: error.localizedDescription)
        }
        let status: Int32? = await withTaskCancellationHandler {
            await exited.wait(timeout: request.timeout)
        } onCancel: {
            terminal.terminate(grace: 1)
        }
        // A cancelled run was hung up by the cancellation handler already.
        if status == nil, !Task.isCancelled { terminal.terminate(grace: 1) }
        // Let the reader take what is left on the terminal.
        try? await Task.sleep(for: .milliseconds(150))
        let text = output.text
        if Task.isCancelled { return OfficialAppCommandResult(output: text, cancelled: true) }
        guard let status else { return OfficialAppCommandResult(output: text, timedOut: true) }
        return OfficialAppCommandResult(exitCode: PseudoTerminal.exitCode(fromStatus: status), output: text)
    }
}

/// The last 64 KB a command printed.
final class OfficialAppOutputTail: Sendable {
    private let bytes = Mutex<[UInt8]>([])

    func append(_ chunk: [UInt8]) {
        bytes.withLock { bytes in
            bytes.append(contentsOf: chunk)
            if bytes.count > 65_536 { bytes.removeFirst(bytes.count - 65_536) }
        }
    }

    var text: String { String(decoding: bytes.withLock { $0 }, as: UTF8.self) }
}

/// The exit status of a command, waited for with a time limit; also ends the wait when the task is cancelled.
final class OfficialAppExit: Sendable {
    private struct State {
        var status: Int32?
        var waiters: [UUID: CheckedContinuation<Int32?, Never>] = [:]
        /// Waits whose time ran out (or whose task was cancelled) before they started waiting.
        var ended: Set<UUID> = []
    }
    private let state = Mutex(State())

    func fire(_ status: Int32) {
        let waiters = state.withLock { state -> [CheckedContinuation<Int32?, Never>] in
            state.status = status
            defer { state.waiters.removeAll() }
            return Array(state.waiters.values)
        }
        for waiter in waiters { waiter.resume(returning: status) }
    }

    /// The status, or nil when `timeout` passed or the task was cancelled first.
    func wait(timeout: Duration) async -> Int32? {
        let id = UUID()
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.end(id)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let done: Int32?? = state.withLock { state in
                    if let status = state.status { return .some(status) }
                    if state.ended.remove(id) != nil || Task.isCancelled { return .some(nil) }
                    state.waiters[id] = continuation
                    return nil
                }
                if let done { continuation.resume(returning: done) }
            }
        } onCancel: {
            end(id)
        }
    }

    private func end(_ id: UUID) {
        let waiter = state.withLock { state in
            guard let waiter = state.waiters.removeValue(forKey: id) else {
                if state.status == nil { state.ended.insert(id) }
                return nil as CheckedContinuation<Int32?, Never>?
            }
            return waiter
        }
        waiter?.resume(returning: nil)
    }
}

extension ClaudeCodeEngine {
    /// Where `claude` is and the environment its agents run with (subscription billing, no API key), for its own
    /// sign-in commands. Nil when it is not installed.
    public func officialAppLaunch() async -> OfficialAppLaunch? { await core.officialAppLaunch() }
}

extension ClaudeEngineCore {
    func officialAppLaunch() -> OfficialAppLaunch? {
        guard let executable = executableURL() else { return nil }
        return OfficialAppLaunch(executable: executable,
                                 environment: ClaudeCLI.environment(base: configuration.baseEnvironment, billing: .subscription, apiKey: nil))
    }
}

extension ACPEngine {
    /// Where the tool is and the environment its agents run with, for its own sign-in command. Nil when it is not
    /// installed.
    public func officialAppLaunch() async -> OfficialAppLaunch? { await core.officialAppLaunch() }

    /// After a sign-in: stops the agent's processes when no turn is running, so the next request starts it again
    /// with the account it has now, and checks the sign-in and models afresh. Returns false, changing nothing, while
    /// a turn runs.
    public func restartAfterSignIn() async -> Bool { await core.restartIfIdle() }
}

extension ACPEngineCore {
    func officialAppLaunch() -> OfficialAppLaunch? {
        guard let executable = executableURL() else { return nil }
        return OfficialAppLaunch(executable: executable,
                                 environment: ACPEnvironment.environment(base: configuration.baseEnvironment, definition: definition))
    }
}

extension OfficialAppLaunch {
    /// `agy` found on disk when the Gemini engine is not running in this window, with the environment that engine
    /// would give it.
    public static func antigravity(executablePath: String,
                                   baseEnvironment: [String: String] = ProcessInfo.processInfo.environment) -> OfficialAppLaunch {
        OfficialAppLaunch(executable: URL(fileURLWithPath: executablePath),
                          environment: ACPEnvironment.environment(base: baseEnvironment, definition: ACPAgentRegistry.antigravity))
    }
}
#endif
