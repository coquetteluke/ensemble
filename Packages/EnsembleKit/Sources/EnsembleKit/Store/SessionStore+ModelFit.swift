import Foundation

/// The fit rules (`ModelFit`) applied to the store's models and sessions: what will not work when the next message
/// goes out, when a session moves to another model, and when a new session starts on a model. Nothing here blocks
/// anything: callers show the warnings and let the user go ahead.
extension SessionStore {
    /// How a session uses its model: a hidden helper needs no tools, an agent does.
    public func modelUse(for session: SessionModel) -> ModelUse {
        if hiddenSessionIDs.contains(session.id) { return .helper }
        if !(sessionAgentIDs[session.id] ?? []).isEmpty { return .roomMember }
        return .agentSession
    }

    /// What will not work on `model` with `request`, each with the best model the user has instead: one of the same
    /// maker, else the app's default model. Empty for a model the store does not list (nothing is known about it).
    /// `leavingOut` is never offered as the alternative (the model a session is on, when it is about to leave it).
    public func fitWarnings(for model: ModelRef?, sending request: ModelFitRequest, leavingOut: ModelRef? = nil) -> [ModelFitWarning] {
        guard let info = self.model(for: model) else { return [] }
        // Only a model that can run now is offered: the engine keeps listing the models of a runtime that stopped.
        let offered = models.filter { candidate in
            if let leavingOut, ModelFit.same(candidate.ref, leavingOut) { return false }
            return localProblem(for: candidate.ref) == nil
        }
        return ModelFit.warnings(for: info, sending: request, among: offered, appDefault: appDefaultModel)
    }

    /// What will not work when a new session starts on `model`.
    public func fitWarnings(forNewSessionOn model: ModelRef?) -> [ModelFitWarning] {
        fitWarnings(for: model, sending: ModelFitRequest(use: .agentSession))
    }

    /// What will not work when the next message, with `files` attached, goes to the session's model (the staged one
    /// when a switch waits for the next message). Problems the user already went ahead with are left out.
    public func fitWarnings(forNextMessageIn sessionID: String, files: [URL] = []) -> [ModelFitWarning] {
        let primaryID = primarySessionID(for: sessionID)
        guard let session = byID[primaryID], let model = effectiveModel(for: session) else { return [] }
        let found = fitWarnings(for: model, sending: fitRequest(for: session, on: model, files: files))
        return unanswered(found, in: primaryID, files: files)
    }

    /// What would not work if the session moved to `model` now, with `files` attached to the next message. Empty for
    /// the model the session is on or has staged: the warning for that one is `fitWarnings(forNextMessageIn:files:)`.
    public func fitWarnings(forSwitching sessionID: String, to model: ModelRef, files: [URL] = []) -> [ModelFitWarning] {
        let primaryID = primarySessionID(for: sessionID)
        guard let session = byID[primaryID] else { return [] }
        if let shown = effectiveModel(for: session), ModelFit.same(shown, model) { return [] }
        if let active = session.info.model, ModelFit.same(active, model) { return [] }
        // Keeping the model the session is on is its own answer, so it is not also the model to switch to.
        let found = fitWarnings(for: model, sending: fitRequest(for: session, on: model, files: files), leavingOut: session.info.model)
        return unanswered(found, in: primaryID, files: files)
    }

    /// Goes ahead with `warnings` in a session: they are not shown again for that model there. A picture warning is
    /// only put away for the pictures in `files`, so another picture warns again.
    public func acknowledgeFit(_ warnings: [ModelFitWarning], in sessionID: String, files: [URL] = []) {
        let primaryID = primarySessionID(for: sessionID)
        for warning in warnings {
            modelChoices.acknowledged[primaryID, default: []].insert(acknowledgement(of: warning, files: files))
        }
    }

    // MARK: Parts

    /// What the session's next message asks of `model`.
    func fitRequest(for session: SessionModel, on model: ModelRef, files: [URL]) -> ModelFitRequest {
        var tokens: Int?
        // A model on another engine starts from a summary, so the length of this conversation says nothing about it.
        if let used = session.context?.usedTokens, used > 0,
           session.info.model.map({ runsOnSameEngine($0, model) }) ?? true {
            tokens = used
        }
        let hasPictures = !Self.pictures(in: files).isEmpty && !picturesAreDescribed(for: session, on: model)
        return ModelFitRequest(use: modelUse(for: session), hasPictures: hasPictures, conversationTokens: tokens)
    }

    /// True when pictures sent to `model` in `session` go to the Describe pictures route instead (`describedPictures`),
    /// so a model that cannot read them still gets their description.
    func picturesAreDescribed(for session: SessionModel, on model: ModelRef) -> Bool {
        #if os(macOS)
        guard !hiddenSessionIDs.contains(session.id), let vision = route(for: .describePictures).model else { return false }
        return !vision.isSameModel(as: model)
        #else
        return false
        #endif
    }

    private func unanswered(_ warnings: [ModelFitWarning], in primaryID: String, files: [URL]) -> [ModelFitWarning] {
        guard let answered = modelChoices.acknowledged[primaryID], !answered.isEmpty else { return warnings }
        return warnings.filter { !answered.contains(acknowledgement(of: $0, files: files)) }
    }

    private func acknowledgement(of warning: ModelFitWarning, files: [URL]) -> ModelFitAcknowledgement {
        ModelFitAcknowledgement(model: ModelBilling.key(for: warning.model), kind: warning.problem.kind,
                                pictures: warning.problem.kind == .cannotReadPictures ? Self.pictures(in: files) : [])
    }

    /// The paths of the pictures among `files`, sorted.
    static func pictures(in files: [URL]) -> [String] {
        MessageAttachments.forFiles(files).filter { $0.kind == .image }.compactMap(\.path).sorted()
    }
}
