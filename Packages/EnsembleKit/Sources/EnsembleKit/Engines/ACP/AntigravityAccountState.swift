import Foundation

/// What Settings > Accounts says about Google AI (Gemini through Google's `agy`), worked out from what is true now:
/// whether `agy` is installed, whether this run of Ensemble started the Gemini engine, and how many Gemini models
/// that engine lists.
public struct AntigravityAccountState: Equatable, Sendable {
    public enum Availability: Equatable, Sendable {
        /// `agy` was not found.
        case notInstalled
        /// `agy` is there, but Ensemble looked for it at launch and did not find it then.
        case needsRestart
        /// The engine runs and lists no models, which is what a missing sign-in looks like.
        case noModels
        /// Gemini models can be picked.
        case ready(models: Int)
    }

    public var installed: Bool
    /// The Gemini engine is registered with the router in this run.
    public var engineRunning: Bool
    /// Models the store lists for the Gemini engine.
    public var modelCount: Int

    public init(installed: Bool, engineRunning: Bool, modelCount: Int) {
        self.installed = installed
        self.engineRunning = engineRunning
        self.modelCount = modelCount
    }

    public var availability: Availability {
        guard installed else { return .notInstalled }
        guard engineRunning else { return .needsRestart }
        return modelCount > 0 ? .ready(models: modelCount) : .noModels
    }

    /// The word beside the status dot.
    public var statusText: String {
        switch availability {
        case .notInstalled: "Not installed"
        case .needsRestart: "Restart needed"
        case .noModels: "No models"
        case .ready: "Ready"
        }
    }

    /// The sentences under the row's title. Empty when `agy` is not installed: the row shows install steps then.
    public var notes: [String] {
        switch availability {
        case .notInstalled:
            []
        case .needsRestart:
            ["agy was found after Ensemble started. Quit and reopen Ensemble to use Gemini agents."]
        case .noModels:
            ["agy is installed but lists no Gemini models. Run agy once in Terminal to sign in with your Google account, then press Check again."]
        case .ready(let models):
            ["agy uses the Antigravity app's sign-in. If it is not signed in, run agy once in Terminal.",
             models == 1 ? "1 Gemini model is in the model picker." : "\(models) Gemini models are in the model picker."]
        }
    }
}
