#if os(macOS)
import Foundation

// The `generate_image` tool: an agent on any model asks for a picture, and Ensemble sends the request to the image model
// the user chose (`RoutedTask.imageGeneration`). The coordinator owns the approval because only it knows the model, who
// pays and where the prompt goes; the engines let this one tool through without a prompt of their own.
//
// One call, in order: Plan refuses; no model chosen refuses with one sentence saying where to choose one; the save path
// is checked; the per-turn and daily limits and the provider's spending cap are checked; the user is asked when the mode
// asks for it (`ImageGenerationPolicy`); the request goes out; the bytes are checked and saved; the cost is booked. The
// call blocks until the file is written and answers with its full path. The picture's bytes are not returned to the
// agent: it can open the file, and megabytes of base64 stay out of the engine's transcript.
extension AgentToolsCoordinator {
    static let noImageModel = "No image model is set. Tell the user to choose one in Settings, Models, Task routing."
    static let cancelledCall = "The call was cancelled."

    /// True while an image model is chosen and offered: the tool list then asks agents to use `generate_image` instead
    /// of an image tool of their own. A chosen model that is gone counts as none, since the tool would refuse.
    public func imageRouteIsSet() async -> Bool {
        if case .route = environment.imageRoute() { return true }
        return false
    }

    // MARK: Cards

    /// A session's image cards, oldest first.
    public func imageCards(for sessionID: String) -> [GeneratedImage] {
        images.images(for: sessionID)
    }

    /// The user's answer to an image card that asks.
    public func answerImage(_ cardID: String, _ answer: ImageApprovalAnswer) {
        imageWaiters.removeValue(forKey: cardID)?.resume(returning: answer)
    }

    /// Takes an image card away (a waiting one is denied first). A saved picture's file stays.
    public func dismissImage(_ cardID: String) {
        answerImage(cardID, .deny)
        images.remove(cardID)
    }

    /// "Try again" on a failed card, and "Make it now" on a card that had no model once one is chosen: the same
    /// request runs once more, without a new tool call; "Try again" keeps the card's model. The user pressed the
    /// button, so nobody is asked again; Plan and the limits still apply. The agent is not told: the picture shows in
    /// the conversation.
    public func retryImage(_ cardID: String) async {
        guard let card = images.image(cardID), card.status != .generating, card.status != .waitingForApproval,
              card.status != .saved else { return }
        guard let session = environment.session(card.sessionID) else {
            images.update(cardID) { $0.status = .failed("The session this picture was for is gone.") }
            return
        }
        if session.permissionMode == .plan {
            images.update(cardID) { $0.status = .failed(ImageGenerationPolicy.planRefusal) }
            return
        }
        switch environment.imageRoute() {
        case .notSet:
            images.update(cardID) { $0.status = .needsModel }
            return
        case .unavailable(let name):
            images.update(cardID) {
                $0.status = .needsModel
                $0.modelName = name
            }
            return
        case .route(let route):
            // "Try again" goes to the model the card names, which the user saw (and approved); only a card that had no
            // model, or whose model cannot make pictures, takes the one chosen in Settings now.
            if card.canRetry, card.model != nil, !card.needsAnotherModel { break }
            images.update(cardID) {
                $0.model = route.model
                $0.modelName = route.name
                $0.providerName = route.providerName
                $0.billing = route.billing
                $0.needsAnotherModel = false
            }
        }
        _ = await runImage(cardID, turn: session.turn)
    }

    /// A session was archived or deleted: its waiting cards are denied and its "Always" is forgotten. Saved cards stay
    /// (an archived session can come back); the app drops a deleted session's cards with `images.removeAll`.
    func forgetImages(_ sessionID: String) {
        imageGrants.remove(sessionID)
        for card in images.images(for: sessionID) where card.status == .waitingForApproval {
            answerImage(card.id, .deny)
        }
    }

    // MARK: The call

