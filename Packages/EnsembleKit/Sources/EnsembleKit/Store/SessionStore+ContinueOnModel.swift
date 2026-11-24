import Foundation

/// "Continue on [Model]": the limit card's one-click way to carry on with another model, on the same engine or
/// another one. Only ever called from a click; nothing here runs on a timer or on its own.
extension SessionStore {
    /// How long a running turn gets to stop before Continue on gives up.
    static var continueOnStopTimeout: Duration = .seconds(10)

    /// Picks `model` for the session and sends `autoContinueText`, so the new model carries on where the last turn
    /// stopped. On another engine the send builds the handoff from local state (`CrossEngineHandoff`), in the same
    /// thread and the same folder, so the session's copy stays with it.
    ///
    /// While a turn runs, it is stopped first, and nothing is sent unless it really stopped: two engines never work
    /// in the folder at once. If the stop fails or times out, the staged model is put back as it was, the reason goes
    /// in `lastError`, and the queue is left untouched. The message goes through the normal send path, so spending
    /// caps, trust and the queue all apply. A subagent or a room agent's session is refused, and so is the model
    /// the session is already on, with the reason in `lastError`.
    public func continueOnModel(_ model: ModelRef, for sessionID: String) async {
        let primaryID = primarySessionID(for: sessionID)
        guard let session = byID[primaryID] else { return }
        if let reason = continueOnModelUnavailableReason(session) {
            lastError = reason
            return
        }
        if model == session.info.model {
            lastError = "This conversation is already on \(modelName(model))"
            return
        }
        let stagedBefore = pendingNextModel[primaryID]
        let targetID: String
        switch await changeModel(model, for: primaryID) {
        case .switched, .stagedForNextMessage:
            targetID = primaryID
        case .restarted(_, let to):
            targetID = to
        case .needsNewSession, .failed:
            return
        }
        if targetID == primaryID, session.isWorking {
            func giveUp(_ reason: String) {
                pendingNextModel[primaryID] = stagedBefore
                lastError = reason
            }
            do {
                try await engine.interrupt(backingSessionID(for: primaryID))
            } catch {
                giveUp("Could not stop the agent: \(error.localizedDescription)")
                return
            }
            await waitUntilIdle(primaryID, timeout: Self.continueOnStopTimeout)
            guard byID[primaryID] === session, !session.isWorking else {
                giveUp("The agent did not stop, so nothing was sent to \(modelName(model))")
                return
            }
            // Let the stopped turn's last events land first, so they cannot mark the new turn idle.
            try? await Task.sleep(for: Self.queueSettleDelay)
            guard byID[primaryID] === session, !session.isWorking else {
                giveUp("The agent started again, so nothing was sent to \(modelName(model))")
                return
            }
        }
        await send(Self.autoContinueText, to: targetID)
    }

    /// Why a session cannot continue on another model, or nil when it can.
    func continueOnModelUnavailableReason(_ session: SessionModel) -> String? {
        if session.isSubagent { return "A subagent uses the model its parent picked" }
        if !(sessionAgentIDs[session.id] ?? []).isEmpty { return "A room agent uses the model its room picked" }
        return nil
    }
}
