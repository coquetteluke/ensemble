import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

@MainActor @Suite(.serialized) struct LocalModelsCenterTests {
    private static let ollamaRunning = LocalProbeAnswer.running(version: "0.40.17", models: [.coder7b, .coder3bBase, .coder7bBase], defaultContext: 8192)
    private static let ollamaApp = "/Applications/Ollama.app"
    private static let ollamaCommand = "/usr/local/bin/ollama"
    private static let lms = "~/.lmstudio/bin/lms"

    /// The engine's own list for the three captured tags (`Fixtures/models-local.json`).
    private func engineModels() throws -> [ModelInfo] {
        try Fixtures.decode(Wire.LocationEnvelope<[Wire.Model]>.self, "models-local.json").data.map { ModelInfo(wire: $0, providerName: "Ollama") }
    }

    // MARK: Looking

    @Test func aCheckSaysWhatEachServerIs() async {
        let probe = FakeProbe(["ollama": [Self.ollamaRunning], "lmstudio": [.refused]])
        let launcher = FakeLauncher(existing: ["/Applications/LM Studio.app"])
        let center = LocalModelsCenter.forTests(probe: probe, launcher: launcher)
        #expect(center.statuses.isEmpty)
        #expect(center.lastChecked == nil)
        await center.refresh()

        #expect(center.statuses.map(\.id) == ["ollama", "lmstudio"])
        let ollama = center.status(for: "ollama")
        #expect(ollama?.state == .running(version: "0.40.17"))
        #expect(ollama?.isRunning == true)
        #expect(ollama?.models.map(\.modelID) == ["qwen2.5-coder:7b", "qwen2.5-coder:3b-base", "qwen2.5-coder:7b-base"])
        #expect(ollama?.defaultContext == 8192)
        #expect(ollama?.server.root.absoluteString == "http://127.0.0.1:11434")
        // Nothing answers on LM Studio's port and its app is there.
        #expect(center.status(for: "lmstudio")?.state == .notRunning)
        #expect(center.status(for: "lmstudio")?.models.isEmpty == true)
        #expect(center.status(for: "lmstudio")?.isRunning == false)
        #expect(center.lastChecked != nil)
        #expect(!center.isChecking)
        #expect(center.model(for: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b", variant: "high")) == .coder7b)
        #expect(center.model(for: ModelRef(providerID: "lmstudio", id: "qwen2.5-coder:7b")) == nil)
    }

    @Test func nothingAnsweringIsNotInstalledOrNotRunningByWhatIsOnThisMac() async {
        let probe = FakeProbe(["ollama": [.refused], "lmstudio": [.refused]])
        let launcher = FakeLauncher()
        let center = LocalModelsCenter.forTests(probe: probe, launcher: launcher)
        await center.refresh()
        #expect(center.statuses.map(\.state) == [.notInstalled, .notInstalled])

        // Any one of a runtime's own files is enough: the app, or its command line tool alone.
        for (paths, expected) in [([Self.ollamaCommand], [LocalServerStatus.State.notRunning, .notInstalled]),
                                  ([Self.lms], [.notInstalled, .notRunning]),
                                  (["/Applications/Ollama.app", "~/Applications/LM Studio.app"], [.notRunning, .notRunning]),
                                  (["/Applications/Other.app"], [.notInstalled, .notInstalled])] {
            launcher.setExisting(Set(paths))
            await center.refresh(force: true)
            #expect(center.statuses.map(\.state) == expected, "\(paths)")
        }
    }

    @Test func aServerElsewhereIsNeverCalledNotInstalled() async {
        // Ollama on another machine of the network: whether it is installed there cannot be checked from here.
        let server = LocalServer(.ollama, root: URL(string: "http://192.168.1.20:11434")!)
        let center = LocalModelsCenter.forTests(servers: [server], probe: FakeProbe(["ollama": [.refused]]))
        await center.refresh()
        #expect(center.status(for: "ollama")?.state == .notRunning)
        #expect(center.startMethod(for: "ollama") == nil)
    }

