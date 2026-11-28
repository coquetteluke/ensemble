import Foundation

// The part of a session's changed files the engine's diff cannot cover.
//
// `GET /api/session/{id}/diff` takes only user messages as `from` and `to`, and its range ends at the first `idle`
// message after `to` (or, in a session without idle messages, at the next user message). Turns started by synthetic
// prompts after that (room duties, a subagent's report waking its parent), or every turn of a session that never had a
// user message, are left out. For those turns the edit tools' own patches (`metadata.files[]`, the same shape as the
// diff's entries) are used instead. Edits made through the shell are not in them.
extension OpenCodeClient {
    /// Files the edit tools changed in turns the engine's diff leaves out, in the order they were first changed.
    static func toolChangesAfterTurnDiff(_ messages: [Wire.Message]) -> [FileChange] {
        let tail: ArraySlice<Wire.Message>
        if let lastUser = messages.lastIndex(where: { $0.type == "user" }) {
            guard let idle = messages[(lastUser + 1)...].firstIndex(where: { $0.type == "idle" }) else { return [] }
            tail = messages[(idle + 1)...]
        } else {
            tail = messages[...]
        }
        var changes: [FileChange] = []
        for message in tail where message.type == "assistant" {
            for part in message.content ?? [] {
                guard case .tool(let tool) = part, tool.state.status == "completed",
                      let files = tool.state.metadata?["files"]?.arrayValue else { continue }
                changes = merging(changes, files.compactMap(fileChange(fromToolEntry:)))
            }
        }
        return changes
    }

    /// `later` applied on top of `earlier`: a file in both keeps one row with the counts added up and both patches.
    static func merging(_ earlier: [FileChange], _ later: [FileChange]) -> [FileChange] {
        var result = earlier
        for change in later {
            guard let index = result.firstIndex(where: { $0.path == change.path }) else {
                result.append(change)
                continue
            }
            var merged = result[index]
            switch (merged.kind, change.kind) {
            case (_, .deleted): merged.kind = .deleted
            case (.deleted, .added): merged.kind = .modified
            case (.added, _): merged.kind = .added
            default: merged.kind = change.kind
            }
            merged.additions += change.additions
            merged.deletions += change.deletions
            let patches = [merged.diff, change.diff].compactMap { $0 }
            merged.diff = patches.isEmpty ? nil : patches.joined(separator: "\n")
            result[index] = merged
        }
        return result
    }

    private static func fileChange(fromToolEntry entry: JSONValue) -> FileChange? {
        guard let path = entry["file"]?.stringValue, !path.isEmpty else { return nil }
        let kind: FileChange.Kind
        switch entry["status"]?.stringValue {
        case "added": kind = .added
        case "deleted": kind = .deleted
        default: kind = .modified
        }
        let patch = entry["patch"]?.stringValue
        return FileChange(path: path, kind: kind, additions: Int(entry["additions"]?.doubleValue ?? 0),
                          deletions: Int(entry["deletions"]?.doubleValue ?? 0),
                          diff: (patch?.isEmpty ?? true) ? nil : patch)
    }
}
