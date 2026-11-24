import Foundation

/// "Continue on [Model]": the limit card's and the model picker's one-click way to carry on with another model,
/// on the same engine or another one. Only ever called from a click; nothing here runs on a timer or on its own.
extension SessionStore {
    /// Picks `model` for the session and sends `autoContinueText`, so the new model carries on where the last turn
    /// stopped. On another engine the next send builds the handoff from local state (`CrossEngineHandoff`), in the
    /// same thread and the same folder, so the session's copy stays with it and only one engine works there.
    ///
    /// While a turn runs, the turn is stopped first and the message goes out once it has ended (Send now's stop and
    /// send). The message goes through the normal send path, so spending caps, trust and the queue all apply, and
    /// the new turn supersedes the session's waiting auto-continue stops as any turn does. A subagent or a room
    /// agent's session is refused, with the reason in `lastError`: its model is chosen by its parent or its room.
    public func continueOnModel(_ model: ModelRef, for sessionID: String) async {
        let primaryID = primarySessionID(for: sessionID)
        guard let session = byID[primaryID] else { return }
        if let reason = continueOnModelUnavailableReason(session) {
            lastError = reason
            return
        }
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
            await steerNow(Self.autoContinueText, in: primaryID)
        } else {
            await send(Self.autoContinueText, to: targetID)
        }
    }

    /// Why a session cannot continue on another model, or nil when it can.
    func continueOnModelUnavailableReason(_ session: SessionModel) -> String? {
        if session.isSubagent { return "A subagent uses the model its parent picked" }
        if !(sessionAgentIDs[session.id] ?? []).isEmpty { return "A room agent uses the model its room picked" }
        return nil
    }
}
