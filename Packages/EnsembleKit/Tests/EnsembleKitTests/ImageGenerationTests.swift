import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import EnsembleKit

/// Small real pictures for tests, made in memory.
enum TestPictures {
    static func make(_ type: String, width: Int = 8, height: Int = 6) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static let png = make("public.png")
    static let jpeg = make("public.jpeg")
    static let tiff = make("public.tiff")
}

@Suite struct GeneratedImageFilesTests {
    /// A session folder with every link resolved, and a second folder outside it.
    static func folders() throws -> (session: String, outside: String, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ens-images-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("proj/assets"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("elsewhere"), withIntermediateDirectories: true)
        let resolved = WorkspaceTrust.resolvedPath(root.path) ?? root.path
        return (resolved + "/proj", resolved + "/elsewhere", root)
    }

    static func place(_ path: String?, in folder: String, support: URL? = nil, ext: String = "png", prompt: String = "A red fox, in snow!")
        -> Result<URL, GeneratedImagePathProblem> {
        GeneratedImageFiles.destination(requested: path, sessionFolder: folder, rootSessionID: "ses_1", prompt: prompt,
                                        fileExtension: ext, supportFolder: support,
                                        now: Date(timeIntervalSince1970: 1_800_000_000), calendar: Calendar(identifier: .gregorian))
    }

    @Test func aPathStaysInsideTheSessionFolder() throws {
        let (session, outside, root) = try Self.folders()
        defer { try? FileManager.default.removeItem(at: root) }
        // Relative, absolute inside, and a folder that does not exist yet.
        #expect(try Self.place("hero.png", in: session).get().path == session + "/hero.png")
        #expect(try Self.place(session + "/assets/hero.png", in: session).get().path == session + "/assets/hero.png")
        #expect(try Self.place("new/deep/hero", in: session).get().path == session + "/new/deep/hero.png")
        // The extension follows the picture's real format, whatever the agent wrote.
        #expect(try Self.place("hero.png", in: session, ext: "jpg").get().lastPathComponent == "hero.jpg")
        #expect(try Self.place("hero.final.webp", in: session, ext: "png").get().lastPathComponent == "hero.final.png")
        // A folder gets a name from the time and the prompt.
        let named = try Self.place("assets", in: session).get()
        #expect(named.deletingLastPathComponent().path == session + "/assets")
        #expect(named.lastPathComponent.hasSuffix("-a-red-fox-in-snow.png"))
        #expect(try Self.place("fresh/", in: session).get().deletingLastPathComponent().path == session + "/fresh")

        // Outside: absolute, climbing out, the home shortcut, the folder itself as a file name is fine but its parent is not.
        for path in [outside + "/x.png", "../elsewhere/x.png", "/etc/x.png", "~/x.png", "assets/../../x.png", "/x.png"] {
            guard case .failure(.outside) = Self.place(path, in: session) else {
                Issue.record("\(path) should be outside")
                continue
            }
        }
        // A missing session folder is not a place to save.
        guard case .failure(.noSessionFolder) = Self.place("x.png", in: session + "/missing") else {
            Issue.record("a missing session folder was accepted")
            return
        }
    }

