import Foundation
import Observation

// Task routing: which model does each kind of side job, whatever model the session itself runs on. One row per task in
// Settings > Models. A row is either the task's default (today's behaviour, different per task) or one model.
//
// Saved in `~/Library/Application Support/Ensemble/task-routing.json`:
// `{"version": 1, "routes": {"<task>": {"model": "provider/model"}}, "imagesPerDay": 40}`. A task that is not in
// `routes` uses its default.

/// A job Ensemble can hand to a model the user chose.
public enum RoutedTask: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Pictures made by the `generate_image` tool, for every session whatever its own model is.
    case imageGeneration
    /// The model a second opinion and an `ask_agent` call without a model use.
    case secondOpinion
    /// Titles of Claude and Gemini sessions, written after their first turn.
    case sessionTitles
    /// Write message (commit) and Write description (pull request).
    case commitAndPullRequestText
    /// Describes attached pictures for a session whose model cannot read them.
    case describePictures
    /// Reviews the changes after each turn that changed files.
    case reviewEachTurn

    public var id: String { rawValue }

    /// The row's label.
    public var title: String {
        switch self {
        case .imageGeneration: "Image generation"
        case .secondOpinion: "Second opinion"
        case .sessionTitles: "Session titles"
        case .commitAndPullRequestText: "Commit messages and pull request text"
        case .describePictures: "Describe pictures"
        case .reviewEachTurn: "Review each turn"
        }
    }

    /// What the task does while no model is chosen: the name of the row's first option.
    public var defaultLabel: String {
        switch self {
        case .imageGeneration: "Not set"
        case .secondOpinion: "Ask each time"
        case .sessionTitles, .commitAndPullRequestText: "Same as the session"
        case .describePictures, .reviewEachTurn: "Off"
        }
    }

    /// One line saying exactly what choosing a model changes.
    public var detail: String {
        switch self {
        case .imageGeneration:
            "Agents on any model make pictures with this model instead of their own image tools. Without one, they use their own image tools, and Ensemble's image tool says no model is set."
        case .secondOpinion:
            "The Second opinion button and an agent's question to another model use this model without asking which."
        case .sessionTitles:
            "Claude and Gemini sessions get a title from this model after their first turn, instead of the first line of the message."
        case .commitAndPullRequestText:
            "Write message and Write description ask this model instead of the session's own."
        case .describePictures:
            "When a session's model cannot read pictures, this model describes the attached pictures and the description is sent in their place."
        case .reviewEachTurn:
            "After each turn that changed files, this model reviews the changes and its notes appear under the reply. "
                + "Sessions already on this model are not reviewed."
        }
    }

    /// False for a task that has a place in the table but that Ensemble does not run yet. Settings shows only the
    /// tasks in `offered`, so no row promises something that does not happen.
    public var isImplemented: Bool {
        switch self {
        case .imageGeneration, .secondOpinion, .sessionTitles, .commitAndPullRequestText, .describePictures, .reviewEachTurn: true
        }
    }

    /// The tasks a settings table lists, in order.
    public static var offered: [RoutedTask] { allCases.filter(\.isImplemented) }

    /// Which models the row offers.
    public enum ModelKind: Sendable {
        /// Models that make pictures (`EngineImageGeneration.imageModels`).
        case image
        /// Chat models.
        case chat
        /// Chat models that read pictures.
        case chatReadingPictures
    }

    /// The task always runs in a hidden engine session, whose turns carry the engine's tool list: a model the engine
    /// says cannot call tools fails there and is not offered. Titles and commit text on a model OpenCode serves are
    /// one stateless call instead, and every Claude and Gemini model calls tools.
    public var needsToolCalling: Bool {
        switch self {
        case .secondOpinion, .describePictures, .reviewEachTurn: true
        case .imageGeneration, .sessionTitles, .commitAndPullRequestText: false
        }
    }

    public var modelKind: ModelKind {
        switch self {
        case .imageGeneration: .image
        case .describePictures: .chatReadingPictures
        case .secondOpinion, .sessionTitles, .commitAndPullRequestText, .reviewEachTurn: .chat
        }
    }
}

/// What a task's row is set to.
public enum TaskRoute: Hashable, Sendable {
    /// The task's default (`RoutedTask.defaultLabel`).
    case taskDefault
    case model(ModelRef)

    public var model: ModelRef? {
        if case .model(let ref) = self { return ref }
        return nil
    }
}

