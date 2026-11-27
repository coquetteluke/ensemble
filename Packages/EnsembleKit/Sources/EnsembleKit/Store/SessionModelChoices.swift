import Foundation
import Observation

/// A model picked for a session that the fit rules (`ModelFit`) warn about. Nothing has changed yet: it waits for
/// `SessionStore.confirmModelChange` or `cancelModelChange`.
public struct PendingModelSwitch: Hashable, Sendable {
    /// The primary session id.
    public var sessionID: String
    public var model: ModelRef
    /// What will not work on `model`, the most limiting problem first. Never empty.
    public var warnings: [ModelFitWarning]

    public init(sessionID: String, model: ModelRef, warnings: [ModelFitWarning]) {
        self.sessionID = sessionID
        self.model = model
        self.warnings = warnings
    }
}

/// Why a session runs the model it runs, when the app chose it and not the user.
public enum ModelPickReason: Hashable, Sendable {
    /// The default of a folder the session is in (`FolderRules`).
    case folderDefault(folder: String)
    /// The app's default model (Settings, Models).
    case appDefault
    /// The app's default model, because the folder's own default is not listed any more or cannot run now.
    case folderDefaultUnavailable(folder: String, modelName: String)
    /// Picked while the agent was working: it starts with the next message.
    case stagedWhileWorking
    /// Picked in a conversation on another engine: it starts with the next message, from a summary.
    case stagedForAnotherEngine

    /// One short sentence.
    public var line: String {
        switch self {
        case .folderDefault(let folder): "Default model for the folder \(Format.folderName(folder))."
        case .appDefault: "The default model in Settings."
        case .folderDefaultUnavailable(let folder, let modelName):
            "The default model in Settings, because \(modelName), the default for the folder \(Format.folderName(folder)), cannot run now."
        case .stagedWhileWorking: "Picked while the agent was working, so it starts with your next message."
        case .stagedForAnotherEngine: "Runs on another engine, so it starts with your next message from a summary of this conversation."
        }
    }
}

/// A fit problem the user chose to go ahead with: it is not shown again for that model in that session.
struct ModelFitAcknowledgement: Hashable, Sendable {
    /// `ModelBilling.key(for:)` of the model.
    var model: String
    var kind: ModelFitProblem.Kind
    /// For pictures: the pictures it was said about, sorted. Another picture warns again.
    var pictures: [String] = []
}

/// What the store keeps about model choices (`SessionStore.modelChoices`): the default model per folder, model
/// switches held back by a fit warning, fit warnings already answered, and why the app chose a session's model.
@Observable @MainActor
public final class SessionModelChoices {
    /// The default model per folder (`SessionStore.defaultModel(forFolder:)`).
    public let folderRules: FolderRules
    /// Model switches waiting for an answer to their warning, by primary session id.
    public internal(set) var pendingSwitches: [String: PendingModelSwitch] = [:]
    /// Why the app chose each session's model, by primary session id. In memory only: after a restart nothing is
    /// shown, never a wrong reason.
    public internal(set) var pickReasons: [String: ModelPickReason] = [:]
    /// Fit problems answered with "anyway", by primary session id.
    var acknowledged: [String: Set<ModelFitAcknowledgement>] = [:]

    /// `folderRulesURL` nil keeps the folder rules in memory (previews, snapshots, tests).
    public init(folderRulesURL: URL?) {
        folderRules = FolderRules(fileURL: folderRulesURL)
    }

    /// Moves what is kept for a session to the session that replaced it.
    func move(from old: String, to new: String) {
        if let reasons = acknowledged.removeValue(forKey: old) { acknowledged[new, default: []].formUnion(reasons) }
        pendingSwitches[old] = nil
        pickReasons[old] = nil
    }
}
