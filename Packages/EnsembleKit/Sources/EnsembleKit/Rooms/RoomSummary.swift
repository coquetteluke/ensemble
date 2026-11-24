import Foundation

/// The room board cut down for a person to read (the room's Summary tab): every message from the user, every plan,
/// assignment, question, review and verdict, and from the rest only each agent's last message of each turn and round.
/// A turn starts at each user message. Room notices and the agents' back-and-forth before their last word stay on the
/// full board.
public enum RoomSummary {
    /// Kinds that are always kept.
    static let keyKinds: Set<BoardMessageKind> = [.plan, .assignment, .question, .review, .verdict]

    public static func messages(_ board: [BoardMessage]) -> [BoardMessage] {
        var kept: [BoardMessage] = []
        /// Index in `kept` of each agent's latest ordinary message in the current turn and round.
        var latest: [String: Int] = [:]
        for message in board {
            switch message.from {
            case .user:
                latest = [:]
                kept.append(message)
            case .room:
                continue
            case .agent(let id):
                if keyKinds.contains(message.kind) {
                    kept.append(message)
                    continue
                }
                let key = "\(id.uuidString)|\(message.round ?? -1)"
                if let index = latest[key] {
                    kept[index] = message
                } else {
                    latest[key] = kept.count
                    kept.append(message)
                }
            }
        }
        return kept.sorted { $0.date < $1.date }
    }
}