    /// One `generate_image` call. `session` is the top-level session (cards, limits and the cost belong to it), `own`
    /// the caller, which may be its subagent. `grants` is false for bridges that cannot be tied to one engine process
    /// (agy and OpenCode): then "Always in this session" is neither offered nor used.
    func generateImage(_ input: GenerateImageInput, session: AgentToolsEnvironment.Session, own: AgentToolsEnvironment.Session,
                       grants: Bool) async -> AgentToolResult {
        guard !Task.isCancelled else { return .refused(Self.cancelledCall) }
        if Self.strictMode(own, session) == .plan { return .refused(ImageGenerationPolicy.planRefusal) }
        let anchor = environment.latestItemID(session.id)

        let route: ImageRoute
        switch environment.imageRoute() {
        case .notSet:
            noteNeedsModel(input, session: session, modelName: "", anchor: anchor)
            return .refused(Self.noImageModel)
        case .unavailable(let name):
            noteNeedsModel(input, session: session, modelName: name, anchor: anchor)
            return .refused("\(name), the image model chosen in Ensemble, is no longer available. "
                + "Tell the user to choose another in Settings, Models, Task routing.")
        case .route(let found):
            route = found
        }

        // The path is checked before anyone is asked. The extension is a guess until the bytes are in.
        let preview: URL
        switch GeneratedImageFiles.destination(requested: input.path, sessionFolder: session.directory, rootSessionID: session.id,
                                               prompt: input.prompt, fileExtension: "png",
                                               supportFolder: environment.generatedImagesFolder(), now: now(), calendar: calendar) {
        case .success(let url): preview = url
        case .failure(let problem): return .refused(problem.message)
        }

        if let refusal = imageLimitRefusal(session: session.id, turn: session.turn) { return .refused(refusal.message) }
        var card = GeneratedImage(sessionID: session.id, prompt: input.prompt, model: route.model, modelName: route.name,
                                  providerName: route.providerName, billing: route.billing, aspect: input.aspect,
                                  resolution: input.resolution, requestedPath: input.path, destination: preview.path,
                                  status: .generating, created: now(), anchorItemID: anchor)
        if let capRefusal = environment.spendingRefusal(route.model) {
            card.status = .failed(capRefusal)
            images.add(card)
            return .refused(capRefusal + " No picture was made.")
        }

        // "Always in this session" works like the browser's "Always for this site": only through a bridge tied to its
        // engine process, and only while the folder is trusted.
        let allowsAlways = grants && environment.isTrusted(session.directory)
        card.allowsAlways = allowsAlways
        card.alwaysNote = allowsAlways ? nil : (grants ? GeneratedImage.untrustedNote : GeneratedImage.claudeOnlyNote)
        let granted = allowsAlways && imageGrants.contains(session.id)
        switch ImageGenerationPolicy.decision(mode: Self.strictMode(own, session), billing: route.billing, granted: granted) {
        case .refuse(let reason):
            return .refused(reason)
        case .run:
            images.add(card)
        case .ask:
            card.status = .waitingForApproval
            images.add(card)
            switch await askImage(card.id) {
            case .deny:
                images.update(card.id) { $0.status = .denied }
                return .refused(Task.isCancelled ? Self.cancelledCall : "The user did not allow this picture.")
            case .always:
                if allowsAlways { imageGrants.insert(session.id) }
            case .once:
                break
            }
            // The user may have switched to Plan while the card was open.
            let current = environment.session(session.id) ?? session
            if Self.strictMode(environment.session(own.id) ?? own, current) == .plan {
                images.update(card.id) { $0.status = .failed(ImageGenerationPolicy.planRefusal) }
                return .refused(ImageGenerationPolicy.planRefusal)
            }
        }
        guard !Task.isCancelled else {
            images.update(card.id) { $0.status = .failed(Self.cancelledCall) }
            return .refused(Self.cancelledCall)
        }
        return await runImage(card.id, turn: (environment.session(session.id) ?? session).turn)
    }

