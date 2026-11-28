import Foundation

/// The `@word` at the cursor of the message box: the start of a file mention.
public struct FileMentionQuery: Equatable, Sendable {
    /// What is typed after the `@`, up to the cursor. Empty right after the `@`.
    public var text: String
    /// Where the `@` is in the draft. Counted in UTF-16 units, like a text view's selection.
    public var location: Int
    /// The length of the whole mention, the `@` and its word, also past the cursor. Picking a file replaces it.
    public var length: Int

    public init(text: String, location: Int, length: Int) {
        self.text = text
        self.location = location
        self.length = length
    }

    public var range: NSRange { NSRange(location: location, length: length) }
}

/// A picked file put in place of the `@word`.
public struct FileMentionInsertion: Equatable, Sendable {
    /// What goes in place of the query's range.
    public var replacement: String
    /// The whole draft afterwards.
    public var text: String
    /// Where the cursor goes, in UTF-16 units.
    public var cursor: Int
}

/// File mentions in the message box: typing `@` lists files of the session's folder, and the picked file is
/// written as `@path/below/the/folder`, the form the agents' own tools read as a file reference. The message box
/// also attaches the file, which is how every engine is handed a file today.
public enum FileMentions {
    private static let at: UInt16 = 0x40
    /// Characters a mention may follow directly, besides a space or the start of the text: "(@file".
    private static let openers: Set<UInt16> = Set("([{\"'".utf16)
    /// Characters that still belong to a mention's word after the cursor. Punctuation that ends a sentence does not.
    private static let pathMarks: Set<UInt16> = Set("._-/@~+".utf16)

    // MARK: Parsing

    /// The mention being typed at `cursor` (a UTF-16 offset into `draft`), or nil when the cursor is not in one.
    /// A mention starts with an `@` at the start of the text, after a space or after an opening bracket or quote,
    /// so the `@` of an email address or of `icon@2x.png` does not start one. Its word runs to the next space.
    public static func query(in draft: String, cursor: Int) -> FileMentionQuery? {
        let units = Array(draft.utf16)
        guard cursor >= 0, cursor <= units.count else { return nil }
        var start = cursor
        while start > 0, !isSpace(units[start - 1]) { start -= 1 }
        // The first `@` of the word that only opening marks come before.
        var mark = start
        while mark < cursor, openers.contains(units[mark]) { mark += 1 }
        guard mark < cursor, units[mark] == at else { return nil }
        var end = cursor
        while end < units.count, isPathUnit(units[end]) { end += 1 }
        let text = String(decoding: units[(mark + 1)..<cursor], as: UTF16.self)
        return FileMentionQuery(text: text, location: mark, length: end - mark)
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar.properties.isWhitespace
    }

    private static func isPathUnit(_ unit: UInt16) -> Bool {
        if pathMarks.contains(unit) { return true }
        // Half of a character outside the basic plane (an emoji in a file name).
        guard let scalar = Unicode.Scalar(unit) else { return true }
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    // MARK: Finding files

    /// What the `@` menu lists. With nothing typed yet: the folder's first files, the top level first. Otherwise the
    /// files `FileTree.search` finds for the typed text, ranked (`rank`). Links are left out: a link can point at a
    /// folder, or out of the session's folder. So are other sessions' and rooms' copies (`copiesFolder`).
    public static func candidates(root: String, query: String, limit: Int = 30,
                                  isCancelled: () -> Bool = { false }) -> [FileTreeEntry] {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return browse(root: root, limit: limit, isCancelled: isCancelled) }
        let copies = copiesFolder(of: root) + "/"
        let found = FileTree.search(root: root, query: typed, limit: max(limit, 200), isCancelled: isCancelled)
        return Array(rank(found.filter { !$0.isLink && !$0.path.hasPrefix(copies) }, query: typed, root: root).prefix(limit))
    }

    /// Where session copies and Team room copies sit in a folder: `<root>/.ensemble/worktrees`. Each is a whole
    /// checkout of the project, so walking it would list every file again for each copy.
    static func copiesFolder(of root: String) -> String {
        (root as NSString).appendingPathComponent(PermissionRules.worktreeFolder)
    }

    /// The first `limit` files of a folder, walked level by level: the top level's files, then each folder's. Hidden
    /// files come after the others of their folder. The copies folder (`copiesFolder`) is not walked.
    public static func browse(root: String, limit: Int, visitLimit: Int = 4_000,
                              isCancelled: () -> Bool = { false }) -> [FileTreeEntry] {
        let copies = copiesFolder(of: root)
        var files: [FileTreeEntry] = []
        var queue = [root]
        var visited = 0
        while !queue.isEmpty, files.count < limit, visited < visitLimit, !isCancelled() {
            let entries = FileTree.list(queue.removeFirst())
            visited += entries.count
            queue += entries.filter { $0.isDirectory && !$0.isLink && $0.path != copies }.map(\.path)
            let plain = entries.filter { !$0.isDirectory && !$0.isLink }
            files += plain.filter { !$0.name.hasPrefix(".") } + plain.filter { $0.name.hasPrefix(".") }
        }
        return Array(files.prefix(limit))
    }

