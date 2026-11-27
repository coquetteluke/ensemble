#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// The app side of the image tool, faked: sessions, the routed model, the engine's answer, caps and the ledger.
@MainActor
final class ImageToolApp {
    static let mock = ModelRef(providerID: "mock-image", id: "mock-image-1")

    var sessions: [String: AgentToolsEnvironment.Session] = [:]
    var trusted = true
    var route: ImageRouteAnswer = .route(ImageRoute(model: ImageToolApp.mock, name: "Mock Image 1", providerName: "Mock images", billing: .free))
    var requests: [ImageGenerationRequest] = []
    var answer: (ImageGenerationRequest) async -> Result<GeneratedImageData, ImageGenerationError> = { _ in
        .success(GeneratedImageData(data: TestPictures.png, mime: "image/png", costUSD: 0.04, inputTokens: 10, outputTokens: 20))
    }
    var cap: String?
    var costs: [ImageCostRecord] = []
    var perDay = 40
    var latestItem: String? = "item-9"
    var secondOpinion: (model: ModelRef, name: String)?
    var asked: [AskAgentRequest] = []
    /// Cards the coordinator reported as saved (`AgentToolsEnvironment.imageSaved`).
    var savedCards: [String] = []
    let root: URL
    let folder: String
    let support: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ens-image-tool-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("proj"), withIntermediateDirectories: true)
        let resolved = WorkspaceTrust.resolvedPath(root.path) ?? root.path
        folder = resolved + "/proj"
        support = URL(fileURLWithPath: resolved + "/support/Generated Images")
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func add(_ id: String, mode: PermissionMode = .ask, turn: String = "1", parent: String? = nil, model: ModelRef? = nil) {
        sessions[id] = AgentToolsEnvironment.Session(id: id, rootID: parent ?? id, directory: folder, model: model,
                                                     permissionMode: mode, archived: false, turn: turn)
    }

    func coordinator(images: GeneratedImageStore = GeneratedImageStore()) -> AgentToolsCoordinator {
        AgentToolsCoordinator(environment: AgentToolsEnvironment(
            session: { [unowned self] in sessions[$0] },
            browser: { _ in nil },
            isTrusted: { [unowned self] _ in trusted },
            knownFolders: { [unowned self] in [folder] },
            resolveModel: { asked, session in (session.model, "Test model", asked == nil) },
            showBrowser: { _ in },
            log: { _, _ in },
            startSession: { _, _ in "new" },
            send: { _, _ in },
            latestItemID: { [unowned self] _ in latestItem },
            askAgent: { [unowned self] request in
                asked.append(request)
                return .answered("Answer from \(request.modelName).")
            },
            imageRoute: { [unowned self] in route },
            generateImage: { [unowned self] request in
                requests.append(request)
                return await answer(request)
            },
            spendingRefusal: { [unowned self] _ in cap },
            recordImageCost: { [unowned self] in costs.append($0) },
            imagesPerDay: { [unowned self] in perDay },
            generatedImagesFolder: { [unowned self] in support },
            secondOpinionModel: { [unowned self] _ in secondOpinion },
            imageSaved: { [unowned self] in savedCards.append($0) }), images: images)
    }
}