    @Test func anotherProgramAndAPublicAddressAreTheirOwnStates() async {
        let probe = FakeProbe(["ollama": [.otherProgram("nginx/1.31.8")], "lmstudio": [.addressNotAllowed]])
        let center = LocalModelsCenter.forTests(probe: probe, launcher: FakeLauncher(existing: [Self.ollamaApp]))
        await center.refresh()
        #expect(center.statuses.map(\.state) == [.otherProgram("nginx/1.31.8"), .addressNotAllowed])
        #expect(center.statuses.allSatisfy { $0.models.isEmpty && !$0.isRunning })
    }

    @Test func refreshAsksAgainOnlyAfterThirtySecondsUnlessForced() async {
        let probe = FakeProbe(["ollama": [Self.ollamaRunning], "lmstudio": [.refused]])
        let clock = LocalTestClock()
        let center = LocalModelsCenter.forTests(probe: probe, clock: clock)
        #expect(center.timing.refreshFloor == 30)
        await center.refresh()
        #expect(probe.asked.count == 2)

        clock.advance(29)
        await center.refresh()
        #expect(probe.asked.count == 2)

        await center.refresh(force: true)
        #expect(probe.asked.count == 4)

        // The floor counts from the last check, forced or not.
        clock.advance(29)
        await center.refresh()
        #expect(probe.asked.count == 4)
        clock.advance(2)
        await center.refresh()
        #expect(probe.asked.count == 6)
    }

    @Test func checksAskedForAtOnceShareOne() async throws {
        let probe = FakeProbe(["ollama": [Self.ollamaRunning], "lmstudio": [.refused]])
        probe.hold()
        let center = LocalModelsCenter.forTests(probe: probe)
        let first = Task { await center.refresh() }
        try await waitUntil("the check to start") { center.isChecking && probe.asked.count == 2 }
        let second = Task { await center.refresh(force: true) }
        let third = Task { await center.refresh() }
        // The later calls wait for the running check; with nothing new to observe, they have not asked on their own.
        await Task.yield()
        #expect(probe.asked.count == 2)
        probe.release()
        await first.value
        await second.value
        await third.value
        #expect(probe.asked.count == 2)
        #expect(center.status(for: "ollama")?.isRunning == true)
        #expect(!center.isChecking)
    }

    @Test func oneSlowAnswerFromARunningServerIsForgivenARefusalIsNot() async {
        let probe = FakeProbe(["ollama": [Self.ollamaRunning, .timedOut, .timedOut, Self.ollamaRunning, .refused], "lmstudio": [.timedOut]])
        let clock = LocalTestClock()
        let center = LocalModelsCenter.forTests(probe: probe, launcher: FakeLauncher(existing: [Self.ollamaApp]), clock: clock)
        await center.refresh()
        #expect(center.status(for: "ollama")?.isRunning == true)
        // A server that was not running gets no such benefit of the doubt.
        #expect(center.status(for: "lmstudio")?.state == .notInstalled)

        // Busy Mac: no answer in time. It is still shown as running, with its models, and the next call asks again
        // at once instead of waiting out the thirty seconds.
        await center.refresh(force: true)
        #expect(center.status(for: "ollama")?.state == .running(version: "0.40.17"))
        #expect(center.status(for: "ollama")?.models.count == 3)
        #expect(center.lastChecked == nil)
        let asked = probe.count("ollama")
        await center.refresh()
        #expect(probe.count("ollama") == asked + 1)
        // Twice in a row it is gone.
        #expect(center.status(for: "ollama")?.state == .notRunning)
        #expect(center.lastChecked != nil)

        await center.refresh(force: true)
        #expect(center.status(for: "ollama")?.isRunning == true)
        // A refused connection is certain: nothing listens.
        await center.refresh(force: true)
        #expect(center.status(for: "ollama")?.state == .notRunning)
    }