    @Test func linksAreResolvedBeforeTheCheck() throws {
        let (session, outside, root) = try Self.folders()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: session + "/out", withDestinationPath: outside)
        try fm.createSymbolicLink(atPath: session + "/in", withDestinationPath: session + "/assets")
        try fm.createSymbolicLink(atPath: session + "/dangling", withDestinationPath: outside + "/nowhere")
        try fm.createDirectory(atPath: session + "/.git/hooks", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: session + "/hooks", withDestinationPath: session + "/.git/hooks")
        // A link that leaves the folder is refused; one that stays inside is followed to the real place.
        guard case .failure(.outside) = Self.place("out/x.png", in: session) else {
            Issue.record("a link out of the folder was followed")
            return
        }
        #expect(try Self.place("in/x.png", in: session).get().path == session + "/assets/x.png")
        // A link that points nowhere would create its target wherever that is.
        guard case .failure(.outside) = Self.place("dangling/x.png", in: session) else {
            Issue.record("a dangling link was followed")
            return
        }
        // A plain name that leads into a hidden folder is still hidden.
        guard case .failure(.hidden) = Self.place("hooks/x.png", in: session) else {
            Issue.record("a link into .git was followed")
            return
        }
        // A dangling link in the place of the file itself is never written through.
        try fm.createSymbolicLink(atPath: session + "/taken.png", withDestinationPath: outside + "/target.png")
        #expect(try Self.place("taken.png", in: session).get().lastPathComponent == "taken-2.png")
    }

    @Test func hiddenAndProtectedNamesAreRefused() throws {
        let (session, _, root) = try Self.folders()
        defer { try? FileManager.default.removeItem(at: root) }
        for path in [".git/x.png", ".env", "assets/.hidden/x.png", ".github/workflows/x.png", "a/.b", "zero\u{200C}width.png", ".png"] {
            guard case .failure(.hidden) = Self.place(path, in: session) else {
                Issue.record("\(path) should be refused as hidden")
                continue
            }
        }
        for path in ["Makefile", "package.json", "assets/PACKAGE.JSON", "Package.swift", "CLAUDE.md", "agents.md", "project.yml",
                     "build.gradle.kts", "x.xcconfig"] {
            guard case .failure(.protected) = Self.place(path, in: session) else {
                Issue.record("\(path) should be refused as protected")
                continue
            }
        }
        // Ordinary names next to them are fine.
        #expect(try Self.place("makefile-diagram.png", in: session).get().lastPathComponent == "makefile-diagram.png")
        #expect(try Self.place("docs/package.png", in: session).get().lastPathComponent == "package.png")
    }

    @Test func anExistingFileIsNeverOverwritten() throws {
        let (session, _, root) = try Self.folders()
        defer { try? FileManager.default.removeItem(at: root) }
        let png = TestPictures.png
        let first = try GeneratedImageFiles.save(png, requested: "hero.png", sessionFolder: session, rootSessionID: "s", prompt: "p",
                                                 supportFolder: nil).get()
        #expect(first.url.path == session + "/hero.png")
        #expect(first.format == GeneratedImageFormat(mime: "image/png", fileExtension: "png", name: "PNG", width: 8, height: 6))
        try Data("mine".utf8).write(to: URL(fileURLWithPath: session + "/hero-2.png"))
        let third = try GeneratedImageFiles.save(TestPictures.jpeg, requested: "hero.png", sessionFolder: session, rootSessionID: "s",
                                                 prompt: "p", supportFolder: nil).get()
        // A JPEG asked for as .png is saved as .jpg, so it does not collide with the PNG.
        #expect(third.url.lastPathComponent == "hero.jpg")
        let fourth = try GeneratedImageFiles.save(png, requested: "hero.png", sessionFolder: session, rootSessionID: "s", prompt: "p",
                                                  supportFolder: nil).get()
        #expect(fourth.url.lastPathComponent == "hero-3.png")
        #expect(try Data(contentsOf: first.url) == png)
        #expect(try String(contentsOfFile: session + "/hero-2.png", encoding: .utf8) == "mine")
        #expect(try Data(contentsOf: fourth.url) == png)
    }

    @Test func withoutAPathThePictureGoesToEnsemblesOwnFolder() throws {
        let (session, _, root) = try Self.folders()
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support/Generated Images")
        let url = try Self.place(nil, in: session, support: support).get()
        #expect(url.deletingLastPathComponent().lastPathComponent == "ses_1")
        #expect(url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Generated Images")
        #expect(url.lastPathComponent.hasSuffix("-a-red-fox-in-snow.png"))
        #expect(url.lastPathComponent.count == "yyyyMMdd-HHmmss".count + "-a-red-fox-in-snow.png".count)
        // A session id is never used as a path.
        let odd = GeneratedImageFiles.destination(requested: nil, sessionFolder: session, rootSessionID: "../../etc", prompt: "",
                                                  fileExtension: "png", supportFolder: support)
        #expect(try odd.get().deletingLastPathComponent().lastPathComponent == "______etc")
        #expect(try odd.get().lastPathComponent.hasSuffix("-image.png"))
        // No folder of its own (a test runner): a path is asked for, nothing is written anywhere.
        #expect(Self.place(nil, in: session) == .failure(.noDefaultFolder))
        #expect(Self.place("  ", in: session) == .failure(.noDefaultFolder))
        // Saved for real, twice in the same second: two files.
        let now = Date()
        let a = try GeneratedImageFiles.save(TestPictures.png, requested: nil, sessionFolder: session, rootSessionID: "s", prompt: "fox",
                                             supportFolder: support, now: now).get()
        let b = try GeneratedImageFiles.save(TestPictures.png, requested: nil, sessionFolder: session, rootSessionID: "s", prompt: "fox",
                                             supportFolder: support, now: now).get()
        #expect(a.url != b.url && b.url.lastPathComponent.hasSuffix("-fox-2.png"))
        #expect(FileManager.default.fileExists(atPath: a.url.path) && FileManager.default.fileExists(atPath: b.url.path))
    }

    @Test func onlyRealPicturesOfAllowedSizeAreSaved() throws {
        let (session, _, root) = try Self.folders()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try GeneratedImageFiles.check(TestPictures.png).get().name == "PNG")
        #expect(try GeneratedImageFiles.check(TestPictures.jpeg).get().fileExtension == "jpg")
        #expect(GeneratedImageFiles.check(Data("<html>not a picture</html>".utf8)) == .failure(.notAPicture))
        #expect(GeneratedImageFiles.check(Data()) == .failure(.notAPicture))
        // A real picture in a format the tool does not save.
        #expect(GeneratedImageFiles.check(TestPictures.tiff) == .failure(.notAPicture))
        let huge = Data(count: GeneratedImageFiles.maxBytes + 1)
        #expect(GeneratedImageFiles.check(huge) == .failure(.tooLarge(bytes: huge.count)))
        let refused = GeneratedImageFiles.save(Data("#!/bin/sh\nrm -rf ~".utf8), requested: "x.png", sessionFolder: session,
                                               rootSessionID: "s", prompt: "p", supportFolder: nil)
        guard case .failure(.picture(.notAPicture)) = refused else {
            Issue.record("a script was saved as a picture")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: session + "/x.png"))
        #expect(GeneratedImageFiles.sizeText(1_363_149) == "1.3 MB")
        #expect(GeneratedImageFiles.sizeText(2048) == "2 KB")
        #expect(GeneratedImageFiles.slug("  Größe: 10 Äpfel & 2 pears, please make it look nice and friendly for everyone ") == "gr-e-10-pfel-2-pears-please-make-it-look")
    }
}

