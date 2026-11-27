import Foundation
import Testing
@testable import EnsembleKit

@MainActor
@Suite struct TaskRoutingTests {
    static let grok = ModelRef(providerID: "opencode", id: "grok-imagine-image-2.0")
    static let qwen = ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b")
    static let gpt = ModelRef(providerID: "openai", id: "gpt-5")

    static func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ens-routing-\(UUID().uuidString.prefix(8))", isDirectory: true)
            .appendingPathComponent("task-routing.json")
    }

    static func chat(_ ref: ModelRef, available: Bool = true, reads: [String]? = ["text"]) -> ModelInfo {
        ModelInfo(ref: ref, name: ref.id, providerName: ref.providerID, available: available, inputKinds: reads)
    }

    @Test func everyTaskStartsAtItsOwnDefault() {
        let store = TaskRoutingStore()
        for task in RoutedTask.allCases {
            #expect(store.route(for: task) == .taskDefault, "\(task)")
            #expect(!task.title.isEmpty && !task.detail.isEmpty)
        }
        #expect(RoutedTask.imageGeneration.defaultLabel == "Not set")
        #expect(RoutedTask.secondOpinion.defaultLabel == "Ask each time")
        #expect(RoutedTask.sessionTitles.defaultLabel == "Same as the session")
        #expect(RoutedTask.commitAndPullRequestText.defaultLabel == "Same as the session")
        #expect(RoutedTask.describePictures.defaultLabel == "Off")
        #expect(RoutedTask.reviewEachTurn.defaultLabel == "Off")
        #expect(store.imagesPerDay == 40)
        // Only the tasks Ensemble runs are offered as rows; every one runs now.
        #expect(RoutedTask.offered == [.imageGeneration, .secondOpinion, .sessionTitles, .commitAndPullRequestText, .describePictures,
                                       .reviewEachTurn])
        #expect(RoutedTask.offered == RoutedTask.allCases)
        #expect(RoutedTask.imageGeneration.modelKind == .image)
        #expect(RoutedTask.describePictures.modelKind == .chatReadingPictures)
    }

    @Test func aRouteIsSavedAndReadBack() throws {
        let file = Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = TaskRoutingStore(fileURL: file)
        // A session's model can carry an effort variant; the route is the model itself.
        store.setRoute(.model(ModelRef(providerID: "openai", id: "gpt-5", variant: "high")), for: .secondOpinion)
        store.setRoute(.model(Self.grok), for: .imageGeneration)
        store.setRoute(.model(Self.qwen), for: .sessionTitles)
        store.setImagesPerDay(12)
        #expect(store.saveError == nil)

        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains(#""imageGeneration""#) && text.contains(#""model" : "opencode/grok-imagine-image-2.0""#))
        #expect(text.contains(#""version" : 1"#))
        #expect(!text.contains("#high"))

        let again = TaskRoutingStore(fileURL: file)
        #expect(again.route(for: .imageGeneration) == .model(Self.grok))
        #expect(again.route(for: .secondOpinion) == .model(Self.gpt))
        // A colon in the id (an Ollama tag) survives.
        #expect(again.route(for: .sessionTitles) == .model(Self.qwen))
        #expect(again.route(for: .commitAndPullRequestText) == .taskDefault)
        #expect(again.imagesPerDay == 12)

        // Back to the default removes the entry.
        again.setRoute(.taskDefault, for: .imageGeneration)
        #expect(TaskRoutingStore(fileURL: file).route(for: .imageGeneration) == .taskDefault)
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("imageGeneration"))
    }

    @Test func nothingIsWrittenWithoutAFile() {
        let store = TaskRoutingStore(fileURL: nil)
        store.setRoute(.model(Self.gpt), for: .secondOpinion)
        #expect(store.route(for: .secondOpinion) == .model(Self.gpt))
        #expect(store.saveError == nil)
        // The app's file is used only inside the app, never in a test runner or a preview.
        #expect(TaskRoutingStore.defaultURL(isPreview: false) == nil)
        #expect(GeneratedImageStore.defaultURL(isPreview: false) == nil)
        #expect(GeneratedImageFiles.appFolder() == nil)
        let app = Bundle(path: "/System/Applications/Calculator.app") ?? .main
        if app.bundleURL.pathExtension == "app" {
            #expect(TaskRoutingStore.defaultURL(isPreview: false, bundle: app)?.lastPathComponent == "task-routing.json")
            #expect(TaskRoutingStore.defaultURL(isPreview: true, bundle: app) == nil)
            #expect(GeneratedImageStore.defaultURL(isPreview: true, bundle: app) == nil)
        }
        #expect(SessionStore(engine: PreviewEngine()).taskRouting.fileURL == nil)
        #expect(SessionStore(engine: PreviewEngine()).generatedImages.fileURL == nil)
    }

    @Test func aFileWithUnknownTasksOrBadModelsKeepsTheRest() throws {
        let file = Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"version":3,"routes":{"futureTask":{"model":"a/b"},"secondOpinion":{"model":"openai/gpt-5"},"sessionTitles":{"model":"nonsense"},"reviewEachTurn":{}},"imagesPerDay":100000}"#
            .write(to: file, atomically: true, encoding: .utf8)
        let store = TaskRoutingStore(fileURL: file)
        #expect(store.routes == [.secondOpinion: Self.gpt])
        #expect(store.imagesPerDay == TaskRoutingStore.imagesPerDayRange.upperBound)
        #expect(store.saveError == nil)

        try "not json".write(to: file, atomically: true, encoding: .utf8)
        let broken = TaskRoutingStore(fileURL: file)
        #expect(broken.routes.isEmpty)
        #expect(broken.saveError?.contains("Could not read") == true)
    }

    @Test func aModelThatIsGoneFallsBackToTheDefaultAndSaysSo() {
        let store = TaskRoutingStore()
        store.setRoute(.model(Self.gpt), for: .commitAndPullRequestText)
        // The list is not known yet: the saved model is taken as it is.
        #expect(store.resolved(.commitAndPullRequestText, chatModels: []) == ResolvedTaskRoute(task: .commitAndPullRequestText, model: Self.gpt))
        // Listed: used.
        #expect(store.resolved(.commitAndPullRequestText, chatModels: [Self.chat(Self.gpt)]).model == Self.gpt)
        // Gone, or its provider lost its key: the default, with the missing model named.
        let gone = store.resolved(.commitAndPullRequestText, chatModels: [Self.chat(Self.qwen)])
        #expect(gone.model == nil && gone.unavailable == Self.gpt)
        let noKey = store.resolved(.commitAndPullRequestText, chatModels: [Self.chat(Self.gpt, available: false)])
        #expect(noKey.model == nil && noKey.unavailable == Self.gpt)
        // A task with nothing saved has nothing missing.
        #expect(store.resolved(.sessionTitles, chatModels: [Self.chat(Self.qwen)]) == ResolvedTaskRoute(task: .sessionTitles))
    }

    @Test func eachTaskIsCheckedAgainstItsOwnKindOfModel() {
        let store = TaskRoutingStore()
        store.setRoute(.model(Self.grok), for: .imageGeneration)
        store.setRoute(.model(Self.qwen), for: .describePictures)
        let chats = [Self.chat(Self.grok), Self.chat(Self.qwen), Self.chat(Self.gpt, reads: ["text", "image"])]
        // Image models are their own list: a chat model of the same name does not count.
        #expect(store.resolved(.imageGeneration, chatModels: chats).model == Self.grok, "list not asked for yet")
        store.imageModels = []
        #expect(store.resolved(.imageGeneration, chatModels: chats).unavailable == Self.grok)
        store.imageModels = [ImageModel(ref: Self.grok, name: "Grok Imagine", providerName: "OpenCode", billing: .free)]
        #expect(store.resolved(.imageGeneration, chatModels: chats).model == Self.grok)
        store.imageModels = [ImageModel(ref: Self.grok, name: "Grok Imagine", providerName: "OpenCode", available: false)]
        #expect(store.resolved(.imageGeneration, chatModels: chats).unavailable == Self.grok)
        // Describing pictures needs a model that reads them.
        #expect(store.resolved(.describePictures, chatModels: chats).unavailable == Self.qwen)
        store.setRoute(.model(Self.gpt), for: .describePictures)
        #expect(store.resolved(.describePictures, chatModels: chats).model == Self.gpt)
        #expect(store.offered(for: .describePictures, chatModels: chats) == [Self.gpt])
    }

    @Test func theDailyPictureLimitStaysInRange() {
        let store = TaskRoutingStore()
        store.setImagesPerDay(0)
        #expect(store.imagesPerDay == 1)
        store.setImagesPerDay(9999)
        #expect(store.imagesPerDay == 500)
        store.setImagesPerDay(25)
        #expect(store.imagesPerDay == 25)
    }

    @Test func tracesSayWhichModelWrote() {
        let store = TaskRoutingStore()
        #expect(store.trace(for: .sessionTitles, subject: "s1") == nil)
        store.note(RoutedJobTrace(task: .sessionTitles, model: Self.qwen, modelName: "Qwen 2.5 Coder"), subject: "s1")
        #expect(store.trace(for: .sessionTitles, subject: "s1")?.label == "Written by Qwen 2.5 Coder")
        #expect(store.trace(for: .sessionTitles, subject: "s2") == nil)
        #expect(store.trace(for: .commitAndPullRequestText, subject: "s1") == nil)
        let fellBack = RoutedJobTrace(task: .commitAndPullRequestText, model: Self.gpt, modelName: "GPT-5",
                                      failedModelName: "Qwen 2.5 Coder", failure: "It took too long to answer.")
        #expect(fellBack.label == "Written by GPT-5. Qwen 2.5 Coder did not answer.")
        store.forgetTrace(for: .sessionTitles, subject: "s1")
        #expect(store.trace(for: .sessionTitles, subject: "s1") == nil)
    }

    @Test func theStoreHoldsTheTableAndChecksItAgainstItsModels() async throws {
        let store = SessionStore(engine: PreviewEngine(delayScale: 0))
        await store.start()
        defer { store.stopListening() }
        let firstAvailable = store.models.first { $0.available }
        let listed = try #require(firstAvailable)
        store.taskRouting.setRoute(.model(listed.ref), for: .secondOpinion)
        #expect(store.route(for: .secondOpinion).model == listed.ref)
        store.taskRouting.setRoute(.model(ModelRef(providerID: "gone", id: "model")), for: .secondOpinion)
        #expect(store.route(for: .secondOpinion) == ResolvedTaskRoute(task: .secondOpinion, unavailable: ModelRef(providerID: "gone", id: "model")))
    }
}
