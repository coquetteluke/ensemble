import Foundation

/// Keyboard movement in one of the app's own popover menus: which keys move the highlight, and where it lands.
public enum MenuNavigation {
    public enum Move: Equatable, Sendable {
        case up
        case down
        /// Return, Enter or Space: pick the highlighted row.
        case activate
    }

    /// The move a key makes, as `NSEvent.charactersIgnoringModifiers` reports the key; nil for any other key.
    public static func move(for key: Character) -> Move? {
        switch key {
        case "\u{F700}": .up
        case "\u{F701}": .down
        case "\r", "\u{3}", " ": .activate
        default: nil
        }
    }

    /// The row the highlight is on after Up or Down. `rows` are the rows that can be picked, top to bottom. From no
    /// highlight (or one that is no longer in the list) Down lands on the first row and Up on the last; at either
    /// end it wraps around. `activate` leaves the highlight where it is.
    public static func highlight<ID: Equatable>(after move: Move, from current: ID?, in rows: [ID]) -> ID? {
        guard !rows.isEmpty else { return nil }
        let index = current.flatMap { rows.firstIndex(of: $0) }
        switch move {
        case .activate:
            return index.map { rows[$0] }
        case .down:
            guard let index else { return rows.first }
            return rows[(index + 1) % rows.count]
        case .up:
            guard let index else { return rows.last }
            return rows[(index - 1 + rows.count) % rows.count]
        }
    }
}
