#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// Image generation against the real `opencode` binary and the mock model, at no cost. Runs only with
/// `ENSEMBLE_LIVE_TESTS=1`; the second test also needs `ENSEMBLE_AGENT_TOOLS_HELPER` (a built `ensemble-agent-tools`).
///
/// OpenCode's image call uses the server's base configuration, never a folder's own `opencode.json`, so the mock image
/// provider cannot come from a project file on the shared service. Each test starts a private `opencode serve` whose
/// user-level config is `tools/mock-llm/opencode.json.example` (the chat mock and the image mock), with a throwaway
/// home folder. The mock's log shows what OpenCode's `openai-compatible/images` package really sends.
struct ImageLiveHarness {
    let root: URL
    let project: URL
    let log: URL
    let mock: Process
    let server: PrivateOpenCodeServer
    let client: OpenCodeClient

    @MainActor
    static func start(script: JSONValue) async throws -> ImageLiveHarness {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: WorkspaceTrust.resolvedPath(fm.temporaryDirectory.path) ?? fm.temporaryDirectory.path)
        let root = base.appendingPathComponent("ens-image-live-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let project = root.appendingPathComponent("proj", isDirectory: true)
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        let scriptFile = root.appendingPathComponent("mock-script.json")
        try script.prettyJSONText.write(to: scriptFile, atomically: true, encoding: .utf8)
        let log = root.appendingPathComponent("mock-log.jsonl")
        let (mock, listening) = try await AgentToolsLive.start("/usr/bin/python3", [
            LiveConfig.repoRoot.appendingPathComponent("tools/mock-llm/mock_llm.py").path, "--port", "0",
            "--script", scriptFile.path, "--log", log.path,
        ]) { $0.contains("listening on") }
        guard let port = listening.split(separator: ":").last?.split(separator: "/").first else {
            mock.terminate()
            throw LiveTimeout(what: "the mock's port in \(listening)")
        }
        // The example config, as the server's own (base) configuration.
        let example = try String(contentsOf: LiveConfig.repoRoot.appendingPathComponent("tools/mock-llm/opencode.json.example"), encoding: .utf8)
        let userConfig = root.appendingPathComponent("user-opencode.json")
        try example.replacingOccurrences(of: "PORT", with: String(port)).write(to: userConfig, atomically: true, encoding: .utf8)
        let executable = try #require(EngineManager.locate(in: EngineManager.defaultSearchPaths()))
        let server = PrivateOpenCodeServer(configuration: .init(
            dataDirectory: root.appendingPathComponent("server"),
            extraEnvironment: ["OPENCODE_CONFIG": userConfig.path, "HOME": fakeHome.path,
                               "XDG_CACHE_HOME": NSHomeDirectory() + "/.cache", "XDG_CONFIG_HOME": fakeHome.path + "/.config"]))
        server.start(executable: executable)
        var waited = 0
        while server.client == nil, waited < 600 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        guard let client = server.client else {
            server.stop()
            mock.terminate()
            try? fm.removeItem(at: root)
            throw LiveTimeout(what: "the private server to start: \(server.status)")
        }
        return ImageLiveHarness(root: root, project: project, log: log, mock: mock, server: server, client: client)
    }

    @MainActor
    func stop() {
        server.stop()
        mock.terminate()
        try? FileManager.default.removeItem(at: root)
    }

    /// Every request the mock received, oldest first.
    func requests() -> [JSONValue] {
        let lines = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n") ?? []
        return lines.compactMap { line in line.data(using: .utf8).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) } }
    }

    /// The image requests among them.
    func imageRequests() -> [JSONValue] {
        requests().filter { $0["path"]?.stringValue?.contains("/images/generations") == true }
    }
}

@Suite("Image generation live", .serialized, .enabled(if: LiveConfig.enabled))
struct ImageGenerationLiveTests {
    static let mockImage = ModelRef(providerID: "mock-image", id: "mock-image-1")

    @MainActor
    @Test func openCodeListsTheImageModelAndMakesAPicture() async throws {
        let harness = try await ImageLiveHarness.start(script: ["default": ["text": "Mock reply.", "title": "Image live"]])
        defer { harness.stop() }

        // The image model is listed with `types=image` only, and counts as running on this Mac (a local address).
        let models = try await harness.client.imageModels()
        let listed = try #require(models.first { $0.ref == Self.mockImage }, "image models: \(models)")
        #expect(listed.name == "Mock Image 1" && listed.providerName == "Mock images")
        #expect(listed.billing == .local && listed.available && !listed.acceptsImages)
        let chat = try await harness.client.models()
        #expect(!chat.contains { $0.ref == Self.mockImage }, "the default list is chat models only")
        #expect(chat.contains { $0.ref == ModelRef(providerID: "mock", id: "mock-1") })

        // One stateless call gives the picture's bytes; saved under the session folder's rules it is a PNG on disk.
        let made = try await harness.client.generateImage(ImageGenerationRequest(model: Self.mockImage, prompt: "A red fox in snow",
                                                                                 aspect: "16:9", resolution: "1K"))
        let saved = try GeneratedImageFiles.save(made.data, requested: "art/fox.jpg", sessionFolder: harness.project.path,
                                                 rootSessionID: "live", prompt: "A red fox in snow", supportFolder: nil).get()
        #expect(saved.url.path == harness.project.path + "/art/fox.png")
        #expect(saved.format.name == "PNG" && saved.format.width == 8 && saved.format.height == 8)
        #expect(FileManager.default.fileExists(atPath: saved.url.path))

        // What OpenCode's image package sent to the provider.
        let sent = try #require(harness.imageRequests().first, "the mock saw: \(harness.requests())")
        print("IMAGE-LIVE what OpenCode sent to the mock: \(sent.prettyJSONText)")
        print("IMAGE-LIVE what OpenCode answered: mime \(made.mime), \(made.data.count) bytes, cost \(String(describing: made.costUSD)), tokens \(String(describing: made.inputTokens)) in \(String(describing: made.outputTokens)) out")
        #expect(sent["body"]?["model"] == "mock-image-1")
        #expect(sent["body"]?["prompt"] == "A red fox in snow")

        // A chat model asked for a picture is refused in words the tool can pass on.
        do {
            _ = try await harness.client.generateImage(ImageGenerationRequest(model: ModelRef(providerID: "mock", id: "mock-1"), prompt: "x"))
            Issue.record("a chat model made a picture")
        } catch let error as ImageGenerationError {
            print("IMAGE-LIVE a chat model asked for a picture: \(error)")
            #expect(error.needsAnotherModel || error.canRetry)
        }
        do {
            _ = try await harness.client.generateImage(ImageGenerationRequest(model: ModelRef(providerID: "nobody", id: "none"), prompt: "x"))
            Issue.record("an unknown model made a picture")
        } catch let error as ImageGenerationError {
            print("IMAGE-LIVE an unknown model asked for a picture: \(error)")
            #expect(error.needsAnotherModel)
        }
    }