@MainActor
@Suite struct GeneratedImageStoreTests {
    @Test func settledCardsSurviveARelaunchAndOpenOnesDoNot() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ens-image-cards-\(UUID().uuidString.prefix(8))/cards.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = GeneratedImageStore(fileURL: file)
        let model = ModelRef(providerID: "mock-image", id: "mock-image-1")
        // Whole seconds: the file keeps dates to the second.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        store.add(GeneratedImage(id: "saved", sessionID: "A", prompt: "a fox", model: model, modelName: "Mock Image 1",
                                 providerName: "Mock images", billing: .free, path: "/tmp/fox.png", format: "PNG", byteCount: 90,
                                 costUSD: 0.04, status: .saved, sentToProvider: true, created: now, anchorItemID: "item-3"))
        store.add(GeneratedImage(id: "failed", sessionID: "A", prompt: "a cat", status: .failed("The provider did not answer."),
                                 sentToProvider: true, canRetry: true))
        store.add(GeneratedImage(id: "asking", sessionID: "A", prompt: "a dog", status: .waitingForApproval))
        store.add(GeneratedImage(id: "running", sessionID: "B", prompt: "a bird", status: .generating, sentToProvider: true))
        store.add(GeneratedImage(id: "unset", sessionID: "B", prompt: "a fish", status: .needsModel))
        #expect(store.saveError == nil)
        #expect(store.images(for: "A").map(\.id) == ["saved", "failed", "asking"])
        #expect(store.savedImages(for: "A").map(\.id) == ["saved"])
        #expect(store.sentCount(onDayOf: Date()) == 3)
        #expect(store.sentCount(onDayOf: now.addingTimeInterval(-3 * 86_400)) == 0)

        let again = GeneratedImageStore(fileURL: file)
        #expect(again.records.map(\.id) == ["saved", "failed", "unset"])
        #expect(again.image("saved") == store.image("saved"))
        #expect(again.image("failed")?.status == .failed("The provider did not answer."))
        #expect(again.image("failed")?.canRetry == true)

        // A card finishing is saved; removing a session's cards leaves the others.
        store.update("running") { $0.status = .saved }
        #expect(GeneratedImageStore(fileURL: file).image("running")?.status == .saved)
        store.removeAll(sessionID: "A")
        #expect(GeneratedImageStore(fileURL: file).records.map(\.id) == ["running", "unset"])
        store.remove("unset")
        #expect(store.records.map(\.id) == ["running"])
        // One unreadable card does not lose the rest.
        var text = try String(contentsOf: file, encoding: .utf8)
        text = text.replacingOccurrences(of: #""images" : ["#, with: #""images" : [ {"id": 7}, "#)
        try text.write(to: file, atomically: true, encoding: .utf8)
        #expect(GeneratedImageStore(fileURL: file).records.map(\.id) == ["running"])
    }

    @Test func theOldestCardsGoFirstAndThePriceNoteSaysWhoPays() {
        let store = GeneratedImageStore()
        for index in 0..<(GeneratedImageStore.keepLimit + 5) {
            store.add(GeneratedImage(id: "c\(index)", sessionID: "A", prompt: "p", status: .saved))
        }
        #expect(store.records.count == GeneratedImageStore.keepLimit)
        #expect(store.records.first?.id == "c5")
        var card = GeneratedImage(sessionID: "A", prompt: "p", providerName: "OpenAI", billing: .apiKey, status: .waitingForApproval)
        #expect(card.priceNote == "Billed to your OpenAI key")
        card.billing = .free
        #expect(card.priceNote == "Free")
        card.billing = .local
        #expect(card.priceNote == "Runs on this Mac")
        card.billing = .subscription
        #expect(card.priceNote == "Included in your plan")
        #expect(GeneratedImage.Status.waitingForApproval.isSettled == false && GeneratedImage.Status.denied.isSettled)
    }
}

