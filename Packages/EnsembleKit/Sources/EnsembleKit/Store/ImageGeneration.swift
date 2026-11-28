import Foundation
import ImageIO
import Observation

// Image generation: what an engine offers (`EngineImageGeneration`), the cards a session shows for the pictures its
// agent asked for (`GeneratedImage`, `GeneratedImageStore`), and the rules for where a picture may be saved
// (`GeneratedImageFiles`). The `generate_image` agent tool (`AgentTools/AgentToolsCoordinator+Images.swift`) ties them
// together.

// MARK: - Engine

/// A model that makes pictures.
public struct ImageModel: Hashable, Sendable, Identifiable, Codable {
    public var ref: ModelRef
    public var name: String
    public var providerName: String
    /// The model also takes pictures as input (editing).
    public var acceptsImages: Bool
    /// Who pays for a picture. Decides whether Auto asks first.
    public var billing: ModelBilling
    /// False when the provider has no key yet.
    public var available: Bool

    public var id: String { ref.description }

    public init(ref: ModelRef, name: String, providerName: String, acceptsImages: Bool = false, billing: ModelBilling = .apiKey,
                available: Bool = true) {
        self.ref = ref
        self.name = name
        self.providerName = providerName
        self.acceptsImages = acceptsImages
        self.billing = billing
        self.available = available
    }
}

/// One picture to make.
public struct ImageGenerationRequest: Sendable, Equatable {
    public var model: ModelRef
    public var prompt: String
    /// `W:H`, for example `16:9`. Nil lets the model choose (square for most).
    public var aspect: String?
    /// `1K`, `2K` or `4K`. Nil is the model's default.
    public var resolution: String?

    public init(model: ModelRef, prompt: String, aspect: String? = nil, resolution: String? = nil) {
        self.model = model
        self.prompt = prompt
        self.aspect = aspect
        self.resolution = resolution
    }
}

/// The bytes a model returned.
public struct GeneratedImageData: Sendable, Equatable {
    public var data: Data
    /// The media type the engine reported. The file's real format is read from the bytes (`GeneratedImageFiles.check`).
    public var mime: String
    /// What the provider charged, when it says. Nil means it did not report a cost.
    public var costUSD: Double?
    public var inputTokens: Int?
    public var outputTokens: Int?

