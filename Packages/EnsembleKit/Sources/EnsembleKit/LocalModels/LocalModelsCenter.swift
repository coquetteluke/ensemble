import Foundation
import Observation

/// The local runtimes Ensemble looks at and their models, as the runtimes themselves describe them. The engine's list
/// says which models a session can use; this says whether the program behind a model answers, how big the model is,
/// whether it is loaded and what context it runs with. `entries` and `problem` join the two by `ModelRef`.
///
/// It looks at three kinds of server: Ollama and LM Studio on their default addresses, always; other runtimes on
/// their default addresses (llama.cpp, Jan, KoboldCpp and others), shown only while one answers in its own shape; and
/// servers the user added. It looks only when asked (`refresh`): there is no timer.
///
/// It writes only when the user asks, each time through one call: `addServer`, `addToEngine`, `updateEngineEntry`
/// and `removeServer` change Ensemble's own entries in OpenCode's config file and the list of added servers;
/// `testToolCalling` sends one request that loads a model; `makeLongerContextCopy` asks Ollama for a copy of a model.
@Observable @MainActor
public final class LocalModelsCenter {
    public struct Timing: Sendable {
        /// `refresh()` asks the runtimes again only after this many seconds, unless forced.
        public var refreshFloor: TimeInterval = 30
        /// After starting a runtime it is asked once a second for this long.
        public var startWaitSeconds: Int = 20
        /// A runtime that was running and then gives no answer in time is still shown as running for this many checks
        /// in a row. On a busy Mac a running server can be that slow; a refused connection is never forgiven.
        public var slowAnswersForgiven: Int = 1
        /// While the engine's list and a runtime's list stay different in the same way, the engine's list is reloaded
        /// at most this often, in seconds.
        public var engineReloadFloor: TimeInterval = 30
        /// The default addresses of other runtimes are looked at again at most this often, in seconds, unless a check
        /// asks for it (`refresh(force:lookForOthers:)`). A runtime found there is then asked at every check.
        public var lookForOthersFloor: TimeInterval = 30
        /// After OpenCode's config file was changed, the engine's list is reloaded once after this many seconds, in
        /// case its `config.updated` event is missed.
        public var engineReloadAfterConfigChange: Int = 2

        public init() {}
    }

    /// The servers always shown, in order: Ollama and LM Studio, then the servers the user added.
    public private(set) var servers: [LocalServer]
    /// What each server last answered: the servers always shown, with any other runtime found on its default address
    /// after Ollama and LM Studio. Empty until the first `refresh`.
    public private(set) var statuses: [LocalServerStatus] = []
    /// True while the runtimes are being asked.
    public private(set) var isChecking = false
    /// When every server last gave a clear answer.
    public private(set) var lastChecked: Date?
    /// Servers being started right now.
    public private(set) var starting: Set<String> = []
    /// Why the last start of a server did not work, as a sentence.
    public private(set) var startProblems: [String: String] = [:]
    /// What the page says after an action, by server id, by model (`ModelBilling.key`), or `LocalModelsCenter.addKey`
    /// for the form that adds a server.
    public private(set) var notices: [String: LocalNotice] = [:]
    /// Actions that run right now, by the same keys as `notices`.
    public private(set) var working: Set<String> = []
    /// Ensemble's entries in OpenCode's config file and their model ids, as last read. Nil when this center writes no
    /// config or the file cannot be read without loss (the engine's list stands in for it then).
    public private(set) var configEntries: [String: Set<String>]?

    /// The key of the form that adds a server, in `notices` and `working`.
    nonisolated public static let addKey = "add-server"
    /// The context of the copy `makeLongerContextCopy` asks Ollama for.
    nonisolated public static let copyContext = 32768

    /// The engine's model list, to notice when it and a runtime disagree. Set by `SessionStore.watchLocalModels`.
    @ObservationIgnored public var engineModels: @MainActor () -> [ModelInfo] = { [] }
    /// Reloads the engine's model list. Called after a check that found the two lists different.
    @ObservationIgnored public var reloadEngineModels: @MainActor () async -> Void = {}
    /// Called after a check or a start changed `statuses`.
    @ObservationIgnored public var onChange: @MainActor () -> Void = {}

    @ObservationIgnored public var timing: Timing
    /// The servers the user added and what tool calling tests found.
    @ObservationIgnored public let serverStore: LocalServerStore
    /// Ensemble's entries in OpenCode's config file. Nil for a center that never writes it (previews, snapshots).
    @ObservationIgnored public let providerConfig: OpenCodeProviderConfig?
    @ObservationIgnored private var baseServers: [LocalServer]
    @ObservationIgnored private let lookForGroups: [[LocalServer]]
    @ObservationIgnored private let probe: any LocalRuntimeProbing
    @ObservationIgnored private let launcher: any LocalRuntimeLauncher
    @ObservationIgnored private let requests: any LocalModelRequesting
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Whether the check `refreshTask` runs looks at other runtimes' default addresses.
    @ObservationIgnored private var refreshLooksForOthers = false
    @ObservationIgnored private var slowAnswers: [String: Int] = [:]
    @ObservationIgnored private var lastEngineReload: (date: Date, difference: Set<String>)?
    @ObservationIgnored private var lastLookForOthers: Date?
    /// Other runtimes found on their default addresses, asked at every check while they answer.
    @ObservationIgnored private var found: [LocalServer] = []
    /// How many answers `record` took for each server, so a check that asked before one of them keeps the newer answer.
    @ObservationIgnored private var recorded: [String: Int] = [:]

