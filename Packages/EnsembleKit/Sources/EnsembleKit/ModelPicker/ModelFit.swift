import Foundation

// Whether a model can do what is about to be asked of it, decided from the facts the engines report about each model
// (`ModelInfo.supportsTools`, `.inputKinds`, `.contextLimit`). Pure rules: no engine, no store, no view.
//
// A fact the engine did not report (nil) is never a problem: only what is known to be missing is named. Each problem
// comes with the model to use instead, picked from the models the user already has.

/// How a model is about to be used.
public enum ModelUse: String, Hashable, Sendable, CaseIterable {
    /// A session the user talks to. The model reads files, runs commands and edits, all through tool calls.
    case agentSession
    /// An agent in a room. It works through the same tool calls.
    case roomMember
    /// One answer with nothing to act on: a second opinion, a commit message, a side question.
    case helper

    /// Agent work is done through tool calls. One answer needs none.
    public var needsTools: Bool { self != .helper }
}

/// What is about to be sent to a model.
public struct ModelFitRequest: Hashable, Sendable {
    public var use: ModelUse
    /// A picture is attached to the message.
    public var hasPictures: Bool
    /// Tokens of the conversation the model will be given. Nil when not known, and when the conversation is not carried
    /// over as it is (a model on another engine gets a short summary instead).
    public var conversationTokens: Int?

    public init(use: ModelUse = .agentSession, hasPictures: Bool = false, conversationTokens: Int? = nil) {
        self.use = use
        self.hasPictures = hasPictures
        self.conversationTokens = conversationTokens
    }
}

/// One thing a model cannot do with what is about to be sent.
public enum ModelFitProblem: Hashable, Sendable {
    /// The model cannot call tools, and the use needs them.
    case noTools
    /// A picture is attached and the model reads no pictures.
    case cannotReadPictures
    /// The conversation holds more tokens than the model's window.
    case conversationTooLong(used: Int, window: Int)

    /// The problem without its numbers.
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        case noTools, cannotReadPictures, conversationTooLong
    }

    public var kind: Kind {
        switch self {
        case .noTools: .noTools
        case .cannotReadPictures: .cannotReadPictures
        case .conversationTooLong: .conversationTooLong
        }
    }
}

/// A problem in words, with the model to use instead.
public struct ModelFitWarning: Hashable, Sendable, Identifiable {
    /// The model that has the problem.
    public var model: ModelRef
    public var problem: ModelFitProblem
    /// One sentence that names the model and what will not work.
    public var sentence: String
    /// The best model the user already has without the problem, or nil when there is none.
    public var alternative: ModelInfo?
    /// False when the message cannot do its job on this model whatever is sent (`ModelFit.canSendAnyway`).
    public var canSendAnyway: Bool

    public var id: String { "\(ModelBilling.key(for: model))|\(problem.kind.rawValue)" }

    public init(model: ModelRef, problem: ModelFitProblem, sentence: String, alternative: ModelInfo?, canSendAnyway: Bool) {
        self.model = model
        self.problem = problem
        self.sentence = sentence
        self.alternative = alternative
        self.canSendAnyway = canSendAnyway
    }
}

public enum ModelFit {
    /// What `model` cannot do with `request`, the most limiting problem first. Empty when everything known fits.
    public static func problems(for model: ModelInfo, sending request: ModelFitRequest) -> [ModelFitProblem] {
        var found: [ModelFitProblem] = []
        if request.use.needsTools, model.supportsTools == false {
            found.append(.noTools)
        }
        if request.hasPictures, let kinds = model.inputKinds, !kinds.contains(where: isPictureKind) {
            found.append(.cannotReadPictures)
        }
        if let used = request.conversationTokens, let window = model.contextLimit, window > 0, used > window {
            found.append(.conversationTooLong(used: used, window: window))
        }
        return found
    }

    /// The model to offer instead of `model` for `problem`, or nil.
    ///
    /// A candidate is listed and can run now, is not `model`, is known not to have `problem`, and has no known problem
    /// of its own with `request`. Models of the same maker come first (of the same provider when the maker is not
    /// recognised): those of the same provider first, then in list order. After them the app's default model. Nothing
    /// else is offered.
    public static func alternative(to problem: ModelFitProblem, for model: ModelInfo, sending request: ModelFitRequest,
                                   among models: [ModelInfo], appDefault: ModelRef?) -> ModelInfo? {
        let usable = models.filter { candidate in
            candidate.available && !same(candidate.ref, model.ref) && solves(problem, candidate)
                && problems(for: candidate, sending: request).isEmpty
        }
        let maker = ModelCatalog.identity(of: model).maker
        let family = usable.filter { candidate in
            if let maker { return ModelCatalog.identity(of: candidate).maker == maker }
            return candidate.ref.providerID == model.ref.providerID
        }
        if let pick = family.first(where: { $0.ref.providerID == model.ref.providerID }) ?? family.first {
            return pick
        }
        guard let appDefault else { return nil }
        return usable.first { same($0.ref, appDefault) }
    }

    /// Every problem of `model` with `request`, in words, each with its alternative.
    public static func warnings(for model: ModelInfo, sending request: ModelFitRequest, among models: [ModelInfo],
                                appDefault: ModelRef?) -> [ModelFitWarning] {
        problems(for: model, sending: request).map { problem in
            ModelFitWarning(model: model.ref, problem: problem,
                            sentence: sentence(for: problem, modelName: model.name, use: request.use),
                            alternative: alternative(to: problem, for: model, sending: request, among: models, appDefault: appDefault),
                            canSendAnyway: canSendAnyway(problem))
        }
    }

    /// One sentence: the model and what will not work.
    public static func sentence(for problem: ModelFitProblem, modelName: String, use: ModelUse) -> String {
        switch problem {
        case .noTools:
            use == .roomMember ? "\(modelName) cannot use tools, so it cannot work as an agent in a room."
                : "\(modelName) cannot use tools, so it cannot work as an agent."
        case .cannotReadPictures:
            "\(modelName) cannot read pictures."
        case .conversationTooLong(let used, let window):
            "This conversation is longer than \(modelName) can read (\(Format.tokens(used)) of \(Format.tokens(window)) tokens)."
        }
    }

    /// Whether sending can still work with the problem. Without tools there is no agent work to send for. A picture
    /// the model cannot read still leaves the text, and a conversation that is too long can still be answered when the
    /// engine shortens it first.
    public static func canSendAnyway(_ problem: ModelFitProblem) -> Bool {
        switch problem {
        case .noTools: false
        case .cannotReadPictures, .conversationTooLong: true
        }
    }

    // MARK: Facts

    /// True when `candidate` is known not to have `problem`. An unknown fact is not enough to recommend a model.
    static func solves(_ problem: ModelFitProblem, _ candidate: ModelInfo) -> Bool {
        switch problem {
        case .noTools:
            candidate.supportsTools == true
        case .cannotReadPictures:
            candidate.inputKinds?.contains(where: isPictureKind) == true
        case .conversationTooLong(let used, _):
            candidate.contextLimit.map { $0 >= used } ?? false
        }
    }

    static func isPictureKind(_ kind: String) -> Bool { kind.lowercased() == "image" }

    /// The same model whatever its variant (an effort level is a variant of one model).
    static func same(_ a: ModelRef, _ b: ModelRef) -> Bool { a.providerID == b.providerID && a.id == b.id }
}