    public init(data: Data, mime: String, costUSD: Double? = nil, inputTokens: Int? = nil, outputTokens: Int? = nil) {
        self.data = data
        self.mime = mime
        self.costUSD = costUSD
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

/// Why no picture was made or saved.
public enum ImageGenerationError: Error, Equatable, Sendable, LocalizedError {
    /// The engine has no image generation.
    case notSupported
    /// The model or its provider is gone, or the model cannot make pictures.
    case cannotMakeImages(String)
    /// The provider refused or failed the request.
    case provider(String)
    case timedOut(seconds: Int)
    /// The provider answered without a picture.
    case noImage
    /// The bytes are not a PNG, JPEG, WebP or GIF picture.
    case notAPicture
    case tooLarge(bytes: Int)
    case cancelled
    case other(String)

    public var message: String {
        switch self {
        case .notSupported: "This engine cannot make images."
        case .cannotMakeImages(let detail): detail
        case .provider(let detail): detail
        case .timedOut(let seconds): "The image model did not answer within \(seconds) seconds."
        case .noImage: "The image model answered without a picture."
        case .notAPicture: "The image model returned data that is not a PNG, JPEG, WebP or GIF picture."
        case .tooLarge(let bytes):
            "The picture is \(GeneratedImageFiles.sizeText(bytes)), over the \(GeneratedImageFiles.sizeText(GeneratedImageFiles.maxBytes)) limit."
        case .cancelled: "The call was cancelled."
        case .other(let detail): detail
        }
    }

    public var errorDescription: String? { message }

    /// The chosen model is the problem: the card offers "Choose a model".
    public var needsAnotherModel: Bool {
        switch self {
        case .cannotMakeImages, .notSupported: true
        default: false
        }
    }

    /// Asking again could work: the card offers "Try again".
    public var canRetry: Bool {
        switch self {
        case .provider, .timedOut, .noImage, .other: true
        default: false
        }
    }
}

/// Engines that can make pictures. The OpenCode client and the router adopt it; other engines do not.
public protocol EngineImageGeneration: Sendable {
    /// The image models the engine can use now.
    func imageModels() async throws -> [ImageModel]
    /// Makes one picture. Throws `ImageGenerationError`.
    func generateImage(_ request: ImageGenerationRequest) async throws -> GeneratedImageData
}

/// The image model the user chose (`RoutedTask.imageGeneration`), with what the image tool tells the user about it.
public struct ImageRoute: Equatable, Sendable {
    public var model: ModelRef
    public var name: String
    /// Where the prompt is sent.
    public var providerName: String
    public var billing: ModelBilling

    public init(model: ModelRef, name: String, providerName: String, billing: ModelBilling) {
        self.model = model
        self.name = name
        self.providerName = providerName
        self.billing = billing
    }
}

/// What the task routing row for image generation gives the image tool.
public enum ImageRouteAnswer: Equatable, Sendable {
    /// No model is chosen.
    case notSet
    /// The chosen model is no longer offered by the engine.
    case unavailable(name: String)
    case route(ImageRoute)
}

/// What one generated picture used, for the usage ledger.
public struct ImageCostRecord: Equatable, Sendable {
    public var model: ModelRef
    public var billing: ModelBilling
    /// The top-level session whose agent asked.
    public var rootSessionID: String
    public var costUSD: Double
    public var inputTokens: Int
    public var outputTokens: Int

    public init(model: ModelRef, billing: ModelBilling, rootSessionID: String, costUSD: Double, inputTokens: Int = 0,
                outputTokens: Int = 0) {
        self.model = model
        self.billing = billing
        self.rootSessionID = rootSessionID
        self.costUSD = costUSD
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

/// The user's answer to an image card that asks.
public enum ImageApprovalAnswer: String, Sendable {
    case once, always, deny
}

// MARK: - Cards

/// A picture an agent asked for with `generate_image`, shown as a card in its session.
public struct GeneratedImage: Identifiable, Equatable, Sendable, Codable {
    public enum Status: Equatable, Sendable, Codable {
        /// The card asks the user: Allow once, Always in this session, Deny.
        case waitingForApproval
        case generating
        case saved
        case failed(String)
        /// The user said no, or did not answer in time.
        case denied
        /// No image model is chosen, or the chosen one is gone: the card offers "Choose a model".
        case needsModel

        /// Nothing more will happen to the card on its own.
        public var isSettled: Bool {
            switch self {
            case .waitingForApproval, .generating: false
            case .saved, .failed, .denied, .needsModel: true
            }
        }
    }

    public let id: String
    /// The top-level session (a subagent's pictures show in its parent).
    public let sessionID: String
    public var prompt: String
    /// The model the request goes to; nil while none is chosen.
    public var model: ModelRef?
    public var modelName: String
    /// Where the prompt is sent.
    public var providerName: String
    public var billing: ModelBilling?
    public var aspect: String?
    public var resolution: String?
    /// The `path` the agent asked for, as it wrote it.
    public var requestedPath: String?
    /// Where the picture will be saved, shown on the approval card (the extension follows the real format).
    public var destination: String?
    /// The saved file.
    public var path: String?
    /// "PNG", "JPEG", "WebP" or "GIF".
    public var format: String?
    public var byteCount: Int?
    /// What the provider charged, when it said.
    public var costUSD: Double?
    public var status: Status
    /// "Always in this session" is offered (bridges tied to their engine process, in trusted folders).
    public var allowsAlways: Bool
    /// Why "Always in this session" is not offered; nil when it is.
    public var alwaysNote: String?
    /// The request reached the provider (it counts toward the daily limit).
    public var sentToProvider: Bool
    /// "Try again" can run the same request once more.
    public var canRetry: Bool
    /// The chosen model is the problem (it cannot make pictures): the card offers "Choose a model".
    public var needsAnotherModel: Bool
    public let created: Date
    /// The newest transcript item when the call arrived: the card is drawn below it.
    public var anchorItemID: String?
    /// The transcript row of the tool call that asked for the picture, once found: the saved picture hangs on it in
    /// the session's attachments table, which is how it reaches the phone (`SessionStore.attachGeneratedPicture`).
    public var toolItemID: String?

    public init(id: String = UUID().uuidString, sessionID: String, prompt: String, model: ModelRef? = nil, modelName: String = "",
                providerName: String = "", billing: ModelBilling? = nil, aspect: String? = nil, resolution: String? = nil,
                requestedPath: String? = nil, destination: String? = nil, path: String? = nil, format: String? = nil,
                byteCount: Int? = nil, costUSD: Double? = nil, status: Status, allowsAlways: Bool = false,
                alwaysNote: String? = nil, sentToProvider: Bool = false, canRetry: Bool = false,
                needsAnotherModel: Bool = false, created: Date = Date(), anchorItemID: String? = nil, toolItemID: String? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.prompt = prompt
        self.model = model
        self.modelName = modelName
        self.providerName = providerName
        self.billing = billing
        self.aspect = aspect
        self.resolution = resolution
        self.requestedPath = requestedPath
        self.destination = destination
        self.path = path
        self.format = format
        self.byteCount = byteCount
        self.costUSD = costUSD
        self.status = status
        self.allowsAlways = allowsAlways
        self.alwaysNote = alwaysNote
        self.sentToProvider = sentToProvider
        self.canRetry = canRetry
        self.needsAnotherModel = needsAnotherModel
        self.created = created
        self.anchorItemID = anchorItemID
        self.toolItemID = toolItemID
    }

    public static let untrustedNote = "This folder is not trusted, so each image asks."
    public static let claudeOnlyNote = "Always is only offered for Claude sessions, so each image asks."

    /// Who pays, in the card's words.
    public var priceNote: String {
        switch billing {
        case .free?: "Free"
        case .local?: "Runs on this Mac"
        case .subscription?: "Included in your plan"
        case .apiKey?: "Billed to your \(providerName.isEmpty ? "API" : providerName) key"
        case nil: ""
        }
    }
}

/// The image cards of every session, saved so they survive a relaunch (the pictures themselves are files).
/// Pass `fileURL: nil` for a store that lives only in memory (previews, snapshots, tests).
@Observable @MainActor
public final class GeneratedImageStore {
    /// Every card, oldest first.
    public private(set) var records: [GeneratedImage] = []
    /// The last save that failed, in a line.
    public private(set) var saveError: String?

    @ObservationIgnored public private(set) var fileURL: URL?
    /// Requests that reached a provider, by card id, with the card's date. Kept apart from the cards, so the daily limit
    /// still counts a request after a relaunch when its card was taken away, its session deleted, it was still generating
    /// at quit, or it fell past `keepLimit`. The last `sentKeptFor` is kept.
    @ObservationIgnored private var sentRequests: [String: Date] = [:]
    /// Cards kept; the oldest go first.
    public static let keepLimit = 400
    /// How long a request is remembered for the daily limit.
    static let sentKeptFor: TimeInterval = 2 * 86_400

    struct FileBody: Codable {
        var version = 1
        var images: [Wire.Lossy<GeneratedImage>] = []
        /// `sentRequests`; missing in files saved before it was kept.
        var sent: [String: Date]?
    }

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        load()
    }

    /// `~/Library/Application Support/Ensemble/generated-images.json` for the app; nil for previews and test runners.
    nonisolated public static func defaultURL(isPreview: Bool, bundle: Bundle = .main) -> URL? {
        guard !isPreview, bundle.bundleURL.pathExtension == "app" else { return nil }
        return EnsembleSupportFolder.url.appendingPathComponent("generated-images.json")
    }

    /// Sets the file and loads the cards saved in it.
    public func configure(fileURL: URL?) {
        self.fileURL = fileURL
        records = []
        sentRequests = [:]
        saveError = nil
        load()
    }

    // MARK: Reading

    /// A session's cards, oldest first.
    public func images(for sessionID: String) -> [GeneratedImage] {
        records.filter { $0.sessionID == sessionID }
    }

    /// A session's saved pictures, newest first (the Outputs list).
    public func savedImages(for sessionID: String) -> [GeneratedImage] {
        records.filter { $0.sessionID == sessionID && $0.status == .saved && $0.path != nil }.reversed()
    }

    public func image(_ id: String) -> GeneratedImage? {
        records.first { $0.id == id }
    }

    /// Requests that reached a provider on the day `date` is in, across all sessions, cards taken away included.
    public func sentCount(onDayOf date: Date, calendar: Calendar = .autoupdatingCurrent) -> Int {
        var ids = Set(records.filter { $0.sentToProvider && calendar.isDate($0.created, inSameDayAs: date) }.map(\.id))
        for (id, created) in sentRequests where calendar.isDate(created, inSameDayAs: date) { ids.insert(id) }
        return ids.count
    }

    // MARK: Changes

    public func add(_ image: GeneratedImage) {
        records.append(image)
        noteSent(image)
        if records.count > Self.keepLimit { records.removeFirst(records.count - Self.keepLimit) }
        save()
    }

    public func update(_ id: String, _ change: (inout GeneratedImage) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let before = records[index]
        change(&records[index])
        noteSent(records[index])
        if records[index] != before { save() }
    }

    private func noteSent(_ image: GeneratedImage) {
        if image.sentToProvider, sentRequests[image.id] == nil { sentRequests[image.id] = image.created }
    }

    /// Takes a card away. The picture's file stays.
    public func remove(_ id: String) {
        guard records.contains(where: { $0.id == id }) else { return }
        records.removeAll { $0.id == id }
        save()
    }

    /// Drops the cards of a deleted session. The pictures' files stay.
    public func removeAll(sessionID: String) {
        guard records.contains(where: { $0.sessionID == sessionID }) else { return }
        records.removeAll { $0.sessionID == sessionID }
        save()
    }

    /// Replaces every card (snapshots and previews).
    public func replace(_ images: [GeneratedImage]) {
        records = images
        sentRequests = [:]
        for image in images { noteSent(image) }
        save()
    }

    // MARK: File

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let body = try? decoder.decode(FileBody.self, from: data) else { return }
        records = body.images.compactMap(\.value)
        sentRequests = Self.recent(body.sent ?? [:])
    }

    private static func recent(_ sent: [String: Date]) -> [String: Date] {
        let cutoff = Date().addingTimeInterval(-sentKeptFor)
        return sent.filter { $0.value >= cutoff }
    }

    /// Only settled cards are written: a card that was still asking or generating when the app quit has no answer to
    /// come back to.
    private func save() {
        guard let fileURL else { return }
        sentRequests = Self.recent(sentRequests)
        let body = FileBody(images: records.filter(\.status.isSettled).map(Wire.Lossy.init(value:)), sent: sentRequests)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try EnsembleSupportFolder.write(try encoder.encode(body), to: fileURL)
            saveError = nil
        } catch {
            saveError = "Could not save the image list: \(error.localizedDescription)"
        }
    }
}

extension Wire.Lossy: Encodable where T: Encodable {
    init(value: T) { self.value = value }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

// MARK: - Files

/// Why a picture cannot be saved where the agent asked.
public enum GeneratedImagePathProblem: Error, Equatable, Sendable {
    /// The session's folder is missing.
    case noSessionFolder(String)
    /// The path leads outside the session's folder (directly or through a link), or cannot be resolved.
    case outside(String)
    /// A part of the path starts with a dot, or holds an invisible character.
    case hidden(String)
    /// The name is a build, hook or agent instruction file.
    case protected(String)
    /// No path was given and Ensemble has no folder of its own to save into.
    case noDefaultFolder
    case tooManyCopies(String)

