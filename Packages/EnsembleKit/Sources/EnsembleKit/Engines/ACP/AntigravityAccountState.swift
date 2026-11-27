import Foundation

/// What Settings > Accounts says about Google AI (Gemini through Google's `agy`), worked out from what is true now:
/// whether `agy` is installed, whether this run of Ensemble started the Gemini engine, what that engine's own
/// sign-in check found, and how many Gemini models it lists.
public struct AntigravityAccountState: Equatable, Sendable {
    public enum Availability: Equatable, Sendable {
        /// `agy` was not found.
        case notInstalled
        /// `agy` is there, but Ensemble looks for it at launch and did not find it then.
        case needsRestart
        /// The engine's check says nobody is signed in.
        case notSignedIn
        /// The engine could not check, and says why.
        case problem(String)
        /// The engine runs and lists no models, with no reason given.
        case noModels
        /// Gemini models can be picked.
        case ready(models: Int)
    }

    public var installed: Bool
    /// The Gemini engine is registered with the router in this run.
    public var engineRunning: Bool
    /// The engine's own sign-in check; nil when it could not tell.
    public var signedIn: Bool?
    /// Why the check could not tell.
    public var problem: String?
    /// Models the store lists for the Gemini engine.
    public var modelCount: Int

    public init(installed: Bool, engineRunning: Bool, signedIn: Bool? = nil, problem: String? = nil, modelCount: Int) {
        self.installed = installed
        self.engineRunning = engineRunning
        self.signedIn = signedIn
        self.problem = problem
        self.modelCount = modelCount
    }

    public var availability: Availability {
        guard installed else { return .notInstalled }
        guard engineRunning else { return .needsRestart }
        if signedIn == false { return .notSignedIn }
        if modelCount > 0 { return .ready(models: modelCount) }
        if let problem, !problem.isEmpty { return .problem(problem) }
        return .noModels
    }

    /// True when Gemini agents can be started now.
    public var isReady: Bool {
        if case .ready = availability { return true }
        return false
    }

    /// The words beside the status dot.
    public var statusText: String {
        switch availability {
        case .notInstalled: "Not installed"
        case .needsRestart: "Restart needed"
        case .notSignedIn: "Not signed in"
        case .problem: "Could not check"
        case .noModels: "No models"
        case .ready: signedIn == true ? "Signed in" : "Ready"
        }
    }

    /// The sentences under the row's title. Empty when `agy` is not installed: the row shows install steps then.
    public var notes: [String] {
        switch availability {
        case .notInstalled:
            []
        case .needsRestart:
            ["agy was found after Ensemble started. Quit and reopen Ensemble to use Gemini agents."]
        case .notSignedIn:
            ["Run agy in Terminal and sign in with your Google account, then press Check again."]
        case .problem(let problem):
            ["agy could not be checked: \(problem)"]
        case .noModels:
            ["agy is running but lists no Gemini models. Press Check again."]
        case .ready(let models):
            [models == 1 ? "1 Gemini model is in the model picker, on your Google AI plan."
                : "\(models) Gemini models are in the model picker, on your Google AI plan."]
        }
    }
}