    /// - Parameters:
    ///   - servers: the servers always shown before the added ones.
    ///   - lookFor: other runtimes' default addresses, one group per address (`LocalServer.detectionGroups`). Empty
    ///     looks for none.
    ///   - serverStore: where added servers and tool tests are kept. The default keeps them in memory.
    ///   - providerConfig: OpenCode's config file, at a path the caller chooses. Nil never writes one.
    ///   - now, sleep: the clock. Tests pass their own, so no test waits for real time.
    public init(servers: [LocalServer] = LocalServer.defaults, lookFor: [[LocalServer]] = [], probe: any LocalRuntimeProbing,
                launcher: any LocalRuntimeLauncher, requests: any LocalModelRequesting = LocalModelRequests(),
                serverStore: LocalServerStore = LocalServerStore(), providerConfig: OpenCodeProviderConfig? = nil,
                timing: Timing = Timing(), now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.baseServers = servers
        self.servers = servers + serverStore.localServers.filter { added in !servers.contains { $0.id == added.id } }
        self.lookForGroups = lookFor
        self.probe = probe
        self.launcher = launcher
        self.requests = requests
        self.serverStore = serverStore
        self.providerConfig = providerConfig
        self.timing = timing
        self.now = now
        self.sleep = sleep
    }

    #if os(macOS)
    /// The center the Mac app uses: Ollama and LM Studio on their default addresses, other runtimes on theirs, the
    /// servers the user added, the real network, real starts, and OpenCode's own global config file. Nil in a preview
    /// and outside the app's bundle (test runners), so those never look at this Mac's runtimes or write its files.
    public static func forThisMac(isPreview: Bool, bundle: Bundle = .main) -> LocalModelsCenter? {
        guard !isPreview, bundle.bundleURL.pathExtension == "app" else { return nil }
        return LocalModelsCenter(lookFor: LocalServer.detectionGroups, probe: LocalRuntimeProbe.forThisMac(),
                                 launcher: SystemLocalRuntimeLauncher(), requests: LocalModelRequests(),
                                 serverStore: LocalServerStore(fileURL: LocalServerStore.defaultURL(isPreview: isPreview, bundle: bundle)),
                                 providerConfig: OpenCodeProviderConfig(fileURL: OpenCodeProviderConfig.globalFile()))
    }
    #endif

    /// A center that shows `statuses` and touches nothing: looking again finds the same, starting starts nothing, and
    /// the buttons that would write or send something say that this copy does not. For previews and snapshots.
    public static func fixed(_ statuses: [LocalServerStatus], notices: [String: LocalNotice] = [:],
                             configEntries: [String: Set<String>]? = nil, toolTests: [SavedToolTest] = [],
                             working: Set<String> = []) -> LocalModelsCenter {
        let runtimes = FixedLocalRuntimes(statuses)
        let store = LocalServerStore()
        for test in toolTests { store.setToolTest(test) }
        let center = LocalModelsCenter(servers: statuses.map(\.server), probe: runtimes, launcher: runtimes, requests: runtimes,
                                       serverStore: store)
        center.statuses = statuses
        center.lastChecked = Date()
        center.notices = notices
        center.configEntries = configEntries
        center.working = working
        return center
    }

    // MARK: Reading

    public func status(for serverID: String) -> LocalServerStatus? {
        statuses.first { $0.id == serverID }
    }

    /// What the runtime says about the model `ref` names (the variant is ignored), when it is running and has it.
    public func model(for ref: ModelRef?) -> LocalModel? {
        guard let ref else { return nil }
        return status(for: ref.providerID)?.models.first { $0.modelID == ref.id }
    }

    /// The path of OpenCode's config file as a person reads it (`~/.config/opencode/opencode.json`), or nil when this
    /// center never writes it.
    public var configFilePath: String? {
        providerConfig.map { OpenCodeProviderConfig.shownPath($0.fileURL) }
    }

    /// Why a session cannot use the engine's model `ref` right now, or nil when it can. Nil too for a model that is
    /// not on a server this center looks at, and before the first check: nothing is known against it.
    ///
    /// `engine` is the engine's own entry for the model, when the caller has it; it adds what the engine says about
    /// tool calling.
    public func problem(for ref: ModelRef?, engine: ModelInfo? = nil) -> LocalModelProblem? {
        guard let ref, let status = status(for: ref.providerID) else { return nil }
        let runtime = status.models.first { $0.modelID == ref.id }
        return Self.problem(status: status, runtime: runtime, engine: engine, engineListKnown: false)
    }

    /// Every model of one server, from both sides: the runtime's models in its order, then models the engine still
    /// lists under that provider and the runtime does not have. Empty before the first check.
    public func entries(forServer serverID: String, engineModels: [ModelInfo]) -> [LocalModelEntry] {
        guard let status = status(for: serverID) else { return [] }
        let listed = engineModels.filter { $0.ref.providerID == serverID }
        let registration = registration(of: status, engineModels: listed)
        var engineByID: [String: ModelInfo] = [:]
        for model in listed where engineByID[model.ref.id] == nil { engineByID[model.ref.id] = model }
        var entries: [LocalModelEntry] = []
        var seen = Set<String>()
        for model in status.models where seen.insert(model.modelID).inserted {
            let engine = engineByID[model.modelID]
            entries.append(LocalModelEntry(
                ref: model.ref, runtime: model, engine: engine,
                problem: Self.problem(status: status, runtime: model, engine: engine, engineListKnown: true, registration: registration)))
        }
        for model in listed where seen.insert(model.ref.id).inserted {
            entries.append(LocalModelEntry(
                ref: ModelRef(providerID: serverID, id: model.ref.id), runtime: nil, engine: model,
                problem: Self.problem(status: status, runtime: nil, engine: model, engineListKnown: true, registration: registration)))
        }
        return entries
    }