    public var message: String {
        switch self {
        case .noSessionFolder(let folder): "The session folder \(folder) does not exist."
        case .outside(let path):
            "path must be inside this session's folder, and \(path) is not. Use a path relative to the folder, or leave path out."
        case .hidden(let path):
            "path must not use hidden files or folders (a name that starts with a dot), and \(path) does. Choose another path."
        case .protected(let name):
            "\(name) is a build, hook or agent instruction file name and cannot be used for a picture. Choose another name."
        case .noDefaultFolder: "Give a path inside this session's folder to save the picture to."
        case .tooManyCopies(let path): "Too many pictures are already named like \(path). Choose another name."
        }
    }
}

/// A picture's real format, read from its bytes.
public struct GeneratedImageFormat: Equatable, Sendable {
    public var mime: String
    public var fileExtension: String
    /// "PNG", "JPEG", "WebP" or "GIF".
    public var name: String
    public var width: Int
    public var height: Int
}

/// Where generated pictures may be saved, and saving them.
///
/// With a `path` from the agent the file stays inside the session's folder: every link is resolved first, no part of
/// the path may start with a dot, the name may not be a build, hook or agent instruction file, the extension is
/// replaced by the picture's real one, and an existing file is never overwritten (`-2`, `-3` are added). Without a
/// path the picture goes to `~/Library/Application Support/Ensemble/Generated Images/<session>/`.
public enum GeneratedImageFiles {
    public static let maxBytes = 20 * 1024 * 1024
    static let folderName = "Generated Images"

