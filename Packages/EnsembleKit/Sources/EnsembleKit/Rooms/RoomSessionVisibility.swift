import Foundation

/// Which sessions belong to a room and so stay out of the session list, Search, Command-1 to 9 and next or previous
/// session. They are reached from the room instead (its agent chips and side panel).
///
/// The rule starts from the room's own agent sessions (`RoomState.sessions`) and follows two kinds of link to them:
/// a copy started from a room session (a fork or resumed copy, `SessionStore.sessionParents`), and an engine's
/// backing session for one (`primary`, the thread links). Subagents have a `parentID` and are never in the list.
public enum RoomSessionVisibility {
    /// The ids in `candidates` that belong to a room in `rooms` (agent session ids), directly or through links.
    public static func hidden(_ candidates: some Sequence<String>, roomSessions rooms: Set<String>,
                              parents: [String: String] = [:], primary: (String) -> String = { $0 }) -> Set<String> {
        guard !rooms.isEmpty else { return [] }
        var out: Set<String> = []
        for id in candidates where belongs(id, roomSessions: rooms, parents: parents, primary: primary) {
            out.insert(id)
        }
        return out
    }

    /// True when `id` is a room session, or a copy or backing session of one (up to 16 links deep, cycles stop).
    public static func belongs(_ id: String, roomSessions rooms: Set<String>, parents: [String: String] = [:],
                               primary: (String) -> String = { $0 }) -> Bool {
        guard !rooms.isEmpty else { return false }
        var current = id
        var seen: Set<String> = []
        for _ in 0..<16 {
            guard seen.insert(current).inserted else { return false }
            if rooms.contains(current) || rooms.contains(primary(current)) { return true }
            guard let parent = parents[current] ?? parents[primary(current)] else { return false }
            current = parent
        }
        return false
    }
}
