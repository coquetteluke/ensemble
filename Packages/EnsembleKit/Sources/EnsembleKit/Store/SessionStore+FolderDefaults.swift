import Foundation

/// The default model per folder (`FolderRules`), and why the app chose a session's model (`ModelPickReason`).
extension SessionStore {
    /// The default model per folder.
    public var folderRules: FolderRules { modelChoices.folderRules }

    /// The app's default model: the one in Settings, else the model the store would choose itself. That is the first
    /// model a session can use now (`isUsable`: signed in, not known to lack tools, its local runtime answers), else
    /// the first one that is signed in, the same order `chooseFallbackDefaultModel` picks in. The setting can be empty
    /// after launch (no model was listed yet, or none was signed in), and a new session then must not start on a base
    /// model without tools or on a local model whose runtime is not running while a usable one is listed.
    public var appDefaultModel: ModelRef? {
        defaultModel ?? models.first(where: isUsable)?.ref ?? models.first(where: \.available)?.ref
    }

    /// The model a new session in `directory` starts on when none is picked, and why.
    ///
    /// The folder's own default (or that of the nearest folder above it; a session copy counts as its project folder)
    /// while that model is listed and can run. Else the app's default model (`appDefaultModel`). While no model list is
    /// loaded the folder's default is taken as it is, because nothing says it is gone.
    public func defaultModelChoice(forFolder directory: String) -> (model: ModelRef?, reason: ModelPickReason) {
        let project = SessionWorktreePaths.projectFolder(for: directory)
        let appDefault = appDefaultModel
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

    /// False when a folder's default model cannot be used: it is not listed any more, or cannot run now (no account,
    /// or a model on this Mac whose runtime does not answer or no longer has it, `localProblem(for:)`). New sessions
    /// then start on the app's default model, and Settings says so beside the entry. A model that runs but cannot use
    /// tools is still taken: the user chose it for the folder, and the new session page warns about it (`ModelFit`).
    public func isFolderDefaultUsable(_ model: ModelRef) -> Bool {
        guard !models.isEmpty else { return true }
        guard self.model(for: model)?.available == true else { return false }
        switch localProblem(for: model) {
        case .runtimeNotRunning?, .removedFromRuntime?, .notListedByEngine?: return false
        default: return true
        }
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
