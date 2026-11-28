import AppKit
import EnsembleKit
import Observation

/// A short status line under an account row.
struct AccountNote: Equatable {
    var text: String
    var isError: Bool
}

/// A browser sign-in in progress.
struct SignInFlow: Equatable {
    enum Phase: Equatable {
        case waiting
        case finishing
        case failed(String)
        case expired
    }

    var attempt: OAuthAttempt
    var phase: Phase
}

/// An official app's own sign-in or sign-out command (`OfficialAppAuthCommand`): what runs now, and how the last
/// one ended.
struct OfficialAppRun: Equatable {
    var running: OfficialAppAuthAction?
    /// The page a running sign-in printed, for when the browser did not open.
    var signInPage: URL?
    var note: AccountNote?
}

/// Whether Google's Antigravity command line tool (`agy`) is installed, and which version.
struct AntigravityInstall: Equatable, Sendable {
    var path: String?
    var version: String?
    var installed: Bool { path != nil }

    /// Looks for `agy` in Homebrew's folders, `~/.local/bin` and PATH, and asks it for its version.
    static func detect() async -> AntigravityInstall {
        await Task.detached(priority: .utility) {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let pathEntries = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            let candidates = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin"] + pathEntries
            guard let path = candidates.lazy.map({ "\($0)/agy" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                return AntigravityInstall()
            }
            return AntigravityInstall(path: path, version: Self.version(of: path))
        }.value
    }

    private static func version(of path: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline { usleep(50_000) }
        if process.isRunning {
            process.terminate()
            return nil
        }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(40))
    }
}

/// Sign-ins and keys for every engine: the Claude engine's own sign-in state, Antigravity, and OpenCode's
/// integrations (browser sign-ins, cloud accounts, coding plans, API keys).
///
/// Keys typed here go straight to the engine and are cleared from the field; nothing here reads, keeps or logs a
/// stored secret.
@MainActor
@Observable
final class AccountsModel {
    let store: SessionStore?
    /// Looked up on every use: when OpenCode comes back on a new address or password, the app swaps a new client into
    /// the router, and the old one only reaches the service that is gone.
    var openCode: OpenCodeClient? {
        guard let store else { return nil }
        return (store.engine as? EngineRouter)?.engine(OpenCodeClient.self) ?? store.engine as? OpenCodeClient
    }
    let claude: ClaudeCodeEngine?
    /// The Gemini engine, when this run of Ensemble registered it (it does at launch, if `agy` is installed).
    let gemini: ACPEngine?

    private(set) var integrations: [OpenCodeIntegration] = []
    private(set) var claudeState: ClaudeAuthState?
    private(set) var claudeLimits: ClaudePlanLimits?
    private(set) var antigravity: AntigravityInstall?
    /// The Gemini engine's own sign-in check.
    private(set) var geminiAuth: ACPAuthState?
    private(set) var loading = false
    private(set) var loadError: String?
    private(set) var flows: [String: SignInFlow] = [:]
    /// Notes and busy marks per row (`slot`): a provider with a browser sign-in and a key has a row for each, and what
    /// one row does is not the other's.
    private(set) var notes: [String: AccountNote] = [:]
    private(set) var busy: Set<String> = []
    /// The official apps' sign-in commands. Snapshots set it to show one running or failed.
    var officialRuns: [OfficialApp: OfficialAppRun] = [:]

    @ObservationIgnored private var pollTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var officialTasks: [OfficialApp: Task<Void, Never>] = [:]
    /// Runs `claude` and `agy` on a terminal of their own; never touches their sign-in files.
    @ObservationIgnored private let officialAuth = OfficialAppAuth(runner: OfficialAppTerminalRunner())

    init(store: SessionStore) {
        self.store = store
        if let router = store.engine as? EngineRouter {
            claude = router.engine(ClaudeCodeEngine.self)
            gemini = router.registration(id: ACPAgentRegistry.antigravity.id)?.engine as? ACPEngine
        } else {
            claude = store.engine as? ClaudeCodeEngine
            gemini = nil
        }
    }