/// A task's route checked against the models that exist now.
public struct ResolvedTaskRoute: Equatable, Sendable {
    public var task: RoutedTask
    /// The model to use, or nil for the task's default.
    public var model: ModelRef?
    /// A saved model that is no longer offered. The task's default is used while it is missing.
    public var unavailable: ModelRef?

    public init(task: RoutedTask, model: ModelRef? = nil, unavailable: ModelRef? = nil) {
        self.task = task
        self.model = model
        self.unavailable = unavailable
    }
}

/// Which model wrote something a routed task produced, so the UI can say "Written by <model>".
public struct RoutedJobTrace: Equatable, Sendable {
    public var task: RoutedTask
    /// The model that wrote the text.
    public var model: ModelRef?
    public var modelName: String
    /// The routed model that was tried first and did not answer, when the session's own model wrote it instead.
    public var failedModelName: String?
    /// Why the routed model was not used, in a short sentence.
    public var failure: String?
    public var date: Date

    public init(task: RoutedTask, model: ModelRef?, modelName: String, failedModelName: String? = nil, failure: String? = nil,
                date: Date = Date()) {
        self.task = task
        self.model = model
        self.modelName = modelName
        self.failedModelName = failedModelName
        self.failure = failure
        self.date = date
    }

    /// "Written by Qwen 2.5 Coder", or with the routed model that did not answer named.
    public var label: String {
        guard let failedModelName else { return "Written by \(modelName)" }
        return "Written by \(modelName). \(failedModelName) did not answer."
    }
}

/// The task routing table, saved after every change. Pass `fileURL: nil` for a table that lives only in memory
/// (previews, snapshots, tests).
@Observable @MainActor
public final class TaskRoutingStore {
    /// Tasks with a model chosen. A task that is missing uses its default.
    public private(set) var routes: [RoutedTask: ModelRef] = [:]
    /// How many pictures `generate_image` may make in one day, across all sessions.
    public private(set) var imagesPerDay = ImageGenerationLimiter.defaultPerDay
    /// The last load or save that failed, in a line.
    public private(set) var saveError: String?
    /// The image models the engine offers, or nil before they were asked for (`SessionStore.refreshImageModels`).
    public var imageModels: [ImageModel]?
    /// The newest trace per task and subject (`trace(for:subject:)`).
    public private(set) var traces: [String: RoutedJobTrace] = [:]

    @ObservationIgnored public private(set) var fileURL: URL?
    /// Sessions a routed title was already tried for this launch (`SessionTitles.swift`).
    @ObservationIgnored var titledSessionIDs: Set<String> = []
    /// Title runs in flight, by session (tests await them).
    @ObservationIgnored var titleTasks: [String: Task<Void, Never>] = [:]
    /// Replies already handed over for review (`TaskRoutingReview.swift`), so each is reviewed once.
    @ObservationIgnored var reviewedReplyIDs: Set<String> = []
    /// Runs a review of a turn (`RoutedTask.reviewEachTurn`). Set by the app; nil drops the request.
    @ObservationIgnored public var onReviewTurn: ((TurnReviewRequest) -> Void)?

    public static let imagesPerDayRange = 1...500

    struct FileBody: Codable, Equatable {
        struct Entry: Codable, Equatable {
            var model: String?
        }

