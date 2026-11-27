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

    /// What a key does in an open menu whose arrow keys are on `highlighted`.
    public enum KeyResult<ID: Equatable>: Equatable {
        /// Up or Down: the highlight moves to this row.
        case highlight(ID?)
        /// Return, Enter or Space on a highlighted row: pick it.
        case pick(ID)
        /// Return or Enter with no row highlighted: the menu closes and nothing is picked. The key never reaches what
        /// had the keyboard before the menu opened, so a menu open over the message box does not send the message, as
        /// a stock macOS menu closes on Return without a choice.
        case close
        /// Not the menu's key: it goes on to whatever has the keyboard (the message box keeps typing).
        case pass
    }

    /// What `key` does in an open menu. `rows` are the rows that can be picked, top to bottom.
    public static func result<ID: Equatable>(for key: Character, highlighted: ID?, in rows: [ID]) -> KeyResult<ID> {
        guard let move = move(for: key) else { return .pass }
        guard move == .activate else { return .highlight(highlight(after: move, from: highlighted, in: rows)) }
        if let picked = highlight(after: .activate, from: highlighted, in: rows) { return .pick(picked) }
        return closesWithoutPick(key) ? .close : .pass
    }

    /// Return or Enter: closes a menu that has no row to pick for it, so the key is not typed behind the menu. Space
    /// is left to type a space.
    public static func closesWithoutPick(_ key: Character) -> Bool {
        key == "\r" || key == "\u{3}"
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
