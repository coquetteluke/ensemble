import Foundation

/// A message already sent in a session, as the message box can take it back: its text and the files that were
/// attached to it and are still on this Mac.
public struct SentMessage: Equatable, Sendable {
    public var text: String
    public var files: [URL]

    public init(text: String, files: [URL] = []) {
        self.text = text
        self.files = files
    }
}

/// Bringing back sent messages in the message box. Command-Up in an empty box shows the last message sent in the
/// session, Command-Up again the one before; Command-Down goes forward again and ends on the empty box. Changing a
/// recalled message (typing, or removing one of its files) keeps it and ends the recall, so the keys go back to
/// moving the cursor.
public struct MessageRecall: Equatable, Sendable {
    /// What a recall key does to the message box.
    public enum Step: Equatable, Sendable {
        /// Not a recall key here (the box holds something you typed, or nothing was sent yet): the key keeps its
        /// usual meaning.
        case notHandled
        /// Recalling, with nothing further that way: the box stays as it is.
        case unchanged
        /// Put this in the box.
        case show(Change)
    }

    public struct Change: Equatable, Sendable {
        /// The whole text of the box.
        public var text: String
        /// Files the message shown before brought along, to take out again.
        public var removeFiles: [URL]
        /// This message's files that are not attached yet.
        public var addFiles: [URL]

        public init(text: String, removeFiles: [URL] = [], addFiles: [URL] = []) {
            self.text = text
            self.removeFiles = removeFiles
            self.addFiles = addFiles
        }
    }

    /// Which sent message is in the box, 0 for the newest. Nil while not recalling.
    public private(set) var position: Int?
    /// The text recall put in the box. A box that holds anything else was edited.
    private var shownText = ""
    /// The files of the message in the box. They all stay attached while it is unedited.
    private var shownFiles: [URL] = []
    /// The files recall attached itself (the others were attached already and stay when recall moves on).
    private var broughtFiles: [URL] = []

    public init() {}

    /// The messages recall walks through, newest first: what waits in the queue, then your messages in the
    /// transcript. A message with no text and no file left on this Mac is skipped, and so is one that repeats the
    /// message sent right after it (the same text and files twice in a row count once).
    public static func history(items: [TranscriptItem], attachments: [String: [MessageAttachment]] = [:],
                               queued: [QueuedMessage] = [],
                               fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [SentMessage] {
        var history: [SentMessage] = []
        func add(_ text: String, _ files: [URL]) {
            let message = SentMessage(text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                      files: files.filter { $0.isFileURL && fileExists($0.path) })
            guard !message.text.isEmpty || !message.files.isEmpty, history.last != message else { return }
            history.append(message)
        }
        for message in queued.reversed() { add(message.text, message.files) }
        for item in items.reversed() {
            guard case .user(let id, let text, _) = item else { continue }
            add(text, (attachments[id] ?? []).compactMap(\.fileURL))
        }
        return history
    }

    /// True while the box still holds exactly what recall put there.
    public func isRecalling(draft: String, attached: [URL]) -> Bool {
        guard position != nil, draft == shownText else { return false }
        let present = Set(attached.map(Self.key))
        return shownFiles.allSatisfy { present.contains(Self.key($0)) }
    }

    /// Command-Up: the last message when the box is empty, the one before while recalling.
    public mutating func older(draft: String, attached: [URL], history: [SentMessage]) -> Step {
        if isRecalling(draft: draft, attached: attached), let position {
            guard position + 1 < history.count else { return .unchanged }
            return .show(move(to: position + 1, attached: attached, history: history))
        }
        reset()
        guard draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !history.isEmpty else { return .notHandled }
        return .show(move(to: 0, attached: attached, history: history))
    }

    /// Command-Down while recalling: the newer message, and after the newest the empty box again. `history` may be
    /// shorter than at the last key press (messages can go away in between).
    public mutating func newer(draft: String, attached: [URL], history: [SentMessage]) -> Step {
        guard isRecalling(draft: draft, attached: attached), let position else {
            reset()
            return .notHandled
        }
        // Past the newest message, or with every message gone since (the conversation was rewound): the empty box.
        guard position > 0, !history.isEmpty else {
            let change = Change(text: "", removeFiles: stillAttached(broughtFiles, in: attached))
            reset()
            return .show(change)
        }
        return .show(move(to: min(position - 1, history.count - 1), attached: attached, history: history))
    }

    /// Forgets the recall (the message was sent, or another session is on screen). Nothing in the box changes.
    public mutating func reset() {
        position = nil
        shownText = ""
        shownFiles = []
        broughtFiles = []
    }

    private mutating func move(to index: Int, attached: [URL], history: [SentMessage]) -> Change {
        let message = history[index]
        // A file both messages carry stays where it is; only what the new message lacks goes.
        let wanted = Set(message.files.map(Self.key))
        let brought = stillAttached(broughtFiles, in: attached)
        let remove = brought.filter { !wanted.contains(Self.key($0)) }
        var present = Set(attached.map(Self.key))
        var add: [URL] = []
        for file in message.files where present.insert(Self.key(file)).inserted { add.append(file) }
        position = index
        shownText = message.text
        shownFiles = message.files
        broughtFiles = brought.filter { wanted.contains(Self.key($0)) } + add
        return Change(text: message.text, removeFiles: remove, addFiles: add)
    }

    private func stillAttached(_ files: [URL], in attached: [URL]) -> [URL] {
        let present = Set(attached.map(Self.key))
        return files.filter { present.contains(Self.key($0)) }
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.path }
}