    /// Sends a card's request, saves the picture and books its cost. Used by the tool call and by "Try again".
    func runImage(_ cardID: String, turn: String) async -> AgentToolResult {
        guard let card = images.image(cardID), let model = card.model else { return .refused(Self.noImageModel) }
        func fail(_ message: String, retry: Bool = false, anotherModel: Bool = false) -> AgentToolResult {
            images.update(cardID) {
                $0.status = .failed(message)
                $0.canRetry = retry
                $0.needsAnotherModel = anotherModel
            }
            return .refused(message)
        }
        guard let session = environment.session(card.sessionID) else { return fail("The session this picture was for is gone.") }
        // The path is checked before anything is sent, here too: a card that had no model when the call came was never
        // checked, and the folder can change while a card waits.
        if case .failure(let problem) = GeneratedImageFiles.destination(
            requested: card.requestedPath, sessionFolder: session.directory, rootSessionID: card.sessionID, prompt: card.prompt,
            fileExtension: "png", supportFolder: environment.generatedImagesFolder(), now: now(), calendar: calendar) {
            return fail(problem.message)
        }
        // Counted here, after any approval, so a denied card uses none of the allowance.
        let day = imageDayKey()
        imageLimiter.seed(day: day, count: images.sentCount(onDayOf: now(), calendar: calendar))
        if let refusal = imageLimiter.admit(session: card.sessionID, turn: turn, day: day, perDay: environment.imagesPerDay()) {
            return fail(refusal.message)
        }
        if let capRefusal = environment.spendingRefusal(model) { return fail(capRefusal) }
        images.update(cardID) {
            $0.status = .generating
            $0.sentToProvider = true
            $0.canRetry = false
            $0.needsAnotherModel = false
        }

        let request = ImageGenerationRequest(model: model, prompt: card.prompt, aspect: card.aspect, resolution: card.resolution)
        let made: GeneratedImageData
        switch await generateWithDeadline(request) {
        case .success(let data):
            made = data
        case .failure(let error):
            if error.needsAnotherModel {
                let detail = error == .notSupported ? "" : " " + error.message
                return fail("\(card.modelName) cannot make images.\(detail)", anotherModel: true)
            }
            return fail(error.message, retry: error.canRetry)
        }
        // The provider was paid whether or not the file can be saved.
        environment.recordImageCost(ImageCostRecord(model: model, billing: card.billing ?? .apiKey, rootSessionID: card.sessionID,
                                                    costUSD: made.costUSD ?? 0, inputTokens: made.inputTokens ?? 0,
                                                    outputTokens: made.outputTokens ?? 0))
        // Checking and writing up to 20 MB stays off the main actor.
        let (bytes, requested, folder, root, prompt) = (made.data, card.requestedPath, session.directory, card.sessionID, card.prompt)
        let (support, savedAt) = (environment.generatedImagesFolder(), now())
        let outcome = await Task.detached(priority: .userInitiated) {
            GeneratedImageFiles.save(bytes, requested: requested, sessionFolder: folder, rootSessionID: root, prompt: prompt,
                                     supportFolder: support, now: savedAt)
        }.value
        switch outcome {
        case .failure(let problem):
            images.update(cardID) { $0.costUSD = made.costUSD }
            return fail(problem.message)
        case .success(let saved):
            images.update(cardID) {
                $0.status = .saved
                $0.path = saved.url.path
                $0.destination = saved.url.path
                $0.format = saved.format.name
                $0.byteCount = made.data.count
                $0.costUSD = made.costUSD
            }
            environment.imageSaved(cardID)
            let cost = made.costUSD.map { " Cost: \(Format.usd($0))." } ?? ""
            return .text("Saved image: \(saved.url.path) (\(saved.format.name), \(GeneratedImageFiles.sizeText(made.data.count))). "
                + "Model: \(card.modelName).\(cost) The user sees it in the conversation.")
        }
    }

    // MARK: Pieces

    /// The stricter of the caller's own mode and its top-level session's.
    static func strictMode(_ own: AgentToolsEnvironment.Session, _ session: AgentToolsEnvironment.Session) -> PermissionMode {
        own.permissionMode.autonomyRank <= session.permissionMode.autonomyRank ? own.permissionMode : session.permissionMode
    }

    private func imageDayKey() -> String {
        UsageLedger.dayKey(now(), calendar: calendar)
    }

    /// Why one more picture may not be made now, or nil. Nothing is counted.
    private func imageLimitRefusal(session: String, turn: String) -> ImageGenerationLimiter.Refusal? {
        let day = imageDayKey()
        imageLimiter.seed(day: day, count: images.sentCount(onDayOf: now(), calendar: calendar))
        return imageLimiter.refusal(session: session, turn: turn, day: day, perDay: environment.imagesPerDay())
    }

    /// One card per session says no model is chosen; a repeated call replaces it instead of piling cards up.
    private func noteNeedsModel(_ input: GenerateImageInput, session: AgentToolsEnvironment.Session, modelName: String, anchor: String?) {
        for old in images.images(for: session.id) where old.status == .needsModel { images.remove(old.id) }
        images.add(GeneratedImage(sessionID: session.id, prompt: input.prompt, modelName: modelName, aspect: input.aspect,
                                  resolution: input.resolution, requestedPath: input.path, status: .needsModel, created: now(),
                                  anchorItemID: anchor))
    }

    /// Waits for the user's answer to a card (deny after `permissionTimeout` or when the call is cancelled).
    private func askImage(_ cardID: String) async -> ImageApprovalAnswer {
        let timeout = permissionTimeout
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.answerImage(cardID, .deny)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .deny)
                } else {
                    imageWaiters[cardID] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.answerImage(cardID, .deny) }
        }
    }

    /// Which of the two finished first: the model's answer or the deadline.
    @MainActor private final class ImageRace {
        var finished = false
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?
    }

    /// The engine's answer, or a clear failure after `imageTimeout` even if the engine never returns.
    private func generateWithDeadline(_ request: ImageGenerationRequest) async -> Result<GeneratedImageData, ImageGenerationError> {
        let generate = environment.generateImage
        let timeout = imageTimeout
        let race = ImageRace()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<GeneratedImageData, ImageGenerationError>, Never>) in
                race.work = Task { @MainActor in
                    let result = await generate(request)
                    guard !race.finished else { return }
                    race.finished = true
                    race.timer?.cancel()
                    continuation.resume(returning: result)
                }
                race.timer = Task { @MainActor in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled, !race.finished else { return }
                    race.finished = true
                    race.work?.cancel()
                    continuation.resume(returning: .failure(.timedOut(seconds: Int(timeout.components.seconds))))
                }
            }
        } onCancel: {
            Task { @MainActor in race.work?.cancel() }
        }
    }
}
#endif