    /// Fixed data for snapshots and previews.
    init(integrations: [OpenCodeIntegration], claudeState: ClaudeAuthState?, claudeLimits: ClaudePlanLimits?,
         antigravity: AntigravityInstall?) {
        store = nil
        claude = nil
        gemini = nil
        self.integrations = integrations
        self.claudeState = claudeState
        self.claudeLimits = claudeLimits
        self.antigravity = antigravity
    }

    var hasEngine: Bool { openCode != nil || claude != nil }

    /// Snapshots and previews set what the Google AI row shows.
    var geminiOverride: AntigravityAccountState?

    /// What is true about Gemini agents now: `agy` on disk, the engine registered at launch, the engine's own sign-in
    /// check, and the Gemini models the store lists. Nil until the first check has looked for `agy`.
    var geminiState: AntigravityAccountState? {
        if let geminiOverride { return geminiOverride }
        guard let antigravity else { return nil }
        let models = store?.models.filter { $0.ref.providerID == ACPAgentRegistry.antigravity.id }.count ?? 0
        return AntigravityAccountState(installed: antigravity.installed, engineRunning: gemini != nil,
                                       signedIn: geminiAuth?.signedIn, problem: geminiAuth?.problem, modelCount: models)
    }
    var hasClaudeEngine: Bool { claude != nil || claudeState != nil }

    /// Where a row's note and busy mark are kept: the provider and the kind of method the row shows.
    static func slot(_ integrationID: String, _ method: OpenCodeIntegration.Method.Kind) -> String {
        "\(integrationID)|\(method.rawValue)"
    }

    func note(_ integrationID: String, _ method: OpenCodeIntegration.Method.Kind) -> AccountNote? {
        notes[Self.slot(integrationID, method)]
    }

    func isBusy(_ integrationID: String, _ method: OpenCodeIntegration.Method.Kind) -> Bool {
        busy.contains(Self.slot(integrationID, method))
    }

    // MARK: Lists

