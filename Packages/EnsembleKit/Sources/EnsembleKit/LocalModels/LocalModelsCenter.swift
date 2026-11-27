import Foundation
import Observation

/// The local runtimes Ensemble looks at (Ollama, LM Studio) and their models, as the runtimes themselves describe
/// them. The engine's list says which models a session can use; this says whether the program behind a model
/// answers, how big the model is, whether it is loaded and what context it runs with. `entries` and `problem` join
/// the two by `ModelRef`.
///
/// It looks only when asked (`refresh`): there is no timer. It writes nothing, to no config and no file.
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

        public init() {}
    }

    /// The servers looked at, in the order they are shown.
    public private(set) var servers: [LocalServer]
    /// What each server last answered. Empty until the first `refresh`.
    public private(set) var statuses: [LocalServerStatus] = []
    /// True while the runtimes are being asked.
    public private(set) var isChecking = false
    /// When every server last gave a clear answer.
    public private(set) var lastChecked: Date?
    /// Servers being started right now.
    public private(set) var starting: Set<String> = []
    /// Why the last start of a server did not work, as a sentence.
    public private(set) var startProblems: [String: String] = [:]

    /// The engine's model list, to notice when it and a runtime disagree. Set by `SessionStore.watchLocalModels`.
    @ObservationIgnored public var engineModels: @MainActor () -> [ModelInfo] = { [] }
    /// Reloads the engine's model list. Called after a check that found the two lists different.
    @ObservationIgnored public var reloadEngineModels: @MainActor () async -> Void = {}
    /// Called after a check or a start changed `statuses`.
    @ObservationIgnored public var onChange: @MainActor () -> Void = {}

    @ObservationIgnored public var timing: Timing
    @ObservationIgnored private let probe: any LocalRuntimeProbing
    @ObservationIgnored private let launcher: any LocalRuntimeLauncher
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var slowAnswers: [String: Int] = [:]
    @ObservationIgnored private var lastEngineReload: (date: Date, difference: Set<String>)?

    /// - Parameters:
    ///   - now, sleep: the clock. Tests pass their own, so no test waits for real time.
    public init(servers: [LocalServer] = LocalServer.defaults, probe: any LocalRuntimeProbing, launcher: any LocalRuntimeLauncher,
                timing: Timing = Timing(), now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.servers = servers
        self.probe = probe
        self.launcher = launcher
        self.timing = timing
        self.now = now
        self.sleep = sleep
    }

    #if os(macOS)
    /// The center the Mac app uses: Ollama and LM Studio on their default addresses, the real network, real starts.
    /// Nil in a preview and outside the app's bundle (test runners), so those never look at this Mac's runtimes.
    public static func forThisMac(isPreview: Bool, bundle: Bundle = .main) -> LocalModelsCenter? {
        guard !isPreview, bundle.bundleURL.pathExtension == "app" else { return nil }
        return LocalModelsCenter(probe: LocalRuntimeProbe.forThisMac(), launcher: SystemLocalRuntimeLauncher())
    }
    #endif

    /// A center that shows `statuses` and touches nothing: looking again finds the same, and starting starts nothing.
    /// For previews and snapshot rendering.
    public static func fixed(_ statuses: [LocalServerStatus]) -> LocalModelsCenter {
        let runtimes = FixedLocalRuntimes(statuses)
        let center = LocalModelsCenter(servers: statuses.map(\.server), probe: runtimes, launcher: runtimes)
        center.statuses = statuses
        center.lastChecked = Date()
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
        var engineByID: [String: ModelInfo] = [:]
        for model in listed where engineByID[model.ref.id] == nil { engineByID[model.ref.id] = model }
        var entries: [LocalModelEntry] = []
        var seen = Set<String>()
        for model in status.models where seen.insert(model.modelID).inserted {
            let engine = engineByID[model.modelID]
            entries.append(LocalModelEntry(
                ref: model.ref, runtime: model, engine: engine,
                problem: Self.problem(status: status, runtime: model, engine: engine, engineListKnown: true)))
        }
        for model in listed where seen.insert(model.ref.id).inserted {
            entries.append(LocalModelEntry(
                ref: ModelRef(providerID: serverID, id: model.ref.id), runtime: nil, engine: model,
                problem: Self.problem(status: status, runtime: nil, engine: model, engineListKnown: true)))
        }
        return entries
    }

    /// The rule behind `problem` and `entries`. The first reason that applies is the one shown.
    static func problem(status: LocalServerStatus, runtime: LocalModel?, engine: ModelInfo?, engineListKnown: Bool) -> LocalModelProblem? {
        guard status.isRunning else { return .runtimeNotRunning(runtime: status.server.name) }
        guard let runtime else { return .removedFromRuntime(runtime: status.server.name) }
        if !runtime.isChatModel { return .notAChatModel }
        if runtime.tools == .no || engine?.supportsTools == false { return .noToolCalling }
        if engineListKnown, engine == nil { return .notListedByEngine }
        return nil
    }

    // MARK: Looking

    /// Changes the servers looked at. What is known about a server that stays is kept.
    public func setServers(_ servers: [LocalServer]) {
        guard servers != self.servers else { return }
        self.servers = servers
        let kept = statuses.filter { status in servers.contains { $0 == status.server } }
        if kept != statuses {
            statuses = kept
            onChange()
        }
        lastChecked = nil
    }

    /// Asks every server for its models. Without `force` it does nothing when the last check is less than
    /// `timing.refreshFloor` seconds old. Calls made while a check runs wait for that check instead of starting another.
    public func refresh(force: Bool = false) async {
        if let running = refreshTask {
            await running.value
            return
        }
        if !force, let last = lastChecked, now().timeIntervalSince(last) < timing.refreshFloor { return }
        let task = Task { await self.check() }
        refreshTask = task
        await task.value
    }

    private func check() async {
        isChecking = true
        let servers = self.servers
        let probe = self.probe
        var answers: [String: LocalProbeAnswer] = [:]
        await withTaskGroup(of: (String, LocalProbeAnswer).self) { group in
            for server in servers {
                group.addTask { (server.id, await probe.answer(from: server)) }
            }
            for await (id, answer) in group { answers[id] = answer }
        }
        var clear = true
        var next: [LocalServerStatus] = []
        // The servers may have changed while they were asked: only those still looked at are kept.
        for server in servers where self.servers.contains(server) {
            let (status, forgiven) = status(of: server, answer: answers[server.id] ?? .timedOut)
            next.append(status)
            if forgiven { clear = false }
        }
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
        }
    }

    private func notAnswering(_ server: LocalServer) -> LocalServerStatus {
        // Only on this Mac can "installed" be checked. A server elsewhere is simply not running.
        let installed = !server.isOnThisMac || server.runtime.installPaths.contains(where: launcher.exists)
        return LocalServerStatus(server: server, state: installed ? .notRunning : .notInstalled)
    }

    private func record(_ answer: LocalProbeAnswer, for server: LocalServer) {
        guard servers.contains(server) else { return }
        let (status, _) = status(of: server, answer: answer)
        var next = statuses
        if let index = next.firstIndex(where: { $0.id == server.id }) {
            next[index] = status
        } else {
            // Keep the order of `servers`.
            let before = servers.prefix { $0.id != server.id }.map(\.id)
            let index = next.lastIndex { before.contains($0.id) }.map { $0 + 1 } ?? 0
            next.insert(status, at: index)
        }
        guard next != statuses else { return }
        statuses = next
        onChange()
    }

    /// Model ids the engine and a running runtime do not agree on, as `provider/id`. Entries that are not chat models
    /// are left out: the engine never lists those.
    private func engineDifference() -> Set<String> {
        let engine = engineModels()
        var difference = Set<String>()
        for status in statuses where status.isRunning {
            let listed = Set(engine.filter { $0.ref.providerID == status.id }.map(\.ref.id))
            let has = Set(status.models.filter(\.isChatModel).map(\.modelID))
            for id in listed.symmetricDifference(has) { difference.insert("\(status.id)/\(id)") }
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
}

/// Servers that always answer the same, and a launcher that starts nothing. `LocalModelsCenter.fixed` is built on it,
/// so a preview or a snapshot shows local runtimes without this Mac's runtimes being asked or started.
public struct FixedLocalRuntimes: LocalRuntimeProbing, LocalRuntimeLauncher {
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
        }
    }

    /// A runtime's files are there unless its status says it is not installed.
    public func exists(_ path: String) -> Bool {
        statuses.values.contains { $0.state != .notInstalled && $0.server.runtime.installPaths.contains(path) }
    }

    public func start(_ method: LocalRuntime.Start) async throws {}
}