    /// How the engine knows a server.
    enum Registration: Equatable {
        /// The engine finds it by itself (Ollama, LM Studio, vLLM at their own addresses), or it is not Ensemble's to add.
        case notNeeded
        /// It needs an entry in OpenCode's config, and has none.
        case missing
        /// Its entry in OpenCode's config lists these model ids.
        case listed(Set<String>)
    }

    /// How the engine knows the server of `status`: from OpenCode's config file when it was read, else from the
    /// engine's own list (`listed`, the engine's models under that provider), which only has a provider from the config.
    func registration(of status: LocalServerStatus, engineModels listed: [ModelInfo]) -> Registration {
        guard LocalRuntime.isRegisteredByEnsemble(providerID: status.id) else { return .notNeeded }
        if let configEntries { return configEntries[status.id].map(Registration.listed) ?? .missing }
        let ids = Set(listed.map(\.ref.id))
        return ids.isEmpty ? .missing : .listed(ids)
    }

    /// The rule behind `problem` and `entries`. The first reason that applies is the one shown.
    static func problem(status: LocalServerStatus, runtime: LocalModel?, engine: ModelInfo?, engineListKnown: Bool,
                        registration: Registration = .notNeeded) -> LocalModelProblem? {
        guard status.isRunning else { return .runtimeNotRunning(runtime: status.server.name) }
        guard let runtime else { return .removedFromRuntime(runtime: status.server.name) }
        if !runtime.isChatModel { return .notAChatModel }
        if runtime.tools == .no || engine?.supportsTools == false { return .noToolCalling }
        if engineListKnown, engine == nil {
            switch registration {
            case .missing: return .serverNotAdded
            case .listed(let ids) where !ids.contains(runtime.modelID): return .notInConfig
            case .listed, .notNeeded: return .notListedByEngine
            }
        }
        return nil
    }

    // MARK: Looking

    /// Changes the servers always shown before the added ones. What is known about a server that stays is kept.
    public func setServers(_ servers: [LocalServer]) {
        // Kept for when the added servers change, so those changes do not bring the old servers back.
        baseServers = servers
        let next = servers + serverStore.localServers.filter { added in !servers.contains { $0.id == added.id } }
        guard next != self.servers else { return }
        self.servers = next
        let kept = statuses.filter { status in next.contains { $0 == status.server } || found.contains(status.server) }
        if kept != statuses {
            statuses = kept
            onChange()
        }
        lastChecked = nil
    }

    /// Looks at Ollama and LM Studio where the engine reaches them. `baseURLs` is the engine's base address for each
    /// provider id (`http://192.168.1.50:11434/v1`; OpenCode's config can move it with `settings.baseURL`). A runtime
    /// the engine reaches at another local address is looked at there. One it reaches at a public address is not looked
    /// at, so nothing is said against its models. A provider not in `baseURLs` stays at its default address.
    public func followEngineAddresses(_ baseURLs: [String: String]) {
        let servers = LocalRuntime.known.compactMap { runtime -> LocalServer? in
            guard let text = baseURLs[runtime.id], let root = LocalAddress.root(fromTyped: text),
                  !LocalServer.sameAddress(root, runtime.defaultAddress) else { return LocalServer(runtime) }
            return LocalAddress.isLocal(root) ? LocalServer(runtime, root: root) : nil
        }
        setServers(servers)
    }

    /// The servers always shown, after the added servers changed.
    private func takeAddedServers() {
        let added = serverStore.localServers.filter { added in !baseServers.contains { $0.id == added.id } }
        servers = baseServers + added
        // A runtime found on its default address that is now an added server is asked as that.
        found.removeAll { detected in servers.contains { $0.id == detected.id || LocalServer.sameAddress($0.root, detected.root) } }
    }

    /// Asks every server for its models. Without `force` it does nothing when the last check is less than
    /// `timing.refreshFloor` seconds old. Other runtimes' default addresses are looked at when `lookForOthers` is true,
    /// or when they were last looked at `timing.lookForOthersFloor` seconds ago or more. Calls made while a check runs
    /// wait for that check instead of starting another, unless they ask to look for other runtimes and that check does
    /// not ("Check again" pressed during one of the page's own checks): then another check follows.
    public func refresh(force: Bool = false, lookForOthers: Bool = false) async {
        while let running = refreshTask {
            let looked = refreshLooksForOthers
            await running.value
            if !lookForOthers || looked { return }
        }
        if !force, !lookForOthers, let last = lastChecked, now().timeIntervalSince(last) < timing.refreshFloor { return }
        let lookNow = lookForOthers || lastLookForOthers.map { now().timeIntervalSince($0) >= timing.lookForOthersFloor } ?? true
        let task = Task { await self.check(lookForOthers: lookNow) }
        refreshTask = task
        refreshLooksForOthers = lookNow
        await task.value
    }

