import Foundation

public extension SessionCycling {
    /// Next and previous session for a window: through the sidebar's rows (`visible`) while they offer another
    /// session, else through every session in the sidebar's order (`all`). So the command never does nothing while
    /// another session exists: with every folder folded, or a sidebar search that shows only the open session, it
    /// steps through all of them as if nothing were folded or filtered. Nil only when there is no other session.
    static func neighbour(of current: String?, visible: [String], all: [String], step: Int) -> String? {
        neighbour(of: current, in: visible, step: step) ?? neighbour(of: current, in: all, step: step)
    }
}