    /// Ensemble's own folder for pictures saved without a path; nil outside the app (test runners), so nothing is
    /// ever written to the real folder by a test.
    public static func appFolder(bundle: Bundle = .main) -> URL? {
        guard bundle.bundleURL.pathExtension == "app" else { return nil }
        return EnsembleSupportFolder.url.appendingPathComponent(folderName, isDirectory: true)
    }

    /// The picture's format when the bytes are a PNG, JPEG, WebP or GIF of at most `maxBytes`.
    public static func check(_ data: Data) -> Result<GeneratedImageFormat, ImageGenerationError> {
        guard data.count <= maxBytes else { return .failure(.tooLarge(bytes: data.count)) }
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source) as String? else { return .failure(.notAPicture) }
        let known: [String: (mime: String, ext: String, name: String)] = [
            "public.png": ("image/png", "png", "PNG"),
            "public.jpeg": ("image/jpeg", "jpg", "JPEG"),
            "org.webmproject.webp": ("image/webp", "webp", "WebP"),
            "public.webp": ("image/webp", "webp", "WebP"),
            "com.compuserve.gif": ("image/gif", "gif", "GIF"),
        ]
        guard let format = known[type],
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return .failure(.notAPicture) }
        return .success(GeneratedImageFormat(mime: format.mime, fileExtension: format.ext, name: format.name, width: width,
                                             height: height))
    }