@Suite struct GenerateImageParsingTests {
    @Test func theToolIsOfferedWithoutAModelArgument() throws {
        let tools = AgentToolsMCP.toolsList["tools"]?.arrayValue ?? []
        let tool = try #require(tools.first { $0["name"]?.stringValue == "generate_image" })
        let schema = try #require(tool["inputSchema"])
        #expect(Set(schema["properties"]?.objectValue?.keys.map { $0 } ?? []) == ["prompt", "path", "aspect", "resolution"])
        #expect(schema["required"] == ["prompt"])
        #expect(schema["additionalProperties"] == false)
        #expect(schema["properties"]?["resolution"]?["enum"] == ["1K", "2K", "4K"])
        // With an image model chosen, the description tells every agent to use it, because the user's chosen model
        // makes the picture.
        let routed = try #require((AgentToolsMCP.toolsList(imageRouteSet: true)["tools"]?.arrayValue ?? [])
            .first { $0["name"]?.stringValue == "generate_image" }?["description"]?.stringValue)
        #expect(routed.contains("whenever the user asks for an image or a picture"))
        #expect(routed.contains("instead of an image tool of your own"))
        #expect(routed.contains("whatever model you are"))
        #expect(routed.contains("At most 4 pictures per turn"))
        #expect(tool["annotations"]?["readOnlyHint"] == false && tool["annotations"]?["openWorldHint"] == true)
        #expect(!AgentToolName.generateImage.readsOnly && !AgentToolName.generateImage.isBrowser)
        #expect(AgentToolsMCP.instructions(imageRouteSet: true).contains("generate_image"))
        #expect(AgentToolsMCP.instructions(imageRouteSet: false).contains("generate_image"))
        #expect(AgentToolCallError.unknownTool("x").message.contains("generate_image"))
        // OpenCode lets it through to Ensemble's own card in every mode but Plan, where the default deny holds.
        #expect(PermissionRules.ensembleToolActions.contains("ensemble_generate_image"))
        #expect(!PermissionRules.planRuleset.contains { $0.action == "ensemble_generate_image" && $0.effect == "allow" })
    }

    @Test func argumentsAreCheckedAndCleaned() throws {
        let call = try AgentToolCall.parse(name: "generate_image", arguments: [
            "prompt": "  A red fox\u{202E}\nin snow ", "path": "assets/fox.png", "aspect": "16:9", "resolution": "2k",
            // An agent cannot choose the model: the argument is not part of the tool and is dropped.
            "model": "openai/gpt-image-2",
        ])
        #expect(call == .generateImage(GenerateImageInput(prompt: "A red fox\nin snow", path: "assets/fox.png", aspect: "16:9", resolution: "2K")))
        #expect(call.tool == .generateImage)
        #expect(call.summary == "Make an image: A red fox in snow")
        #expect(try AgentToolCall.parse(name: "generate_image", arguments: ["prompt": "x"]) == .generateImage(GenerateImageInput(prompt: "x")))
        let long = AgentToolCall.generateImage(GenerateImageInput(prompt: String(repeating: "word ", count: 100)))
        #expect(long.summary.count < 110)

        let bad: [JSONValue] = [
            [:], ["prompt": ""], ["prompt": 7], ["prompt": .string(String(repeating: "a", count: 4001))],
            ["prompt": "x", "aspect": "wide"], ["prompt": "x", "aspect": "16:0"], ["prompt": "x", "aspect": "1e3:1"],
            ["prompt": "x", "aspect": "-16:9"], ["prompt": "x", "aspect": "16:9:1"], ["prompt": "x", "resolution": "8K"],
            ["prompt": "x", "path": .string(String(repeating: "p", count: 1025))], "prompt",
        ]
        for arguments in bad {
            #expect(throws: AgentToolCallError.self, "\(arguments)") { try AgentToolCall.parse(name: "generate_image", arguments: arguments) }
        }
        for aspect in ["1:1", "16:9", "3:4", "2.39:1", "21:9"] { #expect(GenerateImageInput.isValidAspect(aspect), "\(aspect)") }
        for aspect in ["", "1", ":", "1:", "0:1", "100:1", "1.234:1", "a:b", "1 : 1", "+1:1"] { #expect(!GenerateImageInput.isValidAspect(aspect), "\(aspect)") }
    }

    @Test func enginesLetOnlyEnsemblesOwnImageToolThrough() {
        #expect(EnsembleToolPassThrough.isImageTool(claudeToolName: "mcp__ensemble__generate_image"))
        for name in ["mcp__ensemble__propose_session", "mcp__ensemble__browser_click", "mcp__other__generate_image",
                     "mcp__ensemble__generate_image_2", "generate_image", "Bash", "mcp__ensemble_evil__generate_image"] {
            #expect(!EnsembleToolPassThrough.isImageTool(claudeToolName: name), "\(name)")
        }
        // ACP: only the exact qualified name. A generic MCP call never counts, whatever its arguments say, and neither
        // does a near spelling (single underscores, dots, slashes, another case, a space).
        #expect(EnsembleToolPassThrough.isImageTool(acpName: "mcp__ensemble__generate_image"))
        for name in ["ensemble_generate_image", "mcp_ensemble_generate_image", "ensemble__generate_image", "ensemble.generate_image",
                     "ensemble/generate_image", "MCP__ENSEMBLE__GENERATE_IMAGE", "mcp__Ensemble__generate_image",
                     " mcp__ensemble__generate_image", "call_mcp_tool", "mcp_tool", "use_mcp_tool", "generate_image", "run_command"] {
            #expect(!EnsembleToolPassThrough.isImageTool(acpName: name), "\(name)")
        }
        #expect(!EnsembleToolPassThrough.isImageTool(acpName: nil))
    }
}

@MainActor
@Suite(.serialized) struct GenerateImageToolTests {
    /// A bridge that is not tied to one engine process (OpenCode, agy): "Always in this session" is not offered.
    static let caller = AgentToolsCaller(sessionID: "A", canUseSiteGrants: false)
    static func call(_ prompt: String = "A red fox in snow", path: String? = nil) -> AgentToolCall {
        .generateImage(GenerateImageInput(prompt: prompt, path: path, aspect: "16:9", resolution: "1K"))
    }

    /// Runs a call that asks, answers its card and returns the result.
    static func answering(_ coordinator: AgentToolsCoordinator, _ answer: ImageApprovalAnswer, call: AgentToolCall = call(),
                          caller: AgentToolsCaller = caller, session: String = "A") async throws -> AgentToolResult {
        async let result = coordinator.handle(call, caller: caller)
        try await waitUntil("the image card to ask") { coordinator.imageCards(for: session).contains { $0.status == .waitingForApproval } }
        let card = try #require(coordinator.imageCards(for: session).last { $0.status == .waitingForApproval })
        coordinator.answerImage(card.id, answer)
        return await result
    }

    @Test func withNoModelSetOneSentenceSaysWhereToSetIt() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .bypass)
        app.route = .notSet
        let coordinator = app.coordinator()
        let result = await coordinator.handle(Self.call(), caller: Self.caller)
        #expect(result.isError)
        #expect(result.text == "No image model is set. Tell the user to choose one in Settings, Models, Task routing.")
        #expect(app.requests.isEmpty)
        // A card offers the choice; asking again does not pile cards up.
        _ = await coordinator.handle(Self.call("Another"), caller: Self.caller)
        let cards = coordinator.imageCards(for: "A")
        #expect(cards.map(\.status) == [.needsModel])
        #expect(cards.first?.prompt == "Another" && cards.first?.anchorItemID == "item-9")

        // A chosen model that is gone is named.
        app.route = .unavailable(name: "Old Image Model")
        let gone = await coordinator.handle(Self.call(), caller: Self.caller)
        #expect(gone.isError && gone.text.hasPrefix("Old Image Model, the image model chosen in Ensemble, is no longer available."))
        #expect(coordinator.imageCards(for: "A").map(\.modelName) == ["Old Image Model"])

        // Once a model is chosen, the card's button makes the picture without a new tool call.
        app.route = .route(ImageRoute(model: ImageToolApp.mock, name: "Mock Image 1", providerName: "Mock images", billing: .free))
        await coordinator.retryImage(try #require(coordinator.imageCards(for: "A").first?.id))
        let made = try #require(coordinator.imageCards(for: "A").first)
        #expect(made.status == .saved && made.model == ImageToolApp.mock && made.modelName == "Mock Image 1")
        #expect(FileManager.default.fileExists(atPath: try #require(made.path)))
    }

    @Test func planMakesNoFiles() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .plan)
        let coordinator = app.coordinator()
        let result = await coordinator.handle(Self.call(path: "fox.png"), caller: Self.caller)
        #expect(result.isError && result.text == ImageGenerationPolicy.planRefusal)
        // A subagent in Plan under a looser session is refused too, and so is a looser subagent under a Plan session.
        app.add("A", mode: .bypass)
        app.add("child", mode: .plan, parent: "A")
        #expect(await coordinator.handle(Self.call(), caller: AgentToolsCaller(sessionID: "child")).text == ImageGenerationPolicy.planRefusal)
        app.add("A", mode: .plan)
        app.add("child", mode: .bypass, parent: "A")
        #expect(await coordinator.handle(Self.call(), caller: AgentToolsCaller(sessionID: "child")).text == ImageGenerationPolicy.planRefusal)
        // Plan comes before everything else: with no model chosen there is still no card and no word about settings.
        app.route = .notSet
        #expect(await coordinator.handle(Self.call(), caller: Self.caller).text == ImageGenerationPolicy.planRefusal)
        #expect(app.requests.isEmpty && coordinator.imageCards(for: "A").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: app.folder + "/fox.png"))
    }

    @Test func askModeShowsACardAndSavesThePictureWhenAllowed() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .ask)
        app.route = .route(ImageRoute(model: ImageToolApp.mock, name: "Mock Image 1", providerName: "Mock images", billing: .apiKey))
        let coordinator = app.coordinator()
        async let pending = coordinator.handle(Self.call(path: "assets/fox.jpg"), caller: Self.caller)
        try await waitUntil("the card") { coordinator.imageCards(for: "A").first?.status == .waitingForApproval }
        // The card says what the user is allowing: the model, where the prompt goes, who pays, where it is saved.
        let asking = try #require(coordinator.imageCards(for: "A").first)
        #expect(asking.prompt == "A red fox in snow" && asking.modelName == "Mock Image 1" && asking.providerName == "Mock images")
        #expect(asking.priceNote == "Billed to your Mock images key")
        #expect(asking.destination == app.folder + "/assets/fox.png")
        #expect(asking.anchorItemID == "item-9" && asking.sessionID == "A")
        // This bridge is not tied to one engine process, so "Always" is not offered.
        #expect(!asking.allowsAlways && asking.alwaysNote == GeneratedImage.claudeOnlyNote)
        #expect(app.requests.isEmpty, "nothing is sent before the answer")

        coordinator.answerImage(asking.id, .once)
        let result = await pending
        #expect(!result.isError)
        let path = app.folder + "/assets/fox.png"
        let size = GeneratedImageFiles.sizeText(TestPictures.png.count)
        #expect(result.text == "Saved image: \(path) (PNG, \(size)). Model: Mock Image 1. Cost: $0.04. The user sees it in the conversation.")
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == TestPictures.png)
        #expect(app.requests == [ImageGenerationRequest(model: ImageToolApp.mock, prompt: "A red fox in snow", aspect: "16:9", resolution: "1K")])
        let saved = try #require(coordinator.imageCards(for: "A").first)
        #expect(saved.id == asking.id && saved.status == .saved && saved.path == path && saved.format == "PNG")
        #expect(saved.byteCount == TestPictures.png.count && saved.costUSD == 0.04 && saved.sentToProvider)
        // The cost is booked under the session, on the image model.
        #expect(app.costs == [ImageCostRecord(model: ImageToolApp.mock, billing: .apiKey, rootSessionID: "A", costUSD: 0.04,
                                              inputTokens: 10, outputTokens: 20)])
        // The next picture asks again.
        let second = try await Self.answering(coordinator, .once, call: Self.call(path: "assets/fox.jpg"))
        #expect(second.text.contains(app.folder + "/assets/fox-2.png"))
    }

    @Test func aDeniedOrUnansweredCardMakesNothing() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .acceptEdits)
        app.perDay = 1
        let coordinator = app.coordinator()
        let denied = try await Self.answering(coordinator, .deny)
        #expect(denied.isError && denied.text == "The user did not allow this picture.")
        #expect(coordinator.imageCards(for: "A").map(\.status) == [.denied])
        // Nobody answers: denied when the card's time is up.
        coordinator.permissionTimeout = .milliseconds(40)
        let timedOut = await coordinator.handle(Self.call(), caller: Self.caller)
        #expect(timedOut.isError && timedOut.text == "The user did not allow this picture.")
        #expect(coordinator.imageCards(for: "A").map(\.status) == [.denied, .denied])
        #expect(app.requests.isEmpty && app.costs.isEmpty)
        // Neither used any of the allowance: with one picture a day, the next one still runs.
        coordinator.permissionTimeout = .seconds(300)
        #expect(try await Self.answering(coordinator, .once).isError == false)
        // An archived or deleted session's waiting card is denied.
        app.perDay = 40
        async let pending = coordinator.handle(Self.call(), caller: Self.caller)
        try await waitUntil("the card") { coordinator.imageCards(for: "A").last?.status == .waitingForApproval }
        coordinator.forget("A")
        #expect(await pending.isError)
        #expect(coordinator.imageCards(for: "A").last?.status == .denied)
    }

    @Test func alwaysInThisSessionNeedsATiedBridgeAndATrustedFolder() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .ask)
        let coordinator = app.coordinator()
        let tied = AgentToolsCaller(sessionID: "A", canUseSiteGrants: true)
        // A bridge that is not tied to its engine process: "always" counts as once, and the next call asks again.
        _ = try await Self.answering(coordinator, .always)
        _ = try await Self.answering(coordinator, .once)
        #expect(app.requests.count == 2)

        // A tied bridge in a trusted folder: offered, and then nothing asks.
        async let pending = coordinator.handle(Self.call(), caller: tied)
        try await waitUntil("the card") { coordinator.imageCards(for: "A").last?.status == .waitingForApproval }
        let card = try #require(coordinator.imageCards(for: "A").last)
        #expect(card.allowsAlways && card.alwaysNote == nil)
        coordinator.answerImage(card.id, .always)
        #expect(await pending.isError == false)
        let free = await coordinator.handle(Self.call(), caller: tied)
        #expect(!free.isError && coordinator.imageCards(for: "A").allSatisfy { $0.status == .saved })
        // The same session through a bridge that is not tied still asks.
        app.add("A", mode: .ask, turn: "2")
        #expect(try await Self.answering(coordinator, .once).isError == false)
        // The folder stops being trusted: the grant no longer counts, and "always" is not offered.
        app.trusted = false
        async let untrusted = coordinator.handle(Self.call(), caller: tied)
        try await waitUntil("the card") { coordinator.imageCards(for: "A").last?.status == .waitingForApproval }
        let asked = try #require(coordinator.imageCards(for: "A").last)
        #expect(!asked.allowsAlways && asked.alwaysNote == GeneratedImage.untrustedNote)
        coordinator.answerImage(asked.id, .deny)
        _ = await untrusted
        // Archiving the session forgets its "always".
        app.trusted = true
        coordinator.forget("A")
        #expect(try await Self.answering(coordinator, .once, caller: tied).isError == false)
    }

    @Test func autoRunsModelsThatCostNothingExtraAndAsksForApiKeys() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .auto)
        let coordinator = app.coordinator()
        for billing in [ModelBilling.free, .local, .subscription] {
            app.route = .route(ImageRoute(model: ImageToolApp.mock, name: "Mock Image 1", providerName: "Mock images", billing: billing))
            let result = await coordinator.handle(Self.call(), caller: Self.caller)
            #expect(!result.isError, "\(billing)")
        }
        #expect(coordinator.imageCards(for: "A").map(\.status) == [.saved, .saved, .saved])
        app.route = .route(ImageRoute(model: ImageToolApp.mock, name: "Mock Image 1", providerName: "Mock images", billing: .apiKey))
        #expect(try await Self.answering(coordinator, .once).isError == false)
        // Bypass runs a key-billed model without asking. Saved without a path: Ensemble's own folder, by session.
        app.add("A", mode: .bypass, turn: "2")
        let bypass = await coordinator.handle(.generateImage(GenerateImageInput(prompt: "A red fox")), caller: Self.caller)
        #expect(!bypass.isError)
        let last = try #require(coordinator.imageCards(for: "A").last?.path)
        #expect(last.hasPrefix(app.support.path + "/A/") && last.hasSuffix("-a-red-fox.png"))
        // No aspect or resolution was asked for, so none is sent.
        #expect(app.requests.last == ImageGenerationRequest(model: ImageToolApp.mock, prompt: "A red fox"))
    }

    @Test func picturesAreLimitedPerTurnAndPerDayAndStopAtTheSpendingCap() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .bypass)
        app.add("child", mode: .bypass, parent: "A")
        let coordinator = app.coordinator()
        var refused: [Bool] = []
        // A subagent's pictures count toward its top-level session's turn.
        for index in 1...5 {
            let caller = AgentToolsCaller(sessionID: index.isMultiple(of: 2) ? "child" : "A")
            refused.append(await coordinator.handle(Self.call(), caller: caller).isError)
        }
        #expect(refused == [false, false, false, false, true])
        #expect(app.requests.count == 4)
        #expect(coordinator.imageCards(for: "A").count == 4 && coordinator.imageCards(for: "child").isEmpty)
        #expect(app.costs.allSatisfy { $0.rootSessionID == "A" })
        let fifth = await coordinator.handle(Self.call(), caller: Self.caller)
        #expect(fifth.text == ImageGenerationLimiter.Refusal.turn(limit: 4).message)
        // The user's next message starts a new allowance; the day's limit still holds.
        app.add("A", mode: .bypass, turn: "2")
        app.perDay = 5
        #expect(await coordinator.handle(Self.call(), caller: Self.caller).isError == false)
        let overDay = await coordinator.handle(Self.call(), caller: Self.caller)
        #expect(overDay.isError && overDay.text == ImageGenerationLimiter.Refusal.day(limit: 5).message)
        #expect(app.requests.count == 5)

        // The day's count survives a relaunch: it is read from the saved cards.
        let relaunched = app.coordinator(images: coordinator.images)
        #expect(await relaunched.handle(Self.call(), caller: Self.caller).text == ImageGenerationLimiter.Refusal.day(limit: 5).message)
        // A new day starts at nothing.
        relaunched.now = { Date().addingTimeInterval(2 * 86_400) }
        #expect(await relaunched.handle(Self.call(), caller: Self.caller).isError == false)

        // The provider reached its daily spending cap: nothing is sent, and the card says why.
        app.perDay = 40
        app.cap = "Mock images reached its daily spending cap: $5.00 of $5.00 spent today."
        let before = app.requests.count
        let capped = await relaunched.handle(Self.call(), caller: Self.caller)
        #expect(capped.isError && capped.text == "Mock images reached its daily spending cap: $5.00 of $5.00 spent today. No picture was made.")
        #expect(app.requests.count == before)
        #expect(relaunched.imageCards(for: "A").last?.status == .failed("Mock images reached its daily spending cap: $5.00 of $5.00 spent today."))
    }

    @Test func aBadPathIsRefusedBeforeAnyoneIsAsked() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .ask)
        let coordinator = app.coordinator()
        for path in ["../outside.png", "/etc/hosts.png", ".git/hooks/fox.png", "Makefile", "~/fox.png"] {
            let result = await coordinator.handle(Self.call(path: path), caller: Self.caller)
            #expect(result.isError, "\(path)")
        }
        #expect(coordinator.imageCards(for: "A").isEmpty && app.requests.isEmpty)
        let hidden = await coordinator.handle(Self.call(path: ".env"), caller: Self.caller)
        #expect(hidden.text.contains("hidden files or folders"))
    }

    /// A card that had no model checked nothing else. Choosing a model for it must not pay for a picture that cannot
    /// be saved where the agent asked: the path is checked first, as for a new call.
    @Test func choosingAModelForACardChecksItsPathBeforeAnythingIsSent() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .bypass)
        app.route = .notSet
        let coordinator = app.coordinator()
        _ = await coordinator.handle(Self.call(path: "../outside.png"), caller: Self.caller)
        let card = try #require(coordinator.imageCards(for: "A").first)
        #expect(card.status == .needsModel)

        app.route = .route(ImageRoute(model: ImageToolApp.mock, name: "Mock Image 1", providerName: "Mock images", billing: .apiKey))
        await coordinator.retryImage(card.id)
        #expect(app.requests.isEmpty && app.costs.isEmpty)
        #expect(coordinator.imageCards(for: "A").first?.status == .failed(GeneratedImagePathProblem.outside("../outside.png").message))
        #expect(coordinator.imageCards(for: "A").first?.sentToProvider == false)

        // A good path still makes the picture on the same card.
        _ = await coordinator.handle(Self.call("An owl", path: "owl.png"), caller: Self.caller)
        #expect(app.requests.count == 1)
    }

    @Test func failuresSayWhatToDoAndTryAgainRunsTheSameRequest() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .bypass)
        let coordinator = app.coordinator()
        // The chosen model cannot make pictures: the card offers another model.
        app.answer = { _ in .failure(.cannotMakeImages("gpt-5 does not generate images")) }
        let cannot = await coordinator.handle(Self.call(path: "a.png"), caller: Self.caller)
        #expect(cannot.isError && cannot.text == "Mock Image 1 cannot make images. gpt-5 does not generate images")
        var card = try #require(coordinator.imageCards(for: "A").last)
        #expect(card.status == .failed("Mock Image 1 cannot make images. gpt-5 does not generate images") && card.needsAnotherModel && !card.canRetry)
        // The provider failed: the card offers to try again, and trying again makes the picture on the same card.
        app.answer = { _ in .failure(.provider("Rate limit reached")) }
        let failed = await coordinator.handle(Self.call(path: "b.png"), caller: Self.caller)
        #expect(failed.isError && failed.text == "Rate limit reached")
        card = try #require(coordinator.imageCards(for: "A").last)
        #expect(card.status == .failed("Rate limit reached") && card.canRetry && !card.needsAnotherModel && card.path == nil)
        #expect(app.costs.isEmpty)
        app.answer = { _ in .success(GeneratedImageData(data: TestPictures.jpeg, mime: "image/png")) }
        await coordinator.retryImage(card.id)
        let retried = try #require(coordinator.imageCards(for: "A").last)
        // The bytes are a JPEG whatever the engine called them.
        #expect(retried.id == card.id && retried.status == .saved && retried.path == app.folder + "/b.jpg" && retried.format == "JPEG")
        #expect(retried.costUSD == nil && !retried.canRetry)
        #expect(app.requests.count == 3 && app.requests[1] == app.requests[2])
        // A saved card is not made twice.
        await coordinator.retryImage(card.id)
        #expect(app.requests.count == 3)

        // Bytes that are not a picture are never written, but the provider was still paid.
        app.answer = { _ in .success(GeneratedImageData(data: Data("<html>".utf8), mime: "image/png", costUSD: 0.02)) }
        let junk = await coordinator.handle(Self.call(path: "c.png"), caller: Self.caller)
        #expect(junk.isError && junk.text == ImageGenerationError.notAPicture.message)
        #expect(!FileManager.default.fileExists(atPath: app.folder + "/c.png"))
        #expect(app.costs.map(\.costUSD) == [0, 0.02])
        // The fifth request this turn (retries count) is refused by the limit, on the card too.
        app.answer = { _ in .failure(.provider("down")) }
        _ = await coordinator.handle(Self.call(), caller: Self.caller)
        let last = try #require(coordinator.imageCards(for: "A").last)
        await coordinator.retryImage(last.id)
        #expect(coordinator.imageCards(for: "A").last?.status == .failed(ImageGenerationLimiter.Refusal.turn(limit: 4).message))
        // Dismissing takes the card away and leaves the file.
        coordinator.dismissImage(retried.id)
        #expect(!coordinator.imageCards(for: "A").contains { $0.id == retried.id })
        #expect(FileManager.default.fileExists(atPath: app.folder + "/b.jpg"))
    }

    @Test func aModelThatNeverAnswersFailsClearly() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .bypass)
        let coordinator = app.coordinator()
        coordinator.imageTimeout = .milliseconds(60)
        let gate = TestGate()
        app.answer = { _ in
            await gate.wait()
            return .failure(.cancelled)
        }
        let result = await coordinator.handle(Self.call(), caller: Self.caller)
        gate.open()
        #expect(result.isError && result.text == "The image model did not answer within 0 seconds.")
        let card = try #require(coordinator.imageCards(for: "A").last)
        #expect(card.canRetry && card.sentToProvider)
        if case .failed = card.status {} else { Issue.record("the card should have failed, not \(card.status)") }
    }

    @Test func askAgentUsesTheSecondOpinionModelWhenNoneIsNamed() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        let own = ModelRef(providerID: "claude-code", id: "claude-opus", variant: "high")
        let gemini = ModelRef(providerID: "antigravity", id: "gemini-3-pro")
        app.add("A", mode: .ask, model: own)
        let coordinator = app.coordinator()
        // Nothing routed and no model list: there is nobody else to ask.
        let nobody = await coordinator.handle(.askAgent(AskAgentInput(model: "", question: "Is this right?")), caller: Self.caller)
        #expect(nobody.isError && nobody.text == "No other model is available to ask.")
        // Routed: an empty model, or "default", asks it.
        app.secondOpinion = (gemini, "Gemini 3 Pro")
        for name in ["", "default", " Default "] {
            let answer = await coordinator.handle(.askAgent(AskAgentInput(model: name, question: "Is this right?")), caller: Self.caller)
            #expect(answer.text == "Answer from Gemini 3 Pro.", "\(name)")
        }
        #expect(app.asked.map(\.model) == [gemini, gemini, gemini])
        // The routed model is the session's own (under another effort): it is not asked for a second opinion of itself.
        app.secondOpinion = (ModelRef(providerID: "claude-code", id: "claude-opus"), "Claude Opus")
        #expect(await coordinator.handle(.askAgent(AskAgentInput(model: "", question: "x")), caller: Self.caller).isError)
        // The asked model's provider is over its spending cap: the helper does not run.
        app.secondOpinion = (gemini, "Gemini 3 Pro")
        app.cap = "OpenAI reached its daily spending cap."
        let capped = await coordinator.handle(.askAgent(AskAgentInput(model: "", question: "x")), caller: Self.caller)
        #expect(capped.isError && capped.text == "OpenAI reached its daily spending cap.")
        #expect(app.asked.count == 3)
        // The parser takes a call without a model.
        #expect(try AgentToolCall.parse(name: "ask_agent", arguments: ["question": "Is this right?"])
                == .askAgent(AskAgentInput(model: "", question: "Is this right?")))
        #expect(AgentToolCall.askAgent(AskAgentInput(model: "", question: "q")).summary == "Ask the second opinion model")
    }
}
#endif