    /// What one question of a check was about.
    private enum Asked: Sendable {
        case shown(LocalServer, LocalProbeAnswer)
        case found(LocalServer, LocalProbeAnswer)
        /// The first runtime of a group whose shape matched at that address, or nothing.
        case lookedFor(LocalServer?, LocalProbeAnswer?)
    }

    private func check(lookForOthers: Bool) async {
        isChecking = true
        let servers = self.servers
        let found = self.found
        let probe = self.probe
        let recordedBefore = recorded
        // Addresses a shown or found server already covers are not looked at again.
        let covered = servers.map(\.root) + found.map(\.root)
        let groups = lookForOthers ? lookForGroups.filter { group in
            guard let first = group.first else { return false }
            return !covered.contains { LocalServer.sameAddress($0, first.root) }
        } : []
        var shown: [String: LocalProbeAnswer] = [:]
        var foundAnswers: [(LocalServer, LocalProbeAnswer)] = []
        var discovered: [(LocalServer, LocalProbeAnswer)] = []
        await withTaskGroup(of: Asked.self) { group in
            for server in servers {
                group.addTask { .shown(server, await probe.answer(from: server)) }
            }
            for server in found {
                group.addTask { .found(server, await probe.answer(from: server)) }
            }
            for candidates in groups {
                group.addTask {
                    for server in candidates {
                        let answer = await probe.answer(from: server)
                        switch answer {
                        case .running: return .lookedFor(server, answer)
                        // Nothing there: no other runtime on this address can answer either.
                        case .refused, .timedOut, .addressNotAllowed, .blockedByTransportSecurity: return .lookedFor(nil, nil)
                        case .otherProgram, .needsKey: continue
                        }
                    }
                    return .lookedFor(nil, nil)
                }
            }
            for await asked in group {
                switch asked {
                case .shown(let server, let answer): shown[server.id] = answer
                case .found(let server, let answer): foundAnswers.append((server, answer))
                case .lookedFor(let server?, let answer?): discovered.append((server, answer))
                case .lookedFor: break
                }
            }
        }
        if lookForOthers { lastLookForOthers = now() }

        var clear = true
        var next: [LocalServerStatus] = []
        // The servers may have changed while they were asked: only those still looked at are kept.
        for server in servers where self.servers.contains(server) {
            // A start took an answer while this check waited: it is newer than the one this check got.
            if recorded[server.id] != recordedBefore[server.id], let current = status(for: server.id) {
                next.append(current)
                continue
            }
            let (status, forgiven) = status(of: server, answer: shown[server.id] ?? .timedOut)
            next.append(status)
            if forgiven { clear = false }
        }
        // Servers added while this check ran were not asked by it: they keep what they answered when they were added.
        for server in self.servers where !servers.contains(server) {
            if let current = status(for: server.id) { next.append(current) }
        }
        // Other runtimes are shown while they answer in their own shape, in the order they are looked for.
        var stillFound: [LocalServer] = []
        let lookOrder = lookForGroups.flatMap { $0 }.map(\.id)
        let others = (foundAnswers + discovered).sorted { (lookOrder.firstIndex(of: $0.0.id) ?? .max) < (lookOrder.firstIndex(of: $1.0.id) ?? .max) }
        var otherStatuses: [LocalServerStatus] = []
        for (server, answer) in others where !self.servers.contains(where: { $0.id == server.id || LocalServer.sameAddress($0.root, server.root) }) {
            let (status, forgiven) = status(of: server, answer: answer)
            guard status.isRunning else { continue }
            if forgiven { clear = false }
            stillFound.append(server)
            otherStatuses.append(status)
        }
        self.found = stillFound
        // After the runtimes Ensemble always shows, before the servers the user added.
        let knownCount = next.prefix { $0.server.origin == .known }.count
        next.insert(contentsOf: otherStatuses, at: knownCount)
        next = next.map(withToolTests)

        readConfigEntries()
        let changed = next != statuses
        if changed { statuses = next }
        // A forgiven slow answer is not a clear one: the next call asks again instead of waiting out the floor.
        lastChecked = clear ? now() : nil
        isChecking = false
        refreshTask = nil
        if changed { onChange() }
        await reloadEngineListIfDifferent()
    }

    /// The status an answer means, and whether a slow answer was forgiven.
    private func status(of server: LocalServer, answer: LocalProbeAnswer) -> (LocalServerStatus, forgiven: Bool) {
        switch answer {
        case .running(let version, let models, let defaultContext):
            slowAnswers[server.id] = 0
            return (LocalServerStatus(server: server, state: .running(version: version), models: models, defaultContext: defaultContext), false)
        case .timedOut:
            if let previous = status(for: server.id), previous.isRunning, previous.server == server,
               slowAnswers[server.id, default: 0] < timing.slowAnswersForgiven {
                slowAnswers[server.id, default: 0] += 1
                return (previous, true)
            }
            return (notAnswering(server), false)
        case .refused:
            slowAnswers[server.id] = 0
            return (notAnswering(server), false)
        case .otherProgram(let name):
            slowAnswers[server.id] = 0
            return (LocalServerStatus(server: server, state: .otherProgram(name)), false)
        case .addressNotAllowed:
            return (LocalServerStatus(server: server, state: .addressNotAllowed), false)
        case .needsKey:
            slowAnswers[server.id] = 0
            return (LocalServerStatus(server: server, state: .needsKey), false)
        case .blockedByTransportSecurity:
            return (LocalServerStatus(server: server, state: .blockedByTransportSecurity), false)
        }
    }