    /// Where a picture would be saved. Nothing is created.
    public static func destination(requested: String?, sessionFolder: String, rootSessionID: String, prompt: String,
                                   fileExtension: String, supportFolder: URL?, now: Date = Date(),
                                   calendar: Calendar = .autoupdatingCurrent) -> Result<URL, GeneratedImagePathProblem> {
        let autoName = "\(stamp(now, calendar: calendar))-\(slug(prompt))"
        let asked = requested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !asked.isEmpty else {
            guard let supportFolder else { return .failure(.noDefaultFolder) }
            let folder = supportFolder.appendingPathComponent(safeFolderName(rootSessionID), isDirectory: true).path
            // Resolved like a requested folder, so `save` can tell a link put in its place later.
            return free(name: autoName, fileExtension: fileExtension, in: WorkspaceTrust.resolvedPath(folder) ?? folder, shown: folder)
        }
        let trimmedFolder = sessionFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        var isDirectory: ObjCBool = false
        guard !trimmedFolder.isEmpty, let base = WorkspaceTrust.resolvedPath(trimmedFolder),
              FileManager.default.fileExists(atPath: base, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failure(.noSessionFolder(sessionFolder))
        }
        // A home shortcut is not expanded: the path is either relative to the folder or absolute.
        guard !asked.hasPrefix("~") else { return .failure(.outside(asked)) }
        let absolute = asked.hasPrefix("/") ? asked : base + "/" + asked
        let standard = (absolute as NSString).standardizingPath
        // A folder (it ends in a slash or already is one) gets a name made from the time and the prompt.
        var namesFolder = asked.hasSuffix("/")
        if !namesFolder, let existing = WorkspaceTrust.resolvedPath(standard) {
            var existingIsDirectory: ObjCBool = false
            namesFolder = FileManager.default.fileExists(atPath: existing, isDirectory: &existingIsDirectory) && existingIsDirectory.boolValue
        }
        let folderPath = namesFolder ? standard : (standard as NSString).deletingLastPathComponent
        let askedName = namesFolder ? nil : (standard as NSString).lastPathComponent
        // Nil for a dangling link, a loop, or a missing part named "..".
        guard let folder = WorkspaceTrust.resolvedPath(folderPath) else { return .failure(.outside(asked)) }
        guard folder == base || folder.hasPrefix(base.hasSuffix("/") ? base : base + "/") else { return .failure(.outside(asked)) }

        let stem = askedName.map { ($0 as NSString).deletingPathExtension } ?? autoName
        guard !stem.isEmpty else { return .failure(.hidden(asked)) }
        let inside = folder == base ? [] : String(folder.dropFirst(base.count)).split(separator: "/").map(String.init)
        for part in inside + [stem] {
            if part.hasPrefix(".") || part.unicodeScalars.contains(where: isIgnorable) { return .failure(.hidden(asked)) }
        }
        for name in [askedName, "\(stem).\(fileExtension)"].compactMap({ $0 }) where isProtectedName(name) {
            return .failure(.protected(name))
        }
        return free(name: stem, fileExtension: fileExtension, in: folder, shown: asked)
    }

