import Foundation

// After the engine's event stream comes back. OpenCode starts every (re)connection with `server.connected` and does
// not replay the events missed while the stream was down (an OpenCode restart, a crash), so what they would have said
// is read again: the session list, the permission prompts asked meanwhile, and, where the engine can tell, which
// sessions still run. A session still shown working whose turn ended meanwhile would otherwise stay working for good,
// and its queue would never go out.

/// Engines that can say which of their sessions run right now (OpenCode lists its active sessions).
public protocol EngineSessionActivityReading: Sendable {
    /// The sessions among `sessionIDs` this engine knows are not running now. Sessions it cannot tell about (another
    /// engine's, or when it does not answer) are left out.
    func idleSessions(among sessionIDs: [String]) async -> Set<String>
}

extension SessionStore {
    /// The event each (re)connection of the engine's event stream starts with.
    static let streamConnectedEventType = "server.connected"

    /// Reads again what the stream missed, once for a burst of reconnections.
    func scheduleReconnectResync() {
        guard reconnectResyncTask == nil else { return }
        reconnectResyncTask = Task { [weak self] in
            await self?.resyncAfterReconnect()
            self?.reconnectResyncTask = nil
        }
    }

    /// The session list, the prompts the engine still holds (ones answered here meanwhile are left alone), and the
    /// turns that ended while the stream was down. Before the first load finishes, `start` reads all of it itself.
    func resyncAfterReconnect() async {
        guard isLoaded else { return }
        await reloadSessions()
        if let pending = try? await engine.pendingPermissions() {
            for request in pending where byID[primarySessionID(for: request.sessionID)]?.resolutions[request.id] == nil {
                apply(.permissionAsked(request))
            }
        }
        guard let reader = engine as? any EngineSessionActivityReading else { return }
        let working = sessions.filter(\.isWorking)
        guard !working.isEmpty else { return }
        let idle = await reader.idleSessions(among: working.map { backingSessionID(for: $0.id) })
        for session in working where session.isWorking {
            let backingID = backingSessionID(for: session.id)
            guard idle.contains(backingID) else { continue }
            // As the engine would have said it: the queue, attention and the rest follow the usual way.
            apply(.activity(sessionID: backingID, .idle))
        }
    }
}