    private func notAnswering(_ server: LocalServer) -> LocalServerStatus {
        // Only on this Mac can "installed" be checked. A server elsewhere, or one the user added, is simply not running.
        let installed = !server.isOnThisMac || server.origin == .added || server.runtime.installPaths.contains(where: launcher.exists)
        return LocalServerStatus(server: server, state: installed ? .notRunning : .notInstalled)
    }

    /// `status` with what tool calling tests found, for models whose runtime does not say.
    private func withToolTests(_ status: LocalServerStatus) -> LocalServerStatus {
        guard status.isRunning, !serverStore.toolTests.isEmpty else { return status }
        var status = status
        status.models = status.models.map { model in
            guard model.tools == .unknown, let test = serverStore.toolTest(serverID: model.serverID, modelID: model.modelID) else { return model }
            var tested = model
            tested.tools = test.result
            return tested
        }
        return status
    }

    private func readConfigEntries() {
        configEntries = try? providerConfig?.ensembleEntries()
    }

    private func record(_ answer: LocalProbeAnswer, for server: LocalServer) {
        guard servers.contains(server) else { return }
        recorded[server.id, default: 0] += 1
        let (status, _) = status(of: server, answer: answer)
        var next = statuses
        if let index = next.firstIndex(where: { $0.id == server.id }) {
            next[index] = withToolTests(status)
        } else {
            // Keep the order of `servers`.
            let before = servers.prefix { $0.id != server.id }.map(\.id)
            let index = next.lastIndex { before.contains($0.id) }.map { $0 + 1 } ?? 0
            next.insert(withToolTests(status), at: index)
        }
        guard next != statuses else { return }
        statuses = next
        onChange()
    }

    /// Model ids the engine and a running runtime do not agree on, as `provider/id`. Entries that are not chat models
    /// are left out: the engine never lists those. A server the engine does not know yet is left out too: nothing it
    /// lists will change until the user adds it.
    private func engineDifference() -> Set<String> {
        let engine = engineModels()
        var difference = Set<String>()
        for status in statuses where status.isRunning {
            let listed = engine.filter { $0.ref.providerID == status.id }
            if registration(of: status, engineModels: listed) == .missing { continue }
            let has = Set(status.models.filter(\.isChatModel).map(\.modelID))
            for id in Set(listed.map(\.ref.id)).symmetricDifference(has) { difference.insert("\(status.id)/\(id)") }
        }
        return difference
    }

    /// The engine finds a started runtime and a new model by itself, within 30 seconds, and says so with an event the
    /// store follows. This covers the case where that event was missed: while the lists differ, the engine's is
    /// reloaded, at most once per `timing.engineReloadFloor` for the same difference.
    private func reloadEngineListIfDifferent() async {
        let difference = engineDifference()
        guard !difference.isEmpty else {
            lastEngineReload = nil
            return
        }
        if let last = lastEngineReload, last.difference == difference, now().timeIntervalSince(last.date) < timing.engineReloadFloor { return }
        lastEngineReload = (now(), difference)
        await reloadEngineModels()
    }

    // MARK: Starting

    /// How Ensemble would start the server: the first of its runtime's start methods whose file is on this Mac. Nil
    /// when the server is not on this Mac at its runtime's own address, or nothing to start it with is installed.
    public func startMethod(for serverID: String) -> LocalRuntime.Start? {
        guard let server = servers.first(where: { $0.id == serverID }), server.isOnThisMac,
              server.port == LocalServer(server.runtime).port else { return nil }
        return server.runtime.startMethods.first { launcher.exists($0.path) }
    }

    /// Starts a server that is installed and not running, then asks it once a second until it answers or
    /// `timing.startWaitSeconds` have passed. Returns true when it runs. On false, `startProblems` says why.
    @discardableResult
    public func start(_ serverID: String) async -> Bool {
        guard let server = servers.first(where: { $0.id == serverID }), !starting.contains(serverID) else { return false }
        starting.insert(serverID)
        startProblems[serverID] = nil
        defer { starting.remove(serverID) }

        // It may have been started since the last look, and its port may be taken by something else.
        var answer = await probe.answer(from: server)
        if case .running = answer {
            record(answer, for: server)
            return true
        }
        if case .otherProgram = answer {
            record(answer, for: server)
            startProblems[serverID] = "Something else is using port \(server.port)."
            return false
        }
        guard let method = startMethod(for: serverID) else {
            startProblems[serverID] = server.runtime.manualStart
            return false
        }
        do {
            try await launcher.start(method)
        } catch {
            startProblems[serverID] = "\(server.name) did not start. \(error.localizedDescription)"
            return false
        }
        for second in 0..<max(1, timing.startWaitSeconds) {
            if second > 0 { await sleep(.seconds(1)) }
            answer = await probe.answer(from: server)
            if case .running = answer {
                record(answer, for: server)
                return true
            }
        }
        record(answer, for: server)
        startProblems[serverID] = "\(server.name) did not answer after \(timing.startWaitSeconds) seconds. \(server.runtime.manualStart)"
        return false
    }

    // MARK: Servers in OpenCode's config

