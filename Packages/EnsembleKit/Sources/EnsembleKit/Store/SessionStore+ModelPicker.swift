import Foundation

// The store's side of the model picker and of the iPhone's model list: which rows are greyed out and why, and which
// models the phone is offered.

extension SessionStore {
    /// The picker's marks on `choice`'s row, for `route` (the choice's primary route when nil): what its local runtime
    /// says, when `localModels` looks at it, and what it cannot do for the job. The job is the next message of
    /// `session`, or a new agent session when `session` is nil. Attached files are not known here, so pictures are left
    /// out; the fit bar above the message box covers them.
    public func pickerMarks(for choice: ModelChoice, route: ModelRoute? = nil, session: SessionModel?) -> ModelPickerMarks {
        guard let route = route ?? choice.primary else { return .none }
        let info = model(for: route.ref)
        let use = session.map(modelUse(for:)) ?? .agentSession
        var local: LocalModel?
        var runtime: LocalRuntime?
        var problem: LocalModelProblem?
        if let center = localModels, let status = center.status(for: route.ref.providerID) {
            if route.billing == .local {
                runtime = status.server.runtime
                local = center.model(for: route.ref)
                problem = center.problem(for: route.ref, engine: info)
            } else if !status.isRunning {
                // A model the runtime only passes on (an Ollama cloud model) still needs it running, as `isUsable` says.
                problem = .runtimeNotRunning(runtime: status.server.name)
            }
        }
        var fit: [ModelFitProblem] = []
        if var judged = info {
            // A model on this Mac is judged by the context its runtime runs it with, often far below the engine's number.
            if let running = local?.runningContext, running > 0 { judged.contextLimit = running }
            let request = session.map { fitRequest(for: $0, on: route.ref, files: []) } ?? ModelFitRequest(use: use)
            fit = ModelFit.problems(for: judged, sending: request)
        }
        return ModelPickerMarks.marks(name: choice.name, local: local, runtime: runtime, problem: problem, fit: fit, use: use)
    }

    /// The models the iPhone offers: one per model the picker lists, in folder order, each with who pays for it.
    /// Models whose provider is not set up are left out, and so are models on this Mac that a session cannot use now
    /// (their runtime does not answer, or they cannot call tools).
    public func phoneModelOptions(billing: [String: ModelBilling]?) -> [RemoteModelOption] {
        var options: [RemoteModelOption] = []
        var seen = Set<String>()
        for folder in ModelCatalog.folders(models, billing: billing) {
            for choice in folder.all where choice.available {
                guard let route = choice.primary else { continue }
                if route.billing == .local, let info = model(for: route.ref), !isUsable(info) { continue }
                // A model a local runtime only passes on (an Ollama cloud model) is left out while that runtime does not answer.
                if route.billing != .local, case .runtimeNotRunning? = localProblem(for: route.ref) { continue }
                guard seen.insert(ModelBilling.key(for: route.ref)).inserted else { continue }
                options.append(RemoteModelOption(providerID: route.ref.providerID, modelID: route.ref.id, name: choice.name,
                                                 makerName: folder.maker.name, engineLabel: route.providerName,
                                                 billing: route.billing.rawValue))
            }
        }
        return options
    }
}