    /// Providers with a browser sign-in, the big subscriptions first.
    var browserSignIns: [OpenCodeIntegration] {
        let order = ["openai", "xai", "github-copilot", "gitlab", "poe", "opencode"]
        return integrations.filter { !$0.oauthMethods.isEmpty }.sorted { a, b in
            let ia = order.firstIndex(of: a.id) ?? Int.max
            let ib = order.firstIndex(of: b.id) ?? Int.max
            if ia != ib { return ia < ib }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// AWS Bedrock, Google Vertex, the Claude Agent login.
    var cloudAccounts: [OpenCodeIntegration] {
        integrations.filter { !$0.externalMethods.isEmpty }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var codingPlans: [OpenCodeIntegration] {
        integrations.filter { $0.isCodingPlan && $0.keyMethod != nil }.sorted(by: Self.connectedThenName)
    }

    /// Every provider that takes an API key (coding plans are listed under subscriptions instead).
    func keyProviders(matching search: String) -> [OpenCodeIntegration] {
        let featured = ["anthropic", "openai", "xai", "google", "openrouter"]
        let query = search.trimmingCharacters(in: .whitespaces)
        return integrations.filter { integration in
            guard integration.keyMethod != nil, !integration.isCodingPlan else { return false }
            guard !query.isEmpty else { return true }
            return integration.name.localizedCaseInsensitiveContains(query) || integration.id.localizedCaseInsensitiveContains(query)
        }.sorted { a, b in
            if a.hasKey != b.hasKey { return a.hasKey }
            let fa = featured.firstIndex(of: a.id) ?? Int.max
            let fb = featured.firstIndex(of: b.id) ?? Int.max
            if fa != fb { return fa < fb }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    var connectedKeyCount: Int { integrations.filter { $0.keyMethod != nil && !$0.isCodingPlan && $0.hasKey }.count }

    private static func connectedThenName(_ a: OpenCodeIntegration, _ b: OpenCodeIntegration) -> Bool {
        if a.hasKey != b.hasKey { return a.hasKey }
        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }

    // MARK: Loading

    func load(refresh: Bool = false) async {
        guard hasEngine, !loading else { return }
        loading = true
        defer { loading = false }
        async let claudeState = claude?.authState(refresh: refresh)
        async let claudeLimits = claude?.planLimits()
        async let antigravity = AntigravityInstall.detect()
        async let geminiAuth = gemini?.authState(refresh: refresh)
        if let openCode {
            do {
                integrations = try await openCode.integrations()
                loadError = nil
            } catch {
                loadError = "Could not load providers from OpenCode: \(error.localizedDescription)"
            }
        }
        self.claudeState = await claudeState
        self.claudeLimits = await claudeLimits
        self.antigravity = await antigravity
        self.geminiAuth = await geminiAuth
        if refresh { await store?.refreshProviders() }
    }

    private func reload(_ integrationID: String) async {
        guard let openCode else { return }
        if let fresh = try? await openCode.integration(integrationID), let index = integrations.firstIndex(where: { $0.id == integrationID }) {
            integrations[index] = fresh
        }
        await store?.refreshProviders()
    }

    private func run(_ id: String, _ method: OpenCodeIntegration.Method.Kind, success: String?, failure: String,
                     _ body: () async throws -> Void) async {
        let slot = Self.slot(id, method)
        busy.insert(slot)
        notes[slot] = nil
        defer { busy.remove(slot) }
        do {
            try await body()
            if let success { notes[slot] = AccountNote(text: success, isError: false) }
            await reload(id)
        } catch {
            notes[slot] = AccountNote(text: "\(failure): \(error.localizedDescription)", isError: true)
        }
    }

    // MARK: Keys

    /// True when a required field of the key's form is empty, which the row's note then names. Nothing is sent then,
    /// so the row keeps the typed key for the next try.
    func keyFieldMissing(_ integration: OpenCodeIntegration, values: [String: String]) -> Bool {
        let fields = integration.keyMethod?.fields ?? []
        guard let missing = OpenCodeIntegration.FormField.missing(in: fields, values: values).first else { return false }
        notes[Self.slot(integration.id, .key)] = AccountNote(text: "Fill in \(missing.title ?? missing.key).", isError: true)
        return true
    }

    func saveKey(_ integration: OpenCodeIntegration, key: String, values: [String: String]) async -> Bool {
        guard let openCode else { return false }
        guard !keyFieldMissing(integration, values: values) else { return false }
        let fields = integration.keyMethod?.fields ?? []
        let answer = OpenCodeIntegration.FormField.answer(for: fields, values: values)
        var saved = false
        await run(integration.id, .key, success: "Saved", failure: "Could not save the key") {
            try await openCode.connectKey(integrationID: integration.id, key: key, answer: answer)
            saved = true
        }
        return saved
    }

    /// Removes stored keys only; a browser sign-in for the same provider stays.
    func removeKey(_ integration: OpenCodeIntegration) async {
        guard let openCode else { return }
        await run(integration.id, .key, success: "Removed", failure: "Could not remove the key") {
            try await openCode.removeCredentials(integrationID: integration.id, method: .key)
        }
    }

    // MARK: Cloud accounts

    func connectExternal(_ integration: OpenCodeIntegration, method: OpenCodeIntegration.Method, values: [String: String]) async {
        guard let openCode, let methodID = method.methodID else { return }
        if let missing = OpenCodeIntegration.FormField.missing(in: method.fields, values: values).first {
            notes[Self.slot(integration.id, .external)] = AccountNote(text: "Fill in \(missing.title ?? missing.key).", isError: true)
            return
        }
        let answer = OpenCodeIntegration.FormField.answer(for: method.fields, values: values)
        await run(integration.id, .external, success: "Connected", failure: "Could not connect") {
            try await openCode.connectExternal(integrationID: integration.id, methodID: methodID, answer: answer)
        }
    }

    func disconnectExternal(_ integration: OpenCodeIntegration) async {
        guard let openCode else { return }
        await run(integration.id, .external, success: "Disconnected", failure: "Could not disconnect") {
            try await openCode.removeCredentials(integrationID: integration.id, method: .external)
        }
    }

    // MARK: Browser sign-in

    func startSignIn(_ integration: OpenCodeIntegration, method: OpenCodeIntegration.Method, values: [String: String]) async {
        guard let openCode, let methodID = method.methodID else { return }
        let slot = Self.slot(integration.id, .oauth)
        if let missing = OpenCodeIntegration.FormField.missing(in: method.fields, values: values).first {
            notes[slot] = AccountNote(text: "Fill in \(missing.title ?? missing.key).", isError: true)
            return
        }
        await cancelSignIn(integration.id)
        busy.insert(slot)
        notes[slot] = nil
        defer { busy.remove(slot) }
        do {
            let attempt = try await openCode.startOAuth(integrationID: integration.id, methodID: methodID,
                                                        answer: OpenCodeIntegration.FormField.answer(for: method.fields, values: values))
            flows[integration.id] = SignInFlow(attempt: attempt, phase: .waiting)
            openBrowser(attempt)
            if attempt.mode == .auto { poll(attempt) }
        } catch {
            notes[slot] = AccountNote(text: "Could not start the sign-in: \(error.localizedDescription)", isError: true)
        }
    }

    func openBrowser(_ attempt: OAuthAttempt) {
        guard let url = attempt.url, url.scheme == "https" || url.scheme == "http" else { return }
        NSWorkspace.shared.open(url)
    }

    /// Sends the code (or, for sign-ins that finish by themselves, the redirect address) from the browser.
    func finishSignIn(_ integrationID: String, code: String) async {
        guard let openCode, var flow = flows[integrationID] else { return }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        flow.phase = .finishing
        flows[integrationID] = flow
        do {
            try await openCode.completeOAuth(integrationID: integrationID, attemptID: flow.attempt.attemptID, code: trimmed)
            guard isCurrent(flow.attempt) else {
                // Cancelled while the engine checked the code: show what the engine has now, and leave a newer
                // sign-in alone.
                await reload(integrationID)
                return
            }
            if flow.attempt.mode == .code {
                await signInCompleted(integrationID)
            } else {
                flows[integrationID]?.phase = .waiting
                poll(flow.attempt)
            }
        } catch {
            guard isCurrent(flow.attempt) else { return }
            flows[integrationID]?.phase = .failed("The code was not accepted: \(error.localizedDescription)")
        }
    }

    /// Whether `attempt` is still the sign-in on show for its provider (Cancel, or Cancel and a new sign-in, ends it).
    private func isCurrent(_ attempt: OAuthAttempt) -> Bool {
        flows[attempt.integrationID]?.attempt.attemptID == attempt.attemptID
    }

    func cancelSignIn(_ integrationID: String) async {
        pollTasks.removeValue(forKey: integrationID)?.cancel()
        guard let flow = flows.removeValue(forKey: integrationID) else { return }
        if case .waiting = flow.phase {
            try? await openCode?.cancelOAuth(integrationID: integrationID, attemptID: flow.attempt.attemptID)
        }
    }

    /// Removes the browser sign-in only; a stored key for the same provider stays.
    func signOut(_ integration: OpenCodeIntegration) async {
        guard let openCode else { return }
        await run(integration.id, .oauth, success: "Signed out", failure: "Could not sign out") {
            try await openCode.removeCredentials(integrationID: integration.id, method: .oauth)
        }
    }

    private func poll(_ attempt: OAuthAttempt) {
        let integrationID = attempt.integrationID
        pollTasks[integrationID]?.cancel()
        pollTasks[integrationID] = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, let openCode = self.openCode,
                      self.flows[integrationID]?.attempt.attemptID == attempt.attemptID else { return }
                if let expires = attempt.expires, Date() > expires.addingTimeInterval(5) {
                    self.flows[integrationID]?.phase = .expired
                    return
                }
                do {
                    switch try await openCode.oauthStatus(integrationID: integrationID, attemptID: attempt.attemptID) {
                    case .pending:
                        continue
                    case .complete:
                        await self.signInCompleted(integrationID)
                        return
                    case .failed(let message):
                        self.flows[integrationID]?.phase = .failed(message)
                        return
                    case .expired:
                        self.flows[integrationID]?.phase = .expired
                        return
                    }
                } catch let error as OpenCodeError where error.status == 404 {
                    self.flows[integrationID]?.phase = .failed("The engine no longer has this sign-in. Start again.")
                    return
                } catch {
                    continue
                }
            }
        }
    }

    private func signInCompleted(_ integrationID: String) async {
        pollTasks.removeValue(forKey: integrationID)?.cancel()
        flows[integrationID] = nil
        notes[Self.slot(integrationID, .oauth)] = AccountNote(text: "Signed in", isError: false)
        // The poll task that saw the sign-in finish calls this and was just cancelled, and a cancelled task's requests
        // fail at once: the reload runs in a task of its own.
        await Task { await reload(integrationID) }.value
    }

    func stopAll() {
        for task in pollTasks.values { task.cancel() }
        pollTasks.removeAll()
        // A sign-in left waiting for the browser is stopped with the page; a sign-out is quick and finishes.
        for (app, task) in officialTasks where officialRuns[app]?.running == .signIn { task.cancel() }
    }

    // MARK: Official apps

    func officialRun(_ app: OfficialApp) -> OfficialAppRun { officialRuns[app] ?? OfficialAppRun() }

    /// Runs the app's own command for `action` (`claude auth logout`, `claude auth login --claudeai`,
    /// `agy acp --login`), then checks the app's sign-in again. Does nothing while one of its commands runs, or when
    /// the app offers no command for `action` (agy has no sign-out).
    func runOfficial(_ app: OfficialApp, _ action: OfficialAppAuthAction) {
        guard officialRuns[app]?.running == nil, let command = OfficialAppAuthCommand.command(app, action) else { return }
        officialRuns[app] = OfficialAppRun(running: action)
        officialTasks[app] = Task { [weak self] in await self?.perform(command) }
    }

    /// Stops a running sign-in (the command is hung up, as closing its Terminal window would).
    func cancelOfficial(_ app: OfficialApp) {
        officialTasks[app]?.cancel()
    }

    func openSignInPage(_ url: URL) {
        guard url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }

    private func perform(_ command: OfficialAppAuthCommand) async {
        let app = command.app
        defer { officialTasks[app] = nil }
        guard let launch = await officialLaunch(app) else {
            officialRuns[app] = OfficialAppRun(note: AccountNote(text: "\(app.executableName) was not found. Press Check again.", isError: true))
            return
        }
        let outcome = await officialAuth.perform(command, launch: launch) { url in
            Task { @MainActor [weak self] in
                guard let self, self.officialRuns[app]?.running == command.action else { return }
                self.officialRuns[app]?.signInPage = url
            }
        }
        let note: AccountNote?
        switch outcome {
        case .succeeded:
            note = await refreshOfficial(app, after: command.action)
        case .cancelled:
            note = AccountNote(text: "Sign-in cancelled", isError: false)
            _ = await refreshOfficial(app, after: nil)
        case .failed(let message):
            note = AccountNote(text: message, isError: true)
            _ = await refreshOfficial(app, after: nil)
        }
        officialRuns[app] = OfficialAppRun(note: note)
    }

    /// Where the app is and the environment its agents get, so the command signs in or out their account.
    private func officialLaunch(_ app: OfficialApp) async -> OfficialAppLaunch? {
        switch app {
        case .claude:
            return await claude?.officialAppLaunch()
        case .antigravity:
            if let launch = await gemini?.officialAppLaunch() { return launch }
            return antigravity?.path.map { OfficialAppLaunch.antigravity(executablePath: $0) }
        }
    }

    /// Checks the app's sign-in again after its command ran. Returns the note for a command that worked
    /// (`succeeded`), or nil.
    private func refreshOfficial(_ app: OfficialApp, after succeeded: OfficialAppAuthAction?) async -> AccountNote? {
        switch app {
        case .claude:
            claudeState = await claude?.authState(refresh: true)
            claudeLimits = await claude?.planLimits()
            await store?.refreshProviders()
            return succeeded.map { AccountNote(text: $0 == .signOut ? "Signed out" : "Signed in", isError: false) }
        case .antigravity:
            // agy reads its sign-in when it starts, so it is restarted unless a Gemini reply is running.
            var restarted: Bool?
            if succeeded == .signIn { restarted = await gemini?.restartAfterSignIn() }
            antigravity = await AntigravityInstall.detect()
            geminiAuth = await gemini?.authState(refresh: true)
            await store?.refreshProviders()
            guard succeeded != nil else { return nil }
            return AccountNote(text: restarted == false ? "Signed in. agy was not restarted because a Gemini reply is running."
                                                        : "Signed in", isError: false)
        }
    }
}