    /// True when the server `serverID` needs an entry in OpenCode's config that it does not have: a runtime found on
    /// its default address that the user has not added yet, or a server the user added whose entry was never written
    /// (OpenCode's config could not be changed then) or was removed since, while it runs and serves chat models.
    /// `engineModels` stands in for OpenCode's config when the file cannot be read.
    public func canAddToEngine(_ serverID: String, engineModels: [ModelInfo] = []) -> Bool {
        guard let status = status(for: serverID), LocalRuntime.isRegisteredByEnsemble(providerID: serverID) else { return false }
        switch status.server.origin {
        case .detected:
            return true
        case .added:
            guard status.isRunning, status.models.contains(where: \.isChatModel) else { return false }
            return registration(of: status, engineModels: engineModels.filter { $0.ref.providerID == serverID }) == .missing
        case .known:
            return false
        }
    }

    /// True when OpenCode's config has an entry for the server `serverID` that Ensemble wrote (read from the file, else
    /// from the engine's list, which only has such a provider from the config).
    public func hasEngineEntry(_ serverID: String, engineModels: [ModelInfo]) -> Bool {
        guard let status = status(for: serverID) else { return false }
        if case .listed = registration(of: status, engineModels: engineModels.filter { $0.ref.providerID == serverID }) { return true }
        return false
    }

    /// True when the server `serverID` was added by the user, and the models in its entry in OpenCode's config are not
    /// the chat models it serves now, or the engine has a model's tool calling from the entry other than it would be
    /// written now (a tool test answered differently after the entry was written). Only known while the server runs.
    public func entryIsOutOfDate(_ serverID: String, engineModels: [ModelInfo]) -> Bool {
        guard let status = status(for: serverID), status.isRunning, status.server.origin == .added else { return false }
        let listed = engineModels.filter { $0.ref.providerID == serverID }
        guard case .listed(let ids) = registration(of: status, engineModels: listed) else {
            return false
        }
        let chatModels = status.models.filter(\.isChatModel)
        if ids != Set(chatModels.map(\.modelID)) { return true }
        // The entry writes tool calling as possible unless the runtime or a test said no (`ProviderEntry`).
        return chatModels.contains { model in
            guard let tools = listed.first(where: { $0.ref.id == model.modelID })?.supportsTools else { return false }
            return tools != (model.tools != .no)
        }
    }

