#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// The mock model posing as a local runtime (`tools/mock-llm/mock_llm.py --flavor`), on a free loopback port.
final class MockRuntime: @unchecked Sendable {
    let port: Int
    let folder: URL
    private let process: Process

    var root: URL { URL(string: "http://127.0.0.1:\(port)")! }
    /// Every POST the mock received, one JSON object per line.
    var log: String { (try? String(contentsOf: folder.appendingPathComponent("requests.jsonl"), encoding: .utf8)) ?? "" }

    private init(port: Int, folder: URL, process: Process) {
        self.port = port
        self.folder = folder
        self.process = process
    }

    /// - Parameters:
    ///   - port: a port to listen on, or nil for a free one.
    ///   - script: the mock's reply script as JSON text (`tools/mock-llm/mock_llm.py`), or nil for its default reply.
    static func start(flavor: String, port: Int? = nil, script: String? = nil) async throws -> MockRuntime {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-mock-runtime-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let portFile = folder.appendingPathComponent("port")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        var arguments = [LiveConfig.repoRoot.appendingPathComponent("tools/mock-llm/mock_llm.py").path, "--flavor", flavor,
                         "--port", String(port ?? 0), "--port-file", portFile.path,
                         "--log", folder.appendingPathComponent("requests.jsonl").path]
        if let script {
            let file = folder.appendingPathComponent("script.json")
            try script.write(to: file, atomically: true, encoding: .utf8)
            arguments += ["--script", file.path]
        }
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        var found: Int?
        do {
            try await pollUntil("the \(flavor) mock to listen") {
                found = (try? String(contentsOf: portFile, encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                return found != nil || !process.isRunning
            }
        } catch {
            process.terminate()
            throw error
        }
        guard let found else {
            try? FileManager.default.removeItem(at: folder)
            throw WaitTimeout(description: "The \(flavor) mock ended before it listened.")
        }
        return MockRuntime(port: found, folder: folder, process: process)
    }

    /// The bodies of the requests the mock received on `path`, in order.
    func bodies(_ path: String) -> [JSONValue] {
        log.split(separator: "\n").compactMap { line -> JSONValue? in
            guard let entry = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)), entry["path"]?.stringValue == path else { return nil }
            return entry["body"]
        }
    }

    func stop() {
        if process.isRunning { process.terminate() }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// The probe against the mock's flavors over real HTTP: what the stubs in `LocalRuntimeProbeTests` promise, on a socket.
@Suite(.serialized) struct LocalRuntimeMockTests {
    @Test func readsTheOllamaFlavor() async throws {
        let mock = try await MockRuntime.start(flavor: "ollama")
        defer { mock.stop() }
        let probe = LocalRuntimeProbe(timeout: 10)
        let answer = await probe.answer(from: LocalServer(.ollama, root: mock.root))
        guard case .running(let version, let models, let defaultContext) = answer else {
            Issue.record("not running: \(answer)")
            return
        }
        #expect(version == "0.40.17")
        #expect(defaultContext == nil)
        // The mock answers with the same captures, so the same three models come out.
        #expect(models == [.coder7b, .coder3bBase, .coder7bBase])
        // Each model was asked about once, by its whole id.
        let shown = mock.log.split(separator: "\n").filter { $0.contains(#""/api/show""#) }
        #expect(shown.count == 3)
        for id in ["qwen2.5-coder:7b", "qwen2.5-coder:3b-base", "qwen2.5-coder:7b-base"] {
            #expect(shown.contains { $0.contains(#""model": "\#(id)""#) }, "\(id)")
        }
        // The second look asks about nothing again: the digests did not change.
        _ = await probe.answer(from: LocalServer(.ollama, root: mock.root))
        #expect(mock.log.split(separator: "\n").filter { $0.contains(#""/api/show""#) }.count == 3)
    }

    @Test func readsTheLMStudioFlavor() async throws {
        let mock = try await MockRuntime.start(flavor: "lmstudio")
        defer { mock.stop() }
        let answer = await LocalRuntimeProbe(timeout: 10).answer(from: LocalServer(.lmStudio, root: mock.root))
        let models = try #require(answer.models, "not running: \(answer)")
        #expect(models.map(\.modelID) == ["qwen2-vl-7b-instruct", "meta-llama-3.1-8b-instruct", "text-embedding-nomic-embed-text-v1.5"])
        #expect(models.map(\.name) == ["Qwen2 VL 7B Instruct", "Meta Llama 3.1 8B Instruct", "Nomic Embed Text v1.5"])
        #expect(models.map(\.tools) == [.no, .yes, .unknown])
        #expect(models.map(\.vision) == [.yes, .no, .unknown])
        #expect(models.map(\.isChatModel) == [true, true, false])
        #expect(models.map(\.quantization) == ["4bit", "Q4_K_M", "Q4_0"])
        #expect(models.map(\.format) == ["mlx", "gguf", "gguf"])
        #expect(models.map(\.trainedContext) == [32768, 131_072, 2048])
        #expect(models.map(\.sizeBytes) == [4_680_000_000, 4_920_000_000, 84_000_000])
        #expect(models.allSatisfy { !$0.loaded && $0.runningContext == nil && $0.serverID == "lmstudio" })
    }

    @Test func eachFlavorIsOnlyItself() async throws {
        let ollama = try await MockRuntime.start(flavor: "ollama")
        defer { ollama.stop() }
        let lmStudio = try await MockRuntime.start(flavor: "lmstudio")
        defer { lmStudio.stop() }
        let plain = try await MockRuntime.start(flavor: "openai")
        defer { plain.stop() }
        let probe = LocalRuntimeProbe(timeout: 10)

        // A program on the other's port answers, and is not taken for it. It is named by what it calls itself.
        for (runtime, mock) in [(LocalRuntime.lmStudio, ollama), (.ollama, lmStudio), (.ollama, plain), (.lmStudio, plain)] {
            let answer = await probe.answer(from: LocalServer(runtime, root: mock.root))
            guard case .otherProgram(let name) = answer else {
                Issue.record("\(runtime.name) was found on another program's port: \(answer)")
                continue
            }
            // The mock's `Server` header.
            #expect(name?.hasPrefix("MockLLM/1.0") == true, "\(name ?? "nil")")
        }

        // All three do have the OpenAI-compatible list, which is all a plain server gives.
        let generic = LocalRuntime(id: "mock", name: "Mock", defaultAddress: plain.root, listing: .openAICompatible)
        #expect(await probe.answer(from: LocalServer(generic, root: plain.root)).models?.map(\.modelID) == ["mock-1"])
        #expect(await probe.answer(from: LocalServer(generic, root: ollama.root)).models?.map(\.modelID)
            == ["qwen2.5-coder:7b", "qwen2.5-coder:3b-base", "qwen2.5-coder:7b-base"])
        #expect(await probe.answer(from: LocalServer(generic, root: lmStudio.root)).models?.count == 3)
    }

    @Test func aRuntimeThatStopsIsRefused() async throws {
        let mock = try await MockRuntime.start(flavor: "ollama")
        let server = LocalServer(.ollama, root: mock.root)
        let probe = LocalRuntimeProbe(timeout: 10)
        #expect(await probe.answer(from: server).models?.count == 3)
        mock.stop()
        try await pollUntil("the stopped mock to refuse connections") { await probe.answer(from: server) == .refused }
    }
}
#endif