        var version = 1
        var routes: [String: Entry] = [:]
        var imagesPerDay: Int?
    }

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        load()
    }

    /// `~/Library/Application Support/Ensemble/task-routing.json` for the app; nil for previews and test runners.
    nonisolated public static func defaultURL(isPreview: Bool, bundle: Bundle = .main) -> URL? {
        guard !isPreview, bundle.bundleURL.pathExtension == "app" else { return nil }
        return EnsembleSupportFolder.url.appendingPathComponent("task-routing.json")
    }

    /// Sets the file and loads the table saved in it.
    public func configure(fileURL: URL?) {
        self.fileURL = fileURL
        routes = [:]
        imagesPerDay = ImageGenerationLimiter.defaultPerDay
        saveError = nil
        load()
    }

    // MARK: Reading

    public func route(for task: RoutedTask) -> TaskRoute {
        routes[task].map(TaskRoute.model) ?? .taskDefault
    }

    /// The route checked against `offered`, the models the task can use now. `offered` nil means the list is not known
    /// yet: the saved model is then taken as it is.
    public nonisolated static func resolve(_ task: RoutedTask, saved: ModelRef?, offered: [ModelRef]?) -> ResolvedTaskRoute {
        guard let saved else { return ResolvedTaskRoute(task: task) }
        guard let offered else { return ResolvedTaskRoute(task: task, model: saved) }
        // A session's model can carry an effort variant; the route is the model itself.
        if offered.contains(where: { $0.providerID == saved.providerID && $0.id == saved.id }) {
            return ResolvedTaskRoute(task: task, model: saved)
        }
        return ResolvedTaskRoute(task: task, unavailable: saved)
    }

    /// The task's route checked against the models that exist now: `chatModels` for chat tasks, `imageModels` for
    /// image generation.
    public func resolved(_ task: RoutedTask, chatModels: [ModelInfo]) -> ResolvedTaskRoute {
        Self.resolve(task, saved: routes[task], offered: offered(for: task, chatModels: chatModels))
    }

    /// The models a task's row can offer, or nil while the list is not known.
    public func offered(for task: RoutedTask, chatModels: [ModelInfo]) -> [ModelRef]? {
        switch task.modelKind {
        case .image:
            return imageModels.map { list in list.filter(\.available).map(\.ref) }
        case .chat:
            guard !chatModels.isEmpty else { return nil }
            return chatModels.filter { $0.available && Self.fits(task, $0) }.map(\.ref)
        case .chatReadingPictures:
            guard !chatModels.isEmpty else { return nil }
            return chatModels.filter { $0.available && $0.inputKinds?.contains("image") == true && Self.fits(task, $0) }.map(\.ref)
        }
    }

    /// False for a model the task cannot run on (`RoutedTask.needsToolCalling`).
    nonisolated static func fits(_ task: RoutedTask, _ model: ModelInfo) -> Bool {
        !task.needsToolCalling || SecondOpinionModels.canActAsAgent(model)
    }

    // MARK: Changes

    public func setRoute(_ route: TaskRoute, for task: RoutedTask) {
        guard self.route(for: task) != route else { return }
        switch route {
        case .taskDefault: routes[task] = nil
        case .model(let ref): routes[task] = ModelRef(providerID: ref.providerID, id: ref.id)
        }
        save()
    }

    /// Sets the daily picture limit, kept inside `imagesPerDayRange`.
    public func setImagesPerDay(_ count: Int) {
        let clamped = min(max(count, Self.imagesPerDayRange.lowerBound), Self.imagesPerDayRange.upperBound)
        guard clamped != imagesPerDay else { return }
        imagesPerDay = clamped
        save()
    }

    // MARK: Traces

    /// Which model wrote the newest result of `task` for `subject` (a session id or a folder).
    public func trace(for task: RoutedTask, subject: String) -> RoutedJobTrace? {
        traces[Self.traceKey(task, subject)]
    }

    public func note(_ trace: RoutedJobTrace, subject: String) {
        traces[Self.traceKey(trace.task, subject)] = trace
    }

    public func forgetTrace(for task: RoutedTask, subject: String) {
        traces[Self.traceKey(task, subject)] = nil
    }

    private static func traceKey(_ task: RoutedTask, _ subject: String) -> String { "\(task.rawValue)|\(subject)" }

    // MARK: File

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        guard let body = try? JSONDecoder().decode(FileBody.self, from: data) else {
            saveError = "Could not read the task routing file. The defaults are used until a row is changed."
            return
        }
        var loaded: [RoutedTask: ModelRef] = [:]
        for (name, entry) in body.routes {
            guard let task = RoutedTask(rawValue: name), let ref = entry.model.flatMap(ModelRef.init(string:)) else { continue }
            loaded[task] = ModelRef(providerID: ref.providerID, id: ref.id)
        }
        routes = loaded
        if let count = body.imagesPerDay {
            imagesPerDay = min(max(count, Self.imagesPerDayRange.lowerBound), Self.imagesPerDayRange.upperBound)
        }
    }

    private func save() {
        guard let fileURL else { return }
        var body = FileBody()
        for (task, ref) in routes { body.routes[task.rawValue] = FileBody.Entry(model: ref.description) }
        body.imagesPerDay = imagesPerDay
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try EnsembleSupportFolder.write(try encoder.encode(body), to: fileURL)
            saveError = nil
        } catch {
            saveError = "Could not save task routing: \(error.localizedDescription)"
        }
    }
}

extension SessionStore {
    /// A task's route checked against the models that exist now.
    public func route(for task: RoutedTask) -> ResolvedTaskRoute {
        taskRouting.resolved(task, chatModels: models)
    }
}
