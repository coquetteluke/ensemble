import Foundation

// Which sessions still run, for the store's resync after the event stream reconnects (`Store/SessionStore+Reconnect`).
extension OpenCodeClient: EngineSessionActivityReading {
    /// The sessions among `sessionIDs` missing from `GET /api/session/active`. None when the engine does not answer.
    public func idleSessions(among sessionIDs: [String]) async -> Set<String> {
        guard !sessionIDs.isEmpty, let active = try? await activeSessionIDs() else { return [] }
        return Set(sessionIDs).subtracting(active)
    }
}