    /// The whole path: the mock chat model calls `ensemble_generate_image` through the real OpenCode program and the
    /// real helper, Ensemble's coordinator sends the request to the routed image model, and a PNG lands in the project.
    @MainActor
    @Test(.enabled(if: AgentToolsLive.openCode))
    func aChatModelMakesAPictureThroughEnsemblesTool() async throws {
        let helper = try #require(AgentToolsLive.helper)
        let script: JSONValue = [
            "default": ["text": "Mock reply.", "title": "Image live"],
            "rules": [
                ["match": ["draw"], "tool": ["name": "ensemble_generate_image",
                                             "arguments": ["prompt": "A red fox in snow", "path": "art/fox.jpg", "aspect": "16:9"]],
                 "then": "Made it."],
            ],
        ]
        let harness = try await ImageLiveHarness.start(script: script)
        defer { harness.stop() }
        let client = harness.client
        let imageModels = try await client.imageModels()
        let route = try #require(imageModels.first { $0.ref == Self.mockImage })

        let app = AgentToolsTestApp()
        let coordinator = app.coordinator()
        var costs: [ImageCostRecord] = []
        coordinator.environment.imageRoute = {
            .route(ImageRoute(model: route.ref, name: route.name, providerName: route.providerName, billing: route.billing))
        }
        coordinator.environment.generateImage = { request in
            do { return .success(try await client.generateImage(request)) } catch let error as ImageGenerationError {
                return .failure(error)
            } catch { return .failure(.other(error.localizedDescription)) }
        }
        coordinator.environment.recordImageCost = { costs.append($0) }
        coordinator.environment.generatedImagesFolder = { nil }
        let server = AgentToolsServer()
        try server.start(host: coordinator, executable: helper, processes: SystemAgentToolsProcesses(helperPath: helper, team: .some(nil)))
        defer { server.stop() }
        client.setAgentTools(server)
        let session = try await client.createSession(directory: harness.project.path, model: ModelRef(providerID: "mock", id: "mock-1"),
                                                     agent: nil, permissionMode: .auto, parentID: nil)
        app.add(session.id, folder: session.directory, mode: .auto)

        try await client.prompt(session.id, text: "please draw a fox", files: [])
        let picture = harness.project.path + "/art/fox.png"
        let allowOpenCode = {
            for pending in (try? await client.pendingPermissions()) ?? [] where pending.sessionID == session.id {
                try? await client.replyPermission(sessionID: session.id, requestID: pending.id, decision: .once, message: nil)
            }
        }
        try await agentToolsWait("the picture at \(picture); cards \(coordinator.imageCards(for: session.id)); logs \(app.logs)", timeout: 180,
                                 { coordinator.imageCards(for: session.id).first?.status.isSettled == true }, whilePolling: allowOpenCode)

        // A model on this Mac runs without a card in Auto; the file is a real PNG inside the project.
        let card = try #require(coordinator.imageCards(for: session.id).first)
        #expect(card.status == .saved, "\(card.status)")
        #expect(card.path == picture && card.modelName == "Mock Image 1" && card.format == "PNG")
        let bytes = try Data(contentsOf: URL(fileURLWithPath: picture))
        #expect(try GeneratedImageFiles.check(bytes).get().width == 8)
        #expect(costs.count == 1 && costs.first?.rootSessionID == session.id)
        #expect(app.logs.contains { $0.0 == session.id && $0.1.contains("generate_image") })
        // The chat model got the saved path back as the tool's answer, and the image provider got the prompt.
        try await agentToolsWait("the tool answer to reach the model", timeout: 120, {
            ((try? String(contentsOf: harness.log, encoding: .utf8)) ?? "").contains("Saved image: ")
        })
        let sentToMock = (try? String(contentsOf: harness.log, encoding: .utf8)) ?? ""
        #expect(sentToMock.contains("ensemble_generate_image"))
        #expect(harness.imageRequests().count == 1)
        #expect(harness.imageRequests().first?["body"]?["prompt"] == "A red fox in snow")
        try? await client.deleteSession(session.id)
    }
}
#endif