    /// Adds the server the user typed: asks it what it is and which models it has, saves it with Ensemble's other
    /// added servers, and writes an entry for it into OpenCode's config file so sessions can use its models. A server
    /// that does not answer with a model list, or wants a key, is not added. The outcome is in `notices[addKey]`, and
    /// on success under the new server's id too.
    @discardableResult
    public func addServer(address: String, name: String) async -> String? {
        let key = Self.addKey
        guard !working.contains(key) else { return nil }
        working.insert(key)
        defer { working.remove(key) }
        notices[key] = nil

        guard let root = LocalAddress.root(fromTyped: address) else {
            notices[key] = .problem("Type the server's address, for example http://192.168.1.20:8080.")
            return nil
        }
        guard LocalAddress.isLocal(root) else {
            notices[key] = .problem("Only servers on this Mac, a private network or Tailscale can be added.")
            return nil
        }
        if let same = (servers + found).first(where: { LocalServer.sameAddress($0.root, root) }) {
            notices[key] = .problem("\(same.name) at \(LocalModelText.address(same)) is already on this page.")
            return nil
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // The ids other runtimes are found under too: a check drops a runtime it finds whose id an added server has.
        let taken = Set(statuses.map(\.id) + servers.map(\.id) + lookForGroups.joined().map(\.id))
        let id = serverStore.newID(for: trimmedName.isEmpty ? (root.host() ?? "server") : trimmedName, taken: taken)
        let (runtime, answer) = await probe.identify(root: root, id: id)
        let shownAddress = LocalModelText.address(LocalServer(runtime, root: root))
        switch answer {
        case .running(_, let models, _):
            guard models.contains(where: \.isChatModel) else {
                notices[key] = .problem("\(shownAddress) answers, and lists no chat models. Load a model in it, then add it again.")
                return nil
            }
        case .needsKey:
            notices[key] = .problem("\(shownAddress) asks for a key. Ensemble cannot send keys to local servers yet, so it was not added.")
            return nil
        case .refused:
            notices[key] = .problem("Nothing answers at \(shownAddress).")
            return nil
        case .timedOut:
            notices[key] = .problem("\(shownAddress) did not answer in time.")
            return nil
        case .otherProgram:
            notices[key] = .problem("Something answers at \(shownAddress), and it is not a list of models (GET /v1/models).")
            return nil
        case .addressNotAllowed:
            notices[key] = .problem("Only servers on this Mac, a private network or Tailscale can be added.")
            return nil
        case .blockedByTransportSecurity:
            notices[key] = .problem("macOS does not allow plain HTTP to \(root.host() ?? "that name"). Use the server's IP address instead.")
            return nil
        }
        let server = LocalServer(runtime, root: root, id: id, name: trimmedName.isEmpty ? nil : trimmedName, origin: .added)
        // Not saved, it would be gone after a relaunch while its entry stayed in OpenCode's config: nothing is written.
        guard serverStore.add(server) else {
            notices[key] = .problem("\(server.name) was not added. \(serverStore.saveError ?? "")")
            return nil
        }
        takeAddedServers()
        record(answer, for: server)
        let written = writeEntry(for: server)
        let count = status(for: id)?.models.filter(\.isChatModel).count ?? 0
        let models = count == 1 ? "1 model" : "\(count) models"
        notices[key] = written ? .done("Added \(server.name) (\(runtime.name), \(models)) to OpenCode's config.")
            : .done("Added \(server.name) (\(runtime.name), \(models)) to this page. OpenCode's config was not changed: the entry to paste is under \(server.name).")
        return id
    }

    /// Adds a runtime found on its default address: saves it with the added servers and writes its entry into
    /// OpenCode's config file. For a server the user already added, writes its missing entry. Returns false when it
    /// could not be saved or written; `notices[serverID]` then says why, with the entry to paste when that helps.
    @discardableResult
    public func addToEngine(_ serverID: String, engineModels: [ModelInfo] = []) async -> Bool {
        guard canAddToEngine(serverID, engineModels: engineModels), let status = status(for: serverID), !working.contains(serverID) else {
            return false
        }
        working.insert(serverID)
        defer { working.remove(serverID) }
        if status.server.origin == .added { return writeEntry(for: status.server) }
        var server = status.server
        server.origin = .added
        guard serverStore.add(server) else {
            notices[serverID] = .problem("\(server.name) was not added. \(serverStore.saveError ?? "")")
            return false
        }
        takeAddedServers()
        // The same status, now under the added server, in the added servers' place.
        statuses.removeAll { $0.id == serverID }
        var moved = status
        moved.server = server
        statuses.append(moved)
        onChange()
        return writeEntry(for: server)
    }

    /// Writes the entry of the added server `serverID` again with the models it serves now.
    @discardableResult
    public func updateEngineEntry(_ serverID: String) -> Bool {
        guard let status = status(for: serverID), status.isRunning, status.server.origin == .added else { return false }
        return writeEntry(for: status.server)
    }

    /// Forgets the added server `serverID` and removes its entry from OpenCode's config file. When the file cannot be
    /// changed, the server is forgotten anyway and `notices[addKey]` says which entry to remove by hand.
    public func removeServer(_ serverID: String) {
        guard let server = servers.first(where: { $0.id == serverID }), server.origin == .added else { return }
        var leftInFile: String?
        var removedEntry = false
        if let providerConfig {
            do {
                removedEntry = try providerConfig.remove(id: serverID)
                configEntries?[serverID] = nil
            } catch let problem as OpenCodeProviderConfig.Problem {
                // The file to edit by hand is the one OpenCode reads with comments, when that is the reason.
                var file = providerConfig.fileURL
                if case .commentedFileInUse(let commented) = problem { file = commented }
                leftInFile = "Ensemble forgot \(server.name) and could not change OpenCode's config. If it has an entry, remove \"\(serverID)\" under \"providers\" in \(OpenCodeProviderConfig.shownPath(file)) yourself."
            } catch {
                leftInFile = error.localizedDescription
            }
        }
        serverStore.remove(id: serverID)
        takeAddedServers()
        statuses.removeAll { $0.id == serverID }
        notices[serverID] = nil
        notices[Self.addKey] = leftInFile.map { LocalNotice.problem($0) }
            ?? .done(removedEntry ? "Removed \(server.name) and its entry in OpenCode's config." : "Removed \(server.name) from this page.")
        onChange()
        scheduleEngineReload()
    }

    /// Writes the entry for `server` with the chat models it serves now. On a file Ensemble cannot change without
    /// loss, nothing is written and `notices[server.id]` holds the text to paste.
    private func writeEntry(for server: LocalServer) -> Bool {
        let models = status(for: server.id)?.models ?? []
        let entry = ProviderEntry(server: server, models: models)
        guard let providerConfig else {
            notices[server.id] = .problem("This copy of Ensemble does not change OpenCode's config.")
            return false
        }
        do {
            try providerConfig.apply(entry)
            configEntries = (try? providerConfig.ensembleEntries()) ?? configEntries
            notices[server.id] = nil
            scheduleEngineReload()
            return true
        } catch let problem as OpenCodeProviderConfig.Problem {
            notices[server.id] = .problem(problem.sentence, snippet: problem.offersSnippet ? providerConfig.snippet(for: entry) : nil)
        } catch {
            notices[server.id] = .problem(error.localizedDescription)
        }
        return false
    }

    /// OpenCode reads its config again by itself and says so; this reloads the engine's list once more a moment later,
    /// in case that event is missed.
    private func scheduleEngineReload() {
        let delay = timing.engineReloadAfterConfigChange
        let sleep = self.sleep
        Task { [weak self] in
            await sleep(.seconds(delay))
            await self?.reloadEngineModels()
        }
    }

    // MARK: Asking a model or a runtime

    /// Sends one small chat request with a test tool straight to the model's server and keeps what it found. This
    /// loads the model. The outcome is in `notices` under the model's key; a clear yes or no is saved and stands for
    /// the model's tool calling from then on.
    public func testToolCalling(_ ref: ModelRef) async {
        let key = ModelBilling.key(for: ref)
        guard let status = status(for: ref.providerID), status.isRunning, !working.contains(key) else { return }
        working.insert(key)
        defer { working.remove(key) }
        notices[key] = nil
        let outcome = await requests.testToolCalling(server: status.server, modelID: ref.id)
        guard let capability = outcome.capability else {
            notices[key] = .problem(outcome.sentence)
            return
        }
        serverStore.setToolTest(SavedToolTest(serverID: ref.providerID, modelID: ref.id, result: capability, detail: outcome.sentence, checked: now()))
        notices[key] = capability == .yes ? .done(outcome.sentence) : .problem(outcome.sentence)
        // Shown at once; the next check applies it to what the runtime says.
        if let index = statuses.firstIndex(where: { $0.id == ref.providerID }) {
            var next = statuses
            next[index].models = next[index].models.map { model in
                guard model.modelID == ref.id else { return model }
                var tested = model
                tested.tools = capability
                return tested
            }
            if next != statuses {
                statuses = next
                onChange()
            }
        }
    }

    /// The name of the copy `makeLongerContextCopy` makes of an Ollama model: `qwen2.5-coder:7b` gives
    /// `qwen2.5-coder:7b-32k`, `llama3.1:latest` gives `llama3.1:32k`.
    nonisolated public static func copyName(for modelID: String, context: Int = copyContext) -> String {
        let label = LocalModelText.tokens(context)
        guard let colon = modelID.lastIndex(of: ":") else { return "\(modelID):\(label)" }
        let tag = modelID[modelID.index(after: colon)...]
        let name = modelID[..<colon]
        return tag == "latest" || tag.isEmpty ? "\(name):\(label)" : "\(name):\(tag)-\(label)"
    }

    /// True when the page offers a copy of `model` with a 32k context: an Ollama model on this Mac that runs with less
    /// than an agent needs, was made for 32k or more, can call tools, and has no such copy yet.
    public func offersLongerContextCopy(of model: LocalModel) -> Bool {
        guard let status = status(for: model.serverID), status.isRunning, status.server.runtime.listing == .ollama,
              model.isChatModel, !model.runsElsewhere, model.tools != .no,
              let running = model.runningContext, running < LocalModelText.agentContext,
              (model.trainedContext ?? 0) >= Self.copyContext else { return false }
        let copy = Self.copyName(for: model.modelID)
        return !status.models.contains { $0.modelID == copy }
    }

    /// Asks Ollama to make a copy of the model `ref` names with a 32k context, from the same weights (nothing is
    /// downloaded), then looks again so the copy shows. The outcome is in `notices` under the model's key.
    public func makeLongerContextCopy(of ref: ModelRef) async {
        let key = ModelBilling.key(for: ref)
        guard let model = model(for: ref), offersLongerContextCopy(of: model), let status = status(for: ref.providerID),
              !working.contains(key) else { return }
        working.insert(key)
        defer { working.remove(key) }
        notices[key] = nil
        let name = Self.copyName(for: ref.id)
        if let problem = await requests.createOllamaCopy(server: status.server, from: ref.id, name: name, context: Self.copyContext) {
            notices[key] = .problem(problem)
            return
        }
        notices[key] = .done("Made \(name), the same model with a \(LocalModelText.tokens(Self.copyContext)) context. Pick it to use the larger context.")
        await refresh(force: true)
    }
}

/// What the Local models page says after an action: that it worked, or what went wrong, and for a config file
/// Ensemble could not change, the text to paste into it by hand.
public struct LocalNotice: Hashable, Sendable {
    public enum Tone: Hashable, Sendable { case done, problem }
    public var tone: Tone
    public var text: String
    public var snippet: String?

