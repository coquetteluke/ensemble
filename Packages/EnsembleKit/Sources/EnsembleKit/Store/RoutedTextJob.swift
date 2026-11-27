import Foundation

// One short text written by the model a task is routed to (a commit message, a pull request description, a session
// title), outside any visible session.
//
// - A model OpenCode serves (API keys, free models, models on this Mac) gets one stateless call: no session, no tools,
//   no system prompt (`EngineSafetyCheckSupport.generateSafetyCheckText`). The call reports no tokens, so they are
//   estimated from the text (about four characters a token) and priced with the model's list price.
// - A model on another engine (Claude, Gemini) gets a hidden read-only helper session that is deleted afterwards
//   (`OneShotPromptRunner`); its usage reaches the ledger like any session's.
//
// Before either, the model's provider is checked against its daily spending cap. Every failure comes back as a value so
// the caller can fall back to the session's own model.

/// Why a routed model wrote nothing.
public enum RoutedTextFailure: Error, Equatable, Sendable {
    /// The provider reached its daily spending cap.
    case spendingCap(String)
    case timedOut
    case failed(String)
    /// The model answered with no text.
    case empty

    /// A short sentence for the trace ("Written by X. Y did not answer.").
    public var reason: String {
        switch self {
        case .spendingCap(let message): message
        case .timedOut: "It took too long to answer."
        case .failed(let detail): detail
        case .empty: "It answered with no text."
        }
    }
}

extension SessionStore {
    /// The engine that can answer one stateless prompt on `model`, or nil when the model runs on an engine without
    /// that call (Claude, Gemini) and needs a helper session.
    func statelessTextEngine(for model: ModelRef) -> (any EngineSafetyCheckSupport)? {
        if let router = engine as? EngineRouter {
            guard router.registration(forProvider: model.providerID).isFallback,
                  router.registrations.first(where: \.isFallback)?.engine is any EngineSafetyCheckSupport else { return nil }
            return router
        }
        return engine as? any EngineSafetyCheckSupport
    }

    /// Runs `prompt` once on `model` and returns its text. `subjectSessionID` is the session the text is for: the cost
    /// is booked under it.
    func runRoutedText(_ prompt: String, model: ModelRef, directory: String, timeout: Duration,
                       subjectSessionID: String?) async -> Result<String, RoutedTextFailure> {
        if let refusal = spendingCapRefusal(model: model) { return .failure(.spendingCap(refusal.message)) }
        if let stateless = statelessTextEngine(for: model) {
            let plain = ModelRef(providerID: model.providerID, id: model.id)
            let answer: String
            do {
                answer = try await withThrowingTaskGroup(of: String.self) { group in
                    group.addTask { try await stateless.generateSafetyCheckText(prompt: prompt, model: plain) }
                    group.addTask {
                        try await Task.sleep(for: timeout)
                        throw RoutedTextFailure.timedOut
                    }
                    defer { group.cancelAll() }
                    return try await group.next() ?? ""
                }
            } catch let failure as RoutedTextFailure {
                return .failure(failure)
            } catch {
                return .failure(.failed(error.localizedDescription))
            }
            recordRoutedTextUsage(prompt: prompt, answer: answer, model: plain, subjectSessionID: subjectSessionID)
            let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .failure(.empty) : .success(trimmed)
        }
        #if os(macOS)
        switch await runHiddenHelper(model: model, directory: directory, prompt: prompt, timeout: timeout) {
        case .answered(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .failure(.empty) : .success(trimmed)
        case .failed(let message):
            return .failure(.failed(message))
        }
        #else
        return .failure(.failed("This model cannot be asked from here."))
        #endif
    }

    /// Books the estimated cost of a stateless call: about four characters a token, at the model's list price. A model
    /// with no listed price (on this Mac, or on a plan) books tokens only.
    private func recordRoutedTextUsage(prompt: String, answer: String, model: ModelRef, subjectSessionID: String?) {
        let input = max(1, prompt.count / 4)
        let output = max(1, answer.count / 4)
        let info = self.model(for: model)
        let cost = Double(input) / 1_000_000 * (info?.inputCostPerMillion ?? 0)
            + Double(output) / 1_000_000 * (info?.outputCostPerMillion ?? 0)
        usageTracker?.recordExtra(model: model, rootSessionID: subjectSessionID ?? "routed-tasks",
                                  usage: Usage(inputTokens: input, outputTokens: output, costUSD: cost))
    }

    #if os(macOS)
    /// One hidden read-only helper turn on `model` (`OneShotPromptRunner`): the helper never shows in the sidebar, the
    /// Hub or on the phone, and is deleted afterwards. Refused when the model's provider reached its daily spending cap,
    /// so second opinions, `ask_agent` and routed tasks stop at the cap like any other turn.
    public func runHiddenHelper(model: ModelRef, directory: String, prompt: String, files: [URL] = [],
                                timeout: Duration = .seconds(180),
                                onSessionCreated: (@MainActor @Sendable (String) -> Void)? = nil,
                                onSessionFinished: (@MainActor @Sendable (String) -> Void)? = nil) async -> OneShotPromptResult {
        if let refusal = spendingCapRefusal(model: model) { return .failed(refusal.message) }
        return await OneShotPromptRunner.run(
            api: engine, directory: directory, model: model, prompt: prompt, files: files, timeout: timeout,
            onSessionCreated: { [weak self] helperID in
                await MainActor.run {
                    self?.registerHiddenHelperSession(helperID)
                    onSessionCreated?(helperID)
                }
            },
            onSessionFinished: { [weak self] helperID in
                await MainActor.run {
                    self?.unregisterHiddenHelperSession(helperID)
                    onSessionFinished?(helperID)
                }
            })
    }
    #endif
}