    /// Best match first, judged by the file's name against the last part of what was typed ("App/main" looks for
    /// "main"): the name or the name without its extension is the typed text, then the name starts with it, then
    /// the name contains it, then only the folders above match. Within each: the shorter path, then by path.
    public static func rank(_ entries: [FileTreeEntry], query: String, root: String) -> [FileTreeEntry] {
        let typed = query.lowercased()
        let needle = typed.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? typed
        func tier(_ entry: FileTreeEntry) -> Int {
            let name = entry.name.lowercased()
            guard !needle.isEmpty else { return 1 }
            if name == needle || (name as NSString).deletingPathExtension == needle { return 0 }
            if name.hasPrefix(needle) { return 1 }
            if name.contains(needle) { return 2 }
            return 3
        }
        return entries
            .map { (entry: $0, tier: tier($0), path: relativePath($0.path, root: root)) }
            .sorted { a, b in
                if a.tier != b.tier { return a.tier < b.tier }
                if a.path.count != b.path.count { return a.path.count < b.path.count }
                return a.path < b.path
            }
            .map(\.entry)
    }

    /// The files of an earlier answer that still match what is typed now, ranked for it. The menu shows them at once
    /// while the search for the new text runs, so the list never lags a letter behind the typing.
    public static func narrow(_ entries: [FileTreeEntry], to query: String, root: String) -> [FileTreeEntry] {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !typed.isEmpty else { return entries }
        return rank(entries.filter { relativePath($0.path, root: root).lowercased().contains(typed) }, query: typed, root: root)
    }

    /// A file's path below `root`; the whole path for a file outside it.
    public static func relativePath(_ path: String, root: String) -> String {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard !root.isEmpty, path.hasPrefix(prefix) else { return path }
        return String(path.dropFirst(prefix.count))
    }

    // MARK: Writing the mention

    /// How a picked file is written in the message: `@` and its path below the session's folder, in quotes when the
    /// path has a space in it.
    public static func reference(to path: String, root: String) -> String {
        let relative = relativePath(path, root: root)
        return relative.contains(where: \.isWhitespace) ? "@\"\(relative)\"" : "@\(relative)"
    }

    /// Puts `reference` where the mention was typed. A space follows it at the end of the text or of a line, so
    /// typing can go on; before an existing space the cursor moves past that space; before anything else ("@file)")
    /// the cursor stays right after the file. Nil when the query no longer fits the draft.
    public static func insert(_ reference: String, for query: FileMentionQuery, in draft: String) -> FileMentionInsertion? {
        let units = Array(draft.utf16)
        let end = query.location + query.length
        guard query.location >= 0, query.length >= 1, end <= units.count, units[query.location] == at else { return nil }
        var replacement = reference
        var cursor = query.location + reference.utf16.count
        if end == units.count || units[end] == 0x0A || units[end] == 0x0D {
            replacement += " "
            cursor += 1
        } else if units[end] == 0x20 || units[end] == 0x09 {
            cursor += 1
        }
        let text = String(decoding: units[..<query.location], as: UTF16.self) + replacement
            + String(decoding: units[end...], as: UTF16.self)
        return FileMentionInsertion(replacement: replacement, text: text, cursor: cursor)
    }
}

/// Whether the `@` menu is open, and for which word. It opens while a mention is being typed, follows the cursor
/// inside that word, and closes when the cursor leaves the word, when a file is picked, or with Escape (then it
/// stays closed until the cursor has left the word). Moving the cursor into a mention typed earlier does not open
/// it, so the arrow keys keep moving through the text.
public struct FileMentionState: Equatable, Sendable {
    /// The mention the menu is open for.
    public private(set) var query: FileMentionQuery?
    /// Where the `@` of the word closed with Escape is.
    private var dismissedLocation: Int?

    public init() {}

    /// The text was edited by hand; `cursor` is the insertion point now, nil while text is selected.
    public mutating func textChanged(_ draft: String, cursor: Int?) {
        guard let cursor, let found = FileMentions.query(in: draft, cursor: cursor) else {
            query = nil
            dismissedLocation = nil
            return
        }
        query = found.location == dismissedLocation ? nil : found
    }

    /// The insertion point moved (this also happens with every edit). An open menu follows it inside its word and
    /// closes outside; a closed menu stays closed.
    public mutating func cursorMoved(_ draft: String, cursor: Int?) {
        let found = cursor.flatMap { FileMentions.query(in: draft, cursor: $0) }
        if found == nil { dismissedLocation = nil }
        guard let open = query else { return }
        query = found?.location == open.location ? found : nil
    }

    /// Escape: closes the menu for this word.
    public mutating func dismiss() {
        dismissedLocation = query?.location ?? dismissedLocation
        query = nil
    }

    /// A file was picked, the message was sent, or another session is on screen.
    public mutating func close() {
        query = nil
        dismissedLocation = nil
    }

    /// The draft was changed from outside the text view (sent, a queued message taken back, a prompt inserted):
    /// the menu closes unless its word is still there.
    public mutating func reconcile(with draft: String) {
        guard let open = query else { return }
        let units = Array(draft.utf16)
        let word = Array(("@" + open.text).utf16)
        let end = open.location + word.count
        if end > units.count || Array(units[open.location..<end]) != word { close() }
    }
}