    @Test func tellsWhenWhatItSeesChanged() async {
        let probe = FakeProbe(["ollama": [.refused, .refused, Self.ollamaRunning, Self.ollamaRunning], "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe)
        var changes = 0
        center.onChange = { changes += 1 }
        await center.refresh()
        #expect(changes == 1)
        await center.refresh(force: true)
        #expect(changes == 1)
        await center.refresh(force: true)
        #expect(changes == 2)
        await center.refresh(force: true)
        #expect(changes == 2)
    }

    @Test func changingTheServersKeepsWhatIsKnownOfThoseThatStay() async {
        let probe = FakeProbe(["ollama": [Self.ollamaRunning], "lmstudio": [.refused], "llamacpp": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe)
        await center.refresh()
        let custom = LocalServer(LocalRuntime(id: "llamacpp", name: "llama.cpp server", defaultAddress: URL(string: "http://127.0.0.1:8080")!, listing: .openAICompatible))
        center.setServers([LocalServer(.ollama), custom])
        #expect(center.statuses.map(\.id) == ["ollama"])
        #expect(center.status(for: "ollama")?.isRunning == true)
        // New servers are looked at on the next call, whatever the floor says.
        await center.refresh()
        #expect(center.statuses.map(\.id) == ["ollama", "llamacpp"])
        #expect(center.status(for: "llamacpp")?.state == .notInstalled)
    }

    @Test func theRealProbeFeedsTheCenter() async {
        let stub = LocalStub(.ollama, OllamaAnswers.server())
        let center = LocalModelsCenter(servers: [stub.server], probe: stub.probe, launcher: FakeLauncher())
        await center.refresh()
        #expect(center.status(for: "ollama")?.state == .running(version: "0.40.17"))
        #expect(center.status(for: "ollama")?.models == [.coder7b, .coder3bBase, .coder7bBase])
    }

    #if os(macOS)
    @Test func theRealCenterIsOnlyMadeInsideTheApp() {
        // A test runner is not the app, and a preview shows sample data: neither looks at this Mac's runtimes.
        #expect(LocalModelsCenter.forThisMac(isPreview: false) == nil)
        #expect(LocalModelsCenter.forThisMac(isPreview: true) == nil)
    }
    #endif

    @Test func aFixedCenterShowsWhatItWasGivenAndTouchesNothing() async {
        let ollama = LocalServerStatus(server: LocalServer(.ollama), state: .running(version: "0.40.17"), models: [.coder7b, .coder3bBase], defaultContext: 8192)
        let lmStudio = LocalServerStatus(server: LocalServer(.lmStudio), state: .notRunning)
        let center = LocalModelsCenter.fixed([ollama, lmStudio])
        // Usable at once, with no check: this is what previews and snapshots draw.
        #expect(center.statuses == [ollama, lmStudio])
        #expect(center.problem(for: ModelRef(providerID: "lmstudio", id: "gemma-4-12b-it")) == .runtimeNotRunning(runtime: "LM Studio"))
        #expect(center.problem(for: LocalModel.coder3bBase.ref) == .noToolCalling)
        #expect(center.model(for: LocalModel.coder7b.ref)?.sizeBytes == 4_683_087_561)
        // Looking again finds the same.
        await center.refresh(force: true)
        #expect(center.statuses == [ollama, lmStudio])
        // "Installed, not running" has something to start with, and starting starts nothing, so it never answers.
        #expect(center.startMethod(for: "lmstudio") == .command(path: "~/.lmstudio/bin/lms", arguments: ["server", "start"]))
        #expect(center.startMethod(for: "ollama") != nil)
        center.timing.startWaitSeconds = 1
        #expect(await center.start("lmstudio") == false)
        #expect(center.statuses == [ollama, lmStudio])

        let none = LocalModelsCenter.fixed([LocalServerStatus(server: LocalServer(.ollama), state: .notInstalled)])
        #expect(none.startMethod(for: "ollama") == nil)
        await none.refresh(force: true)
        #expect(none.statuses.map(\.state) == [.notInstalled])
    }

    // MARK: Engine and runtime, joined

    @Test func entriesTellWhatTheRuntimeHasFromWhatTheEngineCanRun() async throws {
        let embedding = LocalModel(serverID: "ollama", modelID: "nomic-embed-text:latest", tools: .no, isChatModel: false)
        let fresh = LocalModel(serverID: "ollama", modelID: "llama3.3:70b", tools: .yes)
        let probe = FakeProbe(["ollama": [.running(version: "0.40.17", models: [.coder7b, .coder3bBase, embedding, fresh], defaultContext: nil)],
                               "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe)
        let engine = try engineModels() + [ModelInfo(ref: ModelRef(providerID: "lmstudio", id: "gemma-4-12b-it"), name: "Gemma 4 12B Instruct",
                                                      providerName: "LM Studio", supportsTools: true),
                                           ModelInfo(ref: ModelRef(providerID: "opencode", id: "big-pickle"), name: "Big Pickle", providerName: "OpenCode")]
        // Before the first check nothing is known, so nothing is claimed.
        #expect(center.entries(forServer: "ollama", engineModels: engine).isEmpty)
        #expect(center.problem(for: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b")) == nil)
        await center.refresh()

        let entries = center.entries(forServer: "ollama", engineModels: engine)
        #expect(entries.map(\.ref.id) == ["qwen2.5-coder:7b", "qwen2.5-coder:3b-base", "nomic-embed-text:latest", "llama3.3:70b", "qwen2.5-coder:7b-base"])
        #expect(entries.map(\.problem) == [
            nil,                                      // the runtime has it, the engine lists it, it calls tools
            .noToolCalling,                           // a base model
            .notAChatModel,                           // an embedding model, which the engine never lists
            .notListedByEngine,                       // pulled a moment ago
            .removedFromRuntime(runtime: "Ollama"),   // the engine still lists it
        ])
        #expect(entries.map { $0.runtime != nil } == [true, true, true, true, false])
        #expect(entries.map { $0.engine != nil } == [true, true, false, false, true])
        #expect(entries.map(\.isUsable) == [true, false, false, false, false])
        #expect(entries[0].runtime?.sizeBytes == 4_683_087_561)
        #expect(entries[0].engine?.contextLimit == 32768)
        #expect(entries.allSatisfy { $0.ref.providerID == "ollama" && $0.name == $0.ref.id })

        // LM Studio's server is off and the engine still lists its model: the row stays, with the reason.
        let stale = center.entries(forServer: "lmstudio", engineModels: engine)
        #expect(stale.map(\.ref) == [ModelRef(providerID: "lmstudio", id: "gemma-4-12b-it")])
        #expect(stale.first?.problem == .runtimeNotRunning(runtime: "LM Studio"))
        #expect(stale.first?.problem?.text == "LM Studio is not running")
        #expect(stale.first?.name == "Gemma 4 12B Instruct")
        #expect(center.entries(forServer: "opencode", engineModels: engine).isEmpty)
    }

    @Test func aPickerRowAsksWhyItsModelCannotBeUsed() async throws {
        let probe = FakeProbe(["ollama": [.running(version: nil, models: [.coder7b, .coder3bBase], defaultContext: nil)], "lmstudio": [.refused]])
        let center = LocalModelsCenter.forTests(probe: probe)
        await center.refresh()
        let engine = try engineModels()
        func info(_ id: String) -> ModelInfo? { engine.first { $0.ref.id == id } }

        #expect(center.problem(for: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"), engine: info("qwen2.5-coder:7b")) == nil)
        // The variant is not part of the model.
        #expect(center.problem(for: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b", variant: "high")) == nil)
        #expect(center.problem(for: ModelRef(providerID: "ollama", id: "qwen2.5-coder:3b-base")) == .noToolCalling)
        #expect(center.problem(for: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b-base"), engine: info("qwen2.5-coder:7b-base"))
            == .removedFromRuntime(runtime: "Ollama"))
        #expect(center.problem(for: ModelRef(providerID: "lmstudio", id: "gemma-4-12b-it")) == .runtimeNotRunning(runtime: "LM Studio"))
        // The engine's word on tools counts when the runtime does not say.
        let unsure = LocalModel(serverID: "ollama", modelID: "mystery:latest")
        probe.set("ollama", .running(version: nil, models: [unsure], defaultContext: nil))
        await center.refresh(force: true)
        let ref = ModelRef(providerID: "ollama", id: "mystery:latest")
        #expect(center.problem(for: ref) == nil)
        #expect(center.problem(for: ref, engine: ModelInfo(ref: ref, name: "Mystery", providerName: "Ollama", supportsTools: false)) == .noToolCalling)
        #expect(center.problem(for: ref, engine: ModelInfo(ref: ref, name: "Mystery", providerName: "Ollama", supportsTools: true)) == nil)
        // A row never claims the engine does not list its model: the row came from the engine's list.
        #expect(center.problem(for: ref, engine: nil) == nil)
        // Models that are not on a server this center looks at are none of its business.
        #expect(center.problem(for: ModelRef(providerID: "anthropic", id: "claude-opus-5")) == nil)
        #expect(center.problem(for: nil) == nil)
    }

    @Test func theNotesSayExactlyWhatIsWrong() {
        #expect(LocalModelProblem.runtimeNotRunning(runtime: "Ollama").text == "Ollama is not running")
        #expect(LocalModelProblem.removedFromRuntime(runtime: "LM Studio").text == "Removed from LM Studio")
        #expect(LocalModelProblem.notListedByEngine.text == "Not listed by the engine yet")
        #expect(LocalModelProblem.noToolCalling.text == "No tool calling")
        #expect(LocalModelProblem.notAChatModel.text == "Not a chat model")
    }

    @Test func reloadsTheEnginesListWhileItDiffersFromARunningRuntime() async throws {
        let embedding = LocalModel(serverID: "ollama", modelID: "nomic-embed-text:latest", isChatModel: false)
        let probe = FakeProbe(["ollama": [.running(version: nil, models: [.coder7b, .coder3bBase, .coder7bBase, embedding], defaultContext: nil)],
                               "lmstudio": [.refused]])
        let clock = LocalTestClock()
        let center = LocalModelsCenter.forTests(probe: probe, clock: clock)
        let all = try engineModels()
        var engine = all
        var reloads = 0
        center.engineModels = { engine }
        center.reloadEngineModels = { reloads += 1 }

        // The lists agree. An embedding model is not a difference (the engine never lists those), and neither is the
        // model the engine still lists for LM Studio, whose server does not answer.
        engine.append(ModelInfo(ref: ModelRef(providerID: "lmstudio", id: "gemma-4-12b-it"), name: "Gemma", providerName: "LM Studio"))
        await center.refresh()
        #expect(reloads == 0)

        // A model was pulled and the engine has not noticed: its list is reloaded, once.
        engine.removeAll { $0.ref.id == "qwen2.5-coder:7b" }
        await center.refresh(force: true)
        #expect(reloads == 1)
        await center.refresh(force: true)
        clock.advance(29)
        await center.refresh(force: true)
        #expect(reloads == 1)
        // Still different half a minute later: once more.
        clock.advance(2)
        await center.refresh(force: true)
        #expect(reloads == 2)
        // A different difference is news at once.
        engine.removeAll { $0.ref.id == "qwen2.5-coder:3b-base" }
        await center.refresh(force: true)
        #expect(reloads == 3)
        // The engine caught up.
        engine = all
        await center.refresh(force: true)
        #expect(reloads == 3)
        // The other direction: the engine lists a model the runtime no longer has.
        engine.append(ModelInfo(ref: ModelRef(providerID: "ollama", id: "gone:latest"), name: "Gone", providerName: "Ollama"))
        await center.refresh(force: true)
        #expect(reloads == 4)
    }

    // MARK: Starting

    @Test func startsOllamaByOpeningItsAppAndWaitsForItToAnswer() async {
        let probe = FakeProbe(["ollama": [.refused, .refused, .refused, .refused, Self.ollamaRunning], "lmstudio": [.refused]])
        let launcher = FakeLauncher(existing: [Self.ollamaApp, Self.ollamaCommand])
        let clock = LocalTestClock()
        let center = LocalModelsCenter.forTests(probe: probe, launcher: launcher, clock: clock)
        await center.refresh()
        #expect(center.status(for: "ollama")?.state == .notRunning)
        // The app is preferred to the bare command: it is how the user runs Ollama.
        #expect(center.startMethod(for: "ollama") == .openApp(path: Self.ollamaApp))

        let started = await center.start("ollama")
        #expect(started)
        #expect(launcher.started == [.openApp(path: Self.ollamaApp)])
        #expect(center.status(for: "ollama")?.state == .running(version: "0.40.17"))
        #expect(center.status(for: "ollama")?.models.count == 3)
        #expect(center.startProblems["ollama"] == nil)
        #expect(center.starting.isEmpty)
        // Asked once before starting, then once a second until it answered.
        #expect(probe.count("ollama") == 1 + 1 + 3)
        #expect(clock.slept == [.seconds(1), .seconds(1)])
        // LM Studio was not touched.
        #expect(center.status(for: "lmstudio")?.state == .notInstalled)
        #expect(probe.count("lmstudio") == 1)
    }

    @Test func startsOllamaWithItsCommandWhenTheAppIsNotThere() async {
        for (existing, expected) in [([Self.ollamaCommand], LocalRuntime.Start.server(path: Self.ollamaCommand, arguments: ["serve"])),
                                     (["/opt/homebrew/bin/ollama"], .server(path: "/opt/homebrew/bin/ollama", arguments: ["serve"])),
                                     (["~/Applications/Ollama.app", Self.ollamaCommand], .openApp(path: "~/Applications/Ollama.app"))] {
            let probe = FakeProbe(["ollama": [.refused, Self.ollamaRunning]])
            let launcher = FakeLauncher(existing: Set(existing))
            let center = LocalModelsCenter.forTests(probe: probe, launcher: launcher)
            #expect(await center.start("ollama"), "\(existing)")
            #expect(launcher.started == [expected], "\(existing)")
        }
    }

    @Test func startsLMStudioThroughItsCommandLineToolOnly() async {
        let probe = FakeProbe(["lmstudio": [.refused, .running(version: nil, models: [], defaultContext: nil)]])
        let launcher = FakeLauncher(existing: ["/Applications/LM Studio.app", Self.lms])
        let center = LocalModelsCenter.forTests(probe: probe, launcher: launcher)
        #expect(await center.start("lmstudio"))
        #expect(launcher.started == [.command(path: Self.lms, arguments: ["server", "start"])])
        #expect(center.status(for: "lmstudio")?.state == .running(version: nil))

        // Without the tool, opening the app would not start its server, so nothing is started and the user is told what to do.
        let bare = FakeLauncher(existing: ["/Applications/LM Studio.app"])
        let other = LocalModelsCenter.forTests(probe: FakeProbe(["lmstudio": [.refused]]), launcher: bare)
        #expect(other.startMethod(for: "lmstudio") == nil)
        #expect(await other.start("lmstudio") == false)
        #expect(bare.started.isEmpty)
        #expect(other.startProblems["lmstudio"] == "Open LM Studio and start its local server.")
    }

    @Test func aServerThatAlreadyAnswersIsNotStartedAgain() async {
        let probe = FakeProbe(["ollama": [Self.ollamaRunning]])
        let launcher = FakeLauncher(existing: [Self.ollamaApp])
        let center = LocalModelsCenter.forTests(probe: probe, launcher: launcher)
        // Nothing was checked yet: the center thinks nothing of Ollama, and Ollama is in fact running.
        #expect(await center.start("ollama"))
        #expect(launcher.started.isEmpty)
        #expect(center.status(for: "ollama")?.isRunning == true)
        #expect(center.statuses.map(\.id) == ["ollama"])
    }

    @Test func nothingIsStartedOnAPortSomethingElseHolds() async {
        let probe = FakeProbe(["ollama": [.otherProgram("nginx/1.31.8")]])
        let launcher = FakeLauncher(existing: [Self.ollamaApp])
        let center = LocalModelsCenter.forTests(probe: probe, launcher: launcher)
        #expect(await center.start("ollama") == false)
        #expect(launcher.started.isEmpty)
        #expect(center.startProblems["ollama"] == "Something else is using port 11434.")
        #expect(center.status(for: "ollama")?.state == .otherProgram("nginx/1.31.8"))
    }

    @Test func aFailedStartSaysWhy() async {
        let probe = FakeProbe(["lmstudio": [.refused]])
        let launcher = FakeLauncher(existing: [Self.lms])
        launcher.fail(with: .failed(path: Self.lms, status: 1, output: "Error: port 1234 is in use"))
        let center = LocalModelsCenter.forTests(probe: probe, launcher: launcher)
        #expect(await center.start("lmstudio") == false)
        #expect(center.startProblems["lmstudio"] == "LM Studio did not start. ~/.lmstudio/bin/lms ended with status 1: Error: port 1234 is in use")
        #expect(center.starting.isEmpty)
        // The next try starts clean.
        launcher.fail(with: nil)
        probe.set("lmstudio", .refused, .running(version: nil, models: [], defaultContext: nil))
        #expect(await center.start("lmstudio"))
        #expect(center.startProblems["lmstudio"] == nil)
    }

    @Test func aStartedServerThatNeverAnswersIsGivenUpAfterTwentySeconds() async {
        let probe = FakeProbe(["ollama": [.refused]])
        let launcher = FakeLauncher(existing: [Self.ollamaApp])
        let clock = LocalTestClock()
        let center = LocalModelsCenter.forTests(probe: probe, launcher: launcher, clock: clock)
        #expect(center.timing.startWaitSeconds == 20)
        let began = clock.now
        #expect(await center.start("ollama") == false)
        #expect(launcher.started.count == 1)
        #expect(probe.count("ollama") == 1 + 20)
        #expect(clock.slept == Array(repeating: .seconds(1), count: 19))
        #expect(clock.now.timeIntervalSince(began) == 19)
        #expect(center.startProblems["ollama"] == "Ollama did not answer after 20 seconds. Open Ollama.")
        #expect(center.status(for: "ollama")?.state == .notRunning)
        #expect(center.starting.isEmpty)
    }

    @Test func onlyAServerOnThisMacAtItsOwnPortCanBeStarted() async {
        let launcher = FakeLauncher(existing: [Self.ollamaApp, Self.lms])
        for root in ["http://192.168.1.20:11434", "http://127.0.0.1:11435", "http://studio.local:11434"] {
            let center = LocalModelsCenter.forTests(servers: [LocalServer(.ollama, root: URL(string: root)!)],
                                                    probe: FakeProbe(["ollama": [.refused]]), launcher: launcher)
            #expect(center.startMethod(for: "ollama") == nil, "\(root)")
            #expect(await center.start("ollama") == false, "\(root)")
            #expect(center.startProblems["ollama"] == "Open Ollama.", "\(root)")
        }
        #expect(launcher.started.isEmpty)
        // The same Mac under its other names is this Mac.
        for root in ["http://localhost:11434", "http://[::1]:11434", "http://0.0.0.0:11434"] {
            let center = LocalModelsCenter.forTests(servers: [LocalServer(.ollama, root: URL(string: root)!)],
                                                    probe: FakeProbe(["ollama": [.refused]]), launcher: launcher)
            #expect(center.startMethod(for: "ollama") == .openApp(path: Self.ollamaApp), "\(root)")
        }
        let unknown = LocalModelsCenter.forTests(probe: FakeProbe(), launcher: launcher)
        #expect(await unknown.start("vllm") == false)
        #expect(launcher.started.isEmpty)
    }

    @Test func aSecondStartOfTheSameServerDoesNothingWhileTheFirstRuns() async throws {
        let probe = FakeProbe(["ollama": [.refused, Self.ollamaRunning]])
        probe.hold()
        let launcher = FakeLauncher(existing: [Self.ollamaApp])
        let center = LocalModelsCenter.forTests(probe: probe, launcher: launcher)
        let first = Task { await center.start("ollama") }
        try await waitUntil("the start to begin") { center.starting == ["ollama"] && probe.count("ollama") == 1 }
        #expect(await center.start("ollama") == false)
        probe.release()
        #expect(await first.value)
        #expect(launcher.started.count == 1)
        #expect(center.starting.isEmpty)
    }
}

/// The known runtimes, as the app ships them.
@Suite struct LocalRuntimeTests {
    @Test func ollamaAndLMStudioAreKnownByTheEnginesProviderIDs() {
        #expect(LocalRuntime.known.map(\.id) == ["ollama", "lmstudio"])
        #expect(LocalRuntime.known.map(\.name) == ["Ollama", "LM Studio"])
        // The addresses the engine's own discovery uses.
        #expect(LocalRuntime.known.map(\.defaultAddress.absoluteString) == ["http://127.0.0.1:11434", "http://127.0.0.1:1234"])
        #expect(LocalRuntime.known.map(\.listing) == [.ollama, .lmStudio])
        #expect(LocalRuntime.known.allSatisfy { $0.foundByEngine })
        #expect(LocalRuntime.known(providerID: "lmstudio") == .lmStudio)
        #expect(LocalRuntime.known(providerID: "openai") == nil)
        #expect(LocalServer.defaults.map(\.id) == ["ollama", "lmstudio"])
        #expect(LocalServer.defaults.allSatisfy { $0.isOnThisMac && $0.root == $0.runtime.defaultAddress })
        #expect(LocalServer.defaults.map(\.port) == [11434, 1234])
    }

    @Test func everyStartMethodIsAlsoAnInstallPath() {
        for runtime in LocalRuntime.known {
            #expect(!runtime.startMethods.isEmpty, "\(runtime.name)")
            for method in runtime.startMethods {
                #expect(runtime.installPaths.contains(method.path), "\(runtime.name): \(method.path)")
            }
        }
        #expect(LocalRuntime.lmStudio.startMethods == [.command(path: "~/.lmstudio/bin/lms", arguments: ["server", "start"])])
    }

    @Test func aServersPathsKeepItsAddress() {
        let server = LocalServer(.ollama, root: URL(string: "http://192.168.1.20:8080/ollama/")!)
        #expect(server.url("/api/tags").absoluteString == "http://192.168.1.20:8080/ollama/api/tags")
        #expect(LocalServer(.lmStudio).url("/api/v1/models").absoluteString == "http://127.0.0.1:1234/api/v1/models")
        #expect(server.port == 8080)
        #expect(server.reach == .privateNetwork)
        #expect(!server.isOnThisMac)
        #expect(LocalServer(.ollama, root: URL(string: "https://ollama.example.com")!).reach == nil)
        #expect(LocalServer(.ollama, root: URL(string: "https://studio.local")!).port == 443)
    }

    #if os(macOS)
    @Test func theSystemLauncherReadsPathsUnderTheHomeFolder() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-launcher-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".lmstudio/bin"), withIntermediateDirectories: true)
        try Data().write(to: home.appendingPathComponent(".lmstudio/bin/lms"))
        var launcher = SystemLocalRuntimeLauncher()
        launcher.home = home.path
        #expect(launcher.expanded("~/.lmstudio/bin/lms") == home.path + "/.lmstudio/bin/lms")
        #expect(launcher.expanded("~") == home.path)
        #expect(launcher.expanded("/usr/local/bin/ollama") == "/usr/local/bin/ollama")
        #expect(launcher.expanded("~other/file") == "~other/file")
        #expect(launcher.exists("~/.lmstudio/bin/lms"))
        #expect(!launcher.exists("~/.lmstudio/bin/missing"))
        #expect(!launcher.exists("~/Applications/LM Studio.app"))
    }

    @Test func aCommandThatCannotRunOrFailsIsAnError() async throws {
        let launcher = SystemLocalRuntimeLauncher(commandTimeout: 20)
        let missing = "/nonexistent-\(UUID().uuidString)/lms"
        await #expect(throws: LocalRuntimeStartError.couldNotRun(path: missing)) {
            try await launcher.start(.command(path: missing, arguments: ["server", "start"]))
        }
        await #expect(throws: LocalRuntimeStartError.couldNotRun(path: missing)) {
            try await launcher.start(.server(path: missing, arguments: ["serve"]))
        }
        // A real command that ends with an error: its status and what it printed are passed on.
        do {
            try await launcher.start(.command(path: "/bin/sh", arguments: ["-c", "echo port taken; exit 3"]))
            Issue.record("a failing command did not throw")
        } catch let error as LocalRuntimeStartError {
            #expect(error == .failed(path: "/bin/sh", status: 3, output: "port taken"))
            #expect(error.localizedDescription == "/bin/sh ended with status 3: port taken")
        }
        try await launcher.start(.command(path: "/usr/bin/true", arguments: []))
    }
    #endif
}
