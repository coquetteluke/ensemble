import Foundation

// Forwards `EngineSessionActivityReading` (Store/SessionStore+Reconnect.swift): each engine is asked about its own
// sessions only, and a session whose engine cannot tell is left out.
extension EngineRouter: EngineSessionActivityReading {
    public func idleSessions(among sessionIDs: [String]) async -> Set<String> {
        // The store's id, the id the engine knows it by (a session that switched engines runs on a backing session).
        var byEngine: [String: [(front: String, backing: String)]] = [:]
        for id in sessionIDs {
            let backing = activeBackingOrSelf(id)
            guard let owner = ownerID(ofSession: backing) else { continue }
            byEngine[owner, default: []].append((id, backing))
        }
        var idle = Set<String>()
        for (engineID, pairs) in byEngine {
            guard let reader = registration(id: engineID)?.engine as? any EngineSessionActivityReading else { continue }
            let answer = await reader.idleSessions(among: pairs.map(\.backing))
            for pair in pairs where answer.contains(pair.backing) { idle.insert(pair.front) }
        }
        return idle
    }
}
