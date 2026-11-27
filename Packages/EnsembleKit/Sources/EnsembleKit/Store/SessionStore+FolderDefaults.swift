import Foundation

/// The default model per folder (`FolderRules`), and why the app chose a session's model (`ModelPickReason`).
extension SessionStore {
    /// The default model per folder.
    public var folderRules: FolderRules { modelChoices.folderRules }

    /// The model a new session in `directory` starts on when none is picked, and why.
    ///
    /// The folder's own default (or that of the nearest folder above it; a session copy counts as its project folder)
    /// while that model is listed and can run. Else the app's default model, and without one the first model that can
    /// run. While no model list is loaded the folder's default is taken as it is, because nothing says it is gone.
    public func defaultModelChoice(forFolder directory: String) -> (model: ModelRef?, reason: ModelPickReason) {
        let project = SessionWorktreePaths.projectFolder(for: directory)
        let appDefault = defaultModel ?? models.first(where: \.available)?.ref
        guard let entry = folderRules.rule(for: project), let wanted = entry.rule.defaultModel else {
            return (appDefault, .appDefault)
        }
        guard isFolderDefaultUsable(wanted) else {
            return (appDefault, .folderDefaultUnavailable(folder: entry.folder, modelName: modelName(wanted)))
        }
        return (wanted, .folderDefault(folder: entry.folder))
    }

    /// The model a new session in `directory` starts on when none is picked (`defaultModelChoice(forFolder:)`).
    public func defaultModel(forFolder directory: String) -> ModelRef? {
        defaultModelChoice(forFolder: directory).model
    }

    /// False when a folder's default model cannot be used: it is not listed any more, or cannot run now. New sessions
    /// then start on the app's default model, and Settings says so beside the entry.
    public func isFolderDefaultUsable(_ model: ModelRef) -> Bool {
        models.isEmpty || self.model(for: model)?.available == true
    }

    // MARK: Why this model

    /// Why the app chose the model `session` shows, in one sentence. Nil when the user picked it, and when it is not
    /// known any more (after a restart).
    public func modelPickReason(for session: SessionModel) -> ModelPickReason? {
        if let staged = pendingNextModel[session.id] {
            guard let current = session.info.model else { return .stagedWhileWorking }
            return runsOnSameEngine(current, staged) ? .stagedWhileWorking : .stagedForAnotherEngine
        }
        return modelChoices.pickReasons[session.id]
    }

    /// Records why the app chose a session's model. Picking a model by hand clears it (`requestModelChange`).
    public func noteModelPick(_ reason: ModelPickReason?, for sessionID: String) {
        modelChoices.pickReasons[primarySessionID(for: sessionID)] = reason
    }

    /// True when a session on `current` can switch to `target` in place: both run on one engine, so the conversation
    /// is carried over as it is. Engines that cannot tell count as one engine.
    func runsOnSameEngine(_ current: ModelRef, _ target: ModelRef) -> Bool {
        guard let router = engine as? EngineRouter else { return true }
        return router.registration(forProvider: current.providerID).id == router.registration(forProvider: target.providerID).id
    }
}
