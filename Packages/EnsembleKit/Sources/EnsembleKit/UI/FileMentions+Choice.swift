import Foundation

public extension FileMentions {
    /// The `@` menu's highlighted row once a newer search answer replaces its list: the file chosen with the arrow
    /// keys while the answer was on its way, where the answer lists it, else the first row. `chosen` is nil when the
    /// keys were not used since the text after the `@` last changed.
    static func selection(keeping chosen: String?, in files: [FileTreeEntry]) -> Int {
        guard let chosen, let index = files.firstIndex(where: { $0.path == chosen }) else { return 0 }
        return index
    }
}