@Suite struct ImageGenerationClientTests {
    static func client(_ handler: @escaping StubURLProtocol.Handler) -> (OpenCodeClient, String) {
        let host = "images-\(UUID().uuidString.lowercased()).test"
        StubURLProtocol.register(host: host, handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return (OpenCodeClient(baseURL: URL(string: "http://\(host):4096")!, password: "pw", defaultDirectory: "/tmp/proj",
                               configuration: configuration), host)
    }

    static func secret() -> String { "sk-" + String(repeating: "q", count: 9) + "-not-real" }

    @Test func imageModelsAreAskedForByTypeAndCarryWhoPays() async throws {
        let key = Self.secret()
        let models = """
        {"location":{"directory":"/tmp/proj"},"data":[
          {"id":"grok-imagine-image-2.0","modelID":"grok-imagine-image-2.0","providerID":"opencode","name":"Grok Imagine Image 2.0","type":"image",
           "capabilities":{"tools":false,"input":["text","image"],"output":["image"]},"variants":[],"time":{"released":1},
           "cost":[{"input":0,"output":0,"cache":{"read":0,"write":0}}],"status":"active","enabled":true,"limit":{"context":0,"output":0},
           "settings":{"apiKey":"public","baseURL":"https://opencode.ai/zen/v1"}},
          {"id":"gpt-image-2","modelID":"gpt-image-2","providerID":"openai","name":"GPT Image 2","type":"image",
           "capabilities":{"tools":false,"input":["text"],"output":["image"]},"cost":[{"input":5,"output":40}],"status":"active","enabled":true,
           "settings":{"apiKey":"\(key)"}},
          {"id":"mock-image-1","providerID":"mock-image","name":"Mock Image 1","type":"image","enabled":true,"cost":[],
           "settings":{"baseURL":"http://127.0.0.1:9911/v1","apiKey":"mock"}},
          {"id":"old-image","providerID":"openai","name":"Old","type":"image","status":"deprecated","enabled":true},
          {"id":"no-key","providerID":"google","name":"Imagen","type":"image","enabled":false,"cost":[{"input":1,"output":1}]},
          {"id":"gpt-5","providerID":"openai","name":"GPT-5","type":"chat","capabilities":{"tools":true,"input":["text"],"output":["text"]}},
          {"broken":true}
        ]}
        """
        let (client, host) = Self.client { request in
            switch request.url.path {
            case "/api/model": return (200, models)
            case "/api/provider":
                return (200, #"{"location":{"directory":"/tmp/proj"},"data":[{"id":"opencode","name":"OpenCode Zen"},{"id":"openai","name":"OpenAI"},{"id":"mock-image","name":"Mock images"}]}"#)
            default: return (200, #"{"data":[]}"#)
            }
        }
        let list = try await client.imageModels()
        #expect(list.map(\.ref.description) == ["opencode/grok-imagine-image-2.0", "openai/gpt-image-2", "mock-image/mock-image-1", "google/no-key"])
        #expect(list[0] == ImageModel(ref: ModelRef(providerID: "opencode", id: "grok-imagine-image-2.0"), name: "Grok Imagine Image 2.0",
                                      providerName: "OpenCode Zen", acceptsImages: true, billing: .free, available: true))
        #expect(list[1].billing == .apiKey && !list[1].acceptsImages && list[1].providerName == "OpenAI")
        #expect(list[2].billing == .local)
        #expect(list[3].available == false && list[3].providerName == "google")
        // The request names the type and the folder; a key in `settings` is not kept anywhere in the answer.
        let asked = try #require(StubURLProtocol.requests(host: host).first { $0.url.path == "/api/model" })
        let query = URLComponents(url: asked.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "types", value: "image")))
        #expect(query.contains(URLQueryItem(name: "location[directory]", value: "/tmp/proj")))
        #expect(!String(describing: list).contains(key))
        #expect(!String(decoding: (try? JSONEncoder().encode(list)) ?? Data(), as: UTF8.self).contains(key))
    }

    @Test func onePictureIsAskedForAndDecoded() async throws {
        let png = TestPictures.png
        let (client, host) = Self.client { _ in
            (200, #"{"data":{"images":[{"type":"image","data":"\#(png.base64EncodedString())","mime":"image/png","name":"a.png"},{"type":"image","data":"AAAA","mime":"image/png"}],"cost":0.042,"tokens":{"input":12,"output":4160},"native":{"x":1}}}"#)
        }
        let model = ModelRef(providerID: "mock-image", id: "mock-image-1", variant: "high")
        let made = try await client.generateImage(ImageGenerationRequest(model: model, prompt: "A red fox\nin snow", aspect: "16:9", resolution: "2K"))
        #expect(made == GeneratedImageData(data: png, mime: "image/png", costUSD: 0.042, inputTokens: 12, outputTokens: 4160))
        let sent = try #require(StubURLProtocol.requests(host: host).first)
        #expect(sent.method == "POST" && sent.url.path == "/api/experimental/generate/image" && sent.url.query == nil)
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(sent.body))
        // Exactly the schema's fields: no variant, never `n`.
        #expect(body == ["model": ["providerID": "mock-image", "id": "mock-image-1"], "prompt": "A red fox\nin snow", "aspect": "16:9", "resolution": "2K"])

        // Nothing optional is sent unless asked for; an answer without cost has none.
        let (plain, plainHost) = Self.client { _ in (200, #"{"data":{"images":[{"type":"image","data":"\#(png.base64EncodedString())","mime":"image/png"}]}}"#) }
        let bare = try await plain.generateImage(ImageGenerationRequest(model: model, prompt: "x"))
        #expect(bare.costUSD == nil && bare.inputTokens == nil)
        let bareBody = try JSONDecoder().decode(JSONValue.self, from: try #require(StubURLProtocol.requests(host: plainHost).first?.body))
        #expect(bareBody == ["model": ["providerID": "mock-image", "id": "mock-image-1"], "prompt": "x"])
    }

    @Test func failuresSayWhatWentWrong() async {
        let request = ImageGenerationRequest(model: ModelRef(providerID: "openai", id: "gpt-5"), prompt: "x")
        func failure(_ status: Int, _ body: String) async -> ImageGenerationError? {
            let (client, _) = Self.client { _ in (status, body) }
            do {
                _ = try await client.generateImage(request)
                return nil
            } catch {
                return error as? ImageGenerationError
            }
        }
        let unsupported = await failure(422, #"{"_tag":"UnsupportedModelError","providerID":"openai","modelID":"gpt-5","capability":"image","message":"gpt-5 does not generate images"}"#)
        #expect(unsupported == .cannotMakeImages("gpt-5 does not generate images"))
        #expect(unsupported?.needsAnotherModel == true && unsupported?.canRetry == false)
        #expect(await failure(404, #"{"_tag":"ModelNotFoundError","providerID":"openai","modelID":"gpt-5","message":"Model not found"}"#) == .cannotMakeImages("Model not found"))
        let provider = await failure(502, #"{"_tag":"ProviderRequestError","providerID":"openai","reason":"rate_limit","message":"Rate limit reached"}"#)
        #expect(provider == .provider("Rate limit reached"))
        #expect(provider?.canRetry == true && provider?.needsAnotherModel == false)
        #expect(await failure(503, #"{"_tag":"ServiceUnavailableError","message":""}"#) == .provider("The provider did not answer."))
        #expect(await failure(400, #"{"_tag":"InvalidRequestError","message":"aspect is not valid"}"#) == .other("aspect is not valid"))
        #expect(await failure(200, #"{"data":{"images":[]}}"#) == .noImage)
        #expect(await failure(200, #"{"data":{"images":[{"type":"image","data":"","mime":"image/png"}]}}"#) == .noImage)
        #expect(await failure(200, #"{"data":{}}"#) == .noImage)
        #expect(OpenCodeClient.imageError(CancellationError()) == .cancelled)
        #expect(OpenCodeClient.imageError(URLError(.cancelled)) == .cancelled)
        #expect(OpenCodeClient.imageError(URLError(.timedOut)) == .timedOut(seconds: 110))
        #expect(ImageGenerationError.timedOut(seconds: 110).message == "The image model did not answer within 110 seconds.")
    }
}

/// A fallback engine that makes pictures, recording what it was asked.
private final class ImageFakeEngine: RouterFakeEngine, EngineImageGeneration, @unchecked Sendable {
    func imageModels() async throws -> [ImageModel] {
        log("imageModels")
        return [ImageModel(ref: ModelRef(providerID: "mock-image", id: "mock-image-1"), name: "Mock Image 1", providerName: "Mock images", billing: .local)]
    }

    func generateImage(_ request: ImageGenerationRequest) async throws -> GeneratedImageData {
        log("image:\(request.model):\(request.prompt)")
        return GeneratedImageData(data: TestPictures.png, mime: "image/png", costUSD: 0.25)
    }
}

@Suite struct ImageGenerationRouterTests {
    @Test func theRouterSendsImageCallsToTheFallbackEngine() async throws {
        let openCode = ImageFakeEngine(name: "opencode")
        let claude = ImageFakeEngine(name: "claude")
        let router = EngineRouter(fallback: openCode)
        router.register(claude, providers: ["claude-code"], id: "claude", name: "Claude")
        #expect(try await router.imageModels().map(\.ref.id) == ["mock-image-1"])
        let request = ImageGenerationRequest(model: ModelRef(providerID: "mock-image", id: "mock-image-1"), prompt: "fox")
        #expect(try await router.generateImage(request).costUSD == 0.25)
        #expect(openCode.calls == ["imageModels", "image:mock-image/mock-image-1:fox"])
        #expect(claude.calls.isEmpty)

        // A fallback engine without image generation says so.
        let plain = EngineRouter(fallback: RouterFakeEngine(name: "plain"))
        await #expect(throws: ImageGenerationError.notSupported) { _ = try await plain.generateImage(request) }
        await #expect(throws: ImageGenerationError.notSupported) { _ = try await plain.imageModels() }
    }

    @MainActor
    @Test func theStoreKeepsTheListAndAnswersTheRoute() async {
        let engine = ImageFakeEngine(name: "opencode")
        let store = SessionStore(engine: EngineRouter(fallback: engine))
        let mock = ModelRef(providerID: "mock-image", id: "mock-image-1")
        #expect(store.imageRoute == .notSet)
        store.taskRouting.setRoute(.model(mock), for: .imageGeneration)
        // Before the list is known the model is used as saved and counts as billed to a key, so Auto asks.
        #expect(store.imageRoute == .route(ImageRoute(model: mock, name: "mock-image-1", providerName: "mock-image", billing: .apiKey)))
        #expect(await store.refreshImageModels().count == 1)
        #expect(store.imageRoute == .route(ImageRoute(model: mock, name: "Mock Image 1", providerName: "Mock images", billing: .local)))
        store.taskRouting.setRoute(.model(ModelRef(providerID: "openai", id: "gone-image")), for: .imageGeneration)
        #expect(store.imageRoute == .unavailable(name: "gone-image"))
        let made = await store.generateImage(ImageGenerationRequest(model: mock, prompt: "fox"))
        #expect((try? made.get().costUSD) == 0.25)

        // An engine without image generation: an empty list, and a failure that says so.
        let plain = SessionStore(engine: EngineRouter(fallback: RouterFakeEngine(name: "plain")))
        #expect(await plain.refreshImageModels().isEmpty)
        #expect(plain.taskRouting.imageModels == [])
        #expect(await plain.generateImage(ImageGenerationRequest(model: mock, prompt: "fox")) == .failure(.notSupported))

        // The preview engine has sample image models and draws a picture in the asked shape, so previews show real cards.
        let preview = SessionStore(engine: PreviewEngine())
        #expect(await preview.refreshImageModels() == PreviewEngine.sampleImageModels)
        let sample = try? await preview.generateImage(ImageGenerationRequest(model: PreviewEngine.sampleImageModels[1].ref, prompt: "fox", aspect: "2:1")).get()
        let format = sample.flatMap { try? GeneratedImageFiles.check($0.data).get() }
        #expect(format?.name == "PNG" && format?.width == 256 && format?.height == 128)
        #expect(sample?.costUSD == 0, "the free sample model costs nothing")
        #expect(await preview.generateImage(ImageGenerationRequest(model: mock, prompt: "fox")) == .failure(.cannotMakeImages("mock-image/mock-image-1 is not an image model.")))
        #expect(await preview.generateImage(ImageGenerationRequest(model: PreviewEngine.sampleImageModels[3].ref, prompt: "fox")).isFailure)
    }
}

private extension Result {
    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

@Suite struct ImageGenerationPolicyTests {
    @Test func eachModeDecidesWhoIsAsked() {
        for billing in ModelBilling.allCases {
            for granted in [false, true] {
                #expect(ImageGenerationPolicy.decision(mode: .plan, billing: billing, granted: granted) == .refuse(ImageGenerationPolicy.planRefusal))
                #expect(ImageGenerationPolicy.decision(mode: .bypass, billing: billing, granted: granted) == .run)
                #expect(ImageGenerationPolicy.decision(mode: .ask, billing: billing, granted: granted) == (granted ? .run : .ask))
                #expect(ImageGenerationPolicy.decision(mode: .acceptEdits, billing: billing, granted: granted) == (granted ? .run : .ask))
            }
        }
        // Auto: free, on this Mac and plan models run; a model billed to a key asks unless the user said always.
        #expect(ImageGenerationPolicy.decision(mode: .auto, billing: .free, granted: false) == .run)
        #expect(ImageGenerationPolicy.decision(mode: .auto, billing: .local, granted: false) == .run)
        #expect(ImageGenerationPolicy.decision(mode: .auto, billing: .subscription, granted: false) == .run)
        #expect(ImageGenerationPolicy.decision(mode: .auto, billing: .apiKey, granted: false) == .ask)
        #expect(ImageGenerationPolicy.decision(mode: .auto, billing: .apiKey, granted: true) == .run)
    }

    @Test func picturesAreLimitedPerTurnAndPerDay() {
        var limiter = ImageGenerationLimiter()
        let turn = (1...5).map { _ in limiter.admit(session: "A", turn: "1", day: "2026-11-27", perDay: 40) }
        #expect(turn == [nil, nil, nil, nil, .turn(limit: 4)])
        // Another session and the next turn have their own allowance; the day's count keeps running.
        #expect(limiter.admit(session: "B", turn: "1", day: "2026-11-27", perDay: 40) == nil)
        #expect(limiter.admit(session: "A", turn: "2", day: "2026-11-27", perDay: 40) == nil)
        #expect(limiter.count(onDay: "2026-11-27") == 6)
        // Asking is not counting.
        #expect(limiter.refusal(session: "A", turn: "2", day: "2026-11-27", perDay: 40) == nil)
        #expect(limiter.count(onDay: "2026-11-27") == 6)
        #expect(limiter.admit(session: "C", turn: "1", day: "2026-11-27", perDay: 6) == .day(limit: 6))
        #expect(limiter.count(onDay: "2026-11-27") == 6)
        // A new day starts at nothing; the count from before this launch is a floor, never a reset.
        #expect(limiter.admit(session: "C", turn: "1", day: "2026-11-28", perDay: 6) == nil)
        #expect(limiter.count(onDay: "2026-11-28") == 1 && limiter.count(onDay: "2026-11-27") == 0)
        limiter.seed(day: "2026-11-28", count: 5)
        #expect(limiter.count(onDay: "2026-11-28") == 5)
        limiter.seed(day: "2026-11-28", count: 2)
        #expect(limiter.count(onDay: "2026-11-28") == 5)
        #expect(limiter.admit(session: "D", turn: "1", day: "2026-11-28", perDay: 6) == nil)
        #expect(limiter.admit(session: "D", turn: "1", day: "2026-11-28", perDay: 6) == .day(limit: 6))
        #expect(ImageGenerationLimiter.Refusal.turn(limit: 4).message.contains("4 pictures this turn"))
        #expect(ImageGenerationLimiter.Refusal.day(limit: 6).message.contains("Settings, Models, Task routing"))
    }
}