    public static func done(_ text: String) -> LocalNotice { LocalNotice(tone: .done, text: text) }
    public static func problem(_ text: String, snippet: String? = nil) -> LocalNotice { LocalNotice(tone: .problem, text: text, snippet: snippet) }
}

/// Servers that always answer the same, a launcher that starts nothing, and requests that send nothing.
/// `LocalModelsCenter.fixed` is built on it, so a preview or a snapshot shows local runtimes without this Mac's
/// runtimes being asked, started or changed.
public struct FixedLocalRuntimes: LocalRuntimeProbing, LocalRuntimeLauncher, LocalModelRequesting {
    private let statuses: [String: LocalServerStatus]

    public init(_ statuses: [LocalServerStatus]) {
        self.statuses = Dictionary(statuses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func answer(from server: LocalServer) async -> LocalProbeAnswer {
        guard let status = statuses[server.id] else { return .refused }
        switch status.state {
        case .running(let version): return .running(version: version, models: status.models, defaultContext: status.defaultContext)
        case .notInstalled, .notRunning: return .refused
        case .otherProgram(let name): return .otherProgram(name)
        case .addressNotAllowed: return .addressNotAllowed
        case .needsKey: return .needsKey
        case .blockedByTransportSecurity: return .blockedByTransportSecurity
        }
    }

    /// A runtime's files are there unless its status says it is not installed.
    public func exists(_ path: String) -> Bool {
        statuses.values.contains { $0.state != .notInstalled && $0.server.runtime.installPaths.contains(path) }
    }

    public func start(_ method: LocalRuntime.Start) async throws {}

    public func testToolCalling(server: LocalServer, modelID: String) async -> LocalToolTestOutcome {
        .failed("this copy of Ensemble shows sample data and sends nothing.")
    }

    public func createOllamaCopy(server: LocalServer, from modelID: String, name: String, context: Int) async -> String? {
        "This copy of Ensemble shows sample data and changes nothing."
    }
}