    /// Checks the bytes, picks the destination and writes the file. An existing file is never replaced.
    public static func save(_ data: Data, requested: String?, sessionFolder: String, rootSessionID: String, prompt: String,
                            supportFolder: URL?, now: Date = Date()) -> Result<(url: URL, format: GeneratedImageFormat), SaveProblem> {
        let format: GeneratedImageFormat
        switch check(data) {
        case .success(let checked): format = checked
        case .failure(let problem): return .failure(.picture(problem))
        }
        for _ in 0..<5 {
            let target: URL
            switch destination(requested: requested, sessionFolder: sessionFolder, rootSessionID: rootSessionID, prompt: prompt,
                               fileExtension: format.fileExtension, supportFolder: supportFolder, now: now) {
            case .success(let url): target = url
            case .failure(let problem): return .failure(.path(problem))
            }
            let folder = target.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // The folder was checked before it existed: a link put in its place meanwhile must not be followed.
                guard WorkspaceTrust.resolvedPath(folder.path) == folder.path else {
                    return .failure(.path(.outside(requested ?? folder.path)))
                }
                try data.write(to: target, options: [.withoutOverwriting])
                return .success((target, format))
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                // Another picture took the name between the check and the write: pick the next one.
                continue
            } catch {
                return .failure(.write(error.localizedDescription))
            }
        }
        return .failure(.path(.tooManyCopies(requested ?? "")))
    }

    public enum SaveProblem: Error, Equatable, Sendable {
        case picture(ImageGenerationError)
        case path(GeneratedImagePathProblem)
        case write(String)

        public var message: String {
            switch self {
            case .picture(let problem): problem.message
            case .path(let problem): problem.message
            case .write(let detail): "The picture could not be saved: \(detail)"
            }
        }
    }

    // MARK: Names

    /// `name.ext` in `folder`, or `name-2.ext`, `name-3.ext` when taken. `folder` has every link resolved already.
    private static func free(name: String, fileExtension: String, in folder: String, shown: String) -> Result<URL, GeneratedImagePathProblem> {
        let base = URL(fileURLWithPath: folder, isDirectory: true)
        for copy in 1...999 {
            let candidate = base.appendingPathComponent(copy == 1 ? "\(name).\(fileExtension)" : "\(name)-\(copy).\(fileExtension)")
            // `attributesOfItem` does not follow a link, so a dangling link also counts as taken.
            if (try? FileManager.default.attributesOfItem(atPath: candidate.path)) == nil { return .success(candidate) }
        }
        return .failure(.tooManyCopies(shown))
    }

    /// Characters HFS+ drops from names (zero-width and direction marks), as `PermissionRules` treats them.
    private static func isIgnorable(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200C...0x200F, 0x202A...0x202E, 0x206A...0x206F, 0xFEFF: true
        default: false
        }
    }

    /// True for the names edits always ask about (`PermissionRules.protectedFileNames`), in any letter case.
    static func isProtectedName(_ name: String) -> Bool {
        PermissionRules.protectedFileNames.contains { fnmatch($0, name, FNM_CASEFOLD) == 0 }
    }

    static func stamp(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02d-%02d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0,
                      c.second ?? 0)
    }

    /// The first words of the prompt as a file name part: lower-case letters and digits joined by dashes.
    static func slug(_ prompt: String, limit: Int = 40) -> String {
        var words: [String] = []
        var length = 0
        for word in prompt.lowercased().split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }) {
            guard length + word.count + (words.isEmpty ? 0 : 1) <= limit else { break }
            words.append(String(word))
            length += word.count + (words.count == 1 ? 0 : 1)
        }
        return words.isEmpty ? "image" : words.joined(separator: "-")
    }

    static func safeFolderName(_ id: String) -> String {
        let cleaned = String(id.map { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" || $0 == "_" ? $0 : "_" }.prefix(80))
        return cleaned.isEmpty ? "session" : cleaned
    }

    /// "1.3 MB", "12 KB".
    public static func sizeText(_ bytes: Int) -> String {
        if bytes >= 1024 * 1024 { return String(format: "%.1f MB", Double(bytes) / (1024 * 1024)) }
        if bytes >= 1024 { return "\(Int((Double(bytes) / 1024).rounded())) KB" }
        return "\(bytes) bytes"
    }
}
