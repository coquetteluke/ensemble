import Foundation
import Observation
import Synchronization

// Generated pictures on the phone. A saved picture hangs on the transcript row of the tool call that asked for it, in
// the session's attachments table (`SessionModel.attachments`), the table the phone already gets with a transcript
// (`RemoteTranscript.remoteRows`, names and kinds only). The phone asks for a preview by the attachment's id, as for a
// picture the user attached. No new transcript row kind and no new message: a phone from before this ignores entries
// for rows it draws no attachments on, and still shows the tool row.

extension GeneratedImage {
    /// Stable across relaunches (the card's id is saved) and unique across sessions. Letters, digits and dashes only:
    /// the phone's preview cache names its files by the id alone and drops every other character.
    public var attachmentID: String {
        "generated-" + String(id.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
    }

    /// The saved picture as an attachment of its tool row, or nil while there is no saved file.
    public var attachment: MessageAttachment? {
        guard status == .saved, let path, !path.isEmpty else { return nil }
        let name = (path as NSString).lastPathComponent
        let mediaType: String? = switch format {
        case "PNG"?: "image/png"
        case "JPEG"?: "image/jpeg"
        case "WebP"?: "image/webp"
        case "GIF"?: "image/gif"
        default: MessageAttachments.imageMediaTypes[(path as NSString).pathExtension.lowercased()]
        }
        return MessageAttachment(id: attachmentID, kind: .image, name: name.isEmpty ? nil : name, mediaType: mediaType, path: path)
    }
}

/// Which transcript row a picture belongs under.
public enum GeneratedPictureRows {
    /// The names Ensemble's image tool carries in the Claude CLI's and OpenCode's transcripts.
    static let toolNames: Set<String> = ["mcp__ensemble__generate_image", "ensemble_generate_image"]

    /// A tool row of a `generate_image` call: the Claude and OpenCode names, or agy's generic MCP call naming Ensemble's
    /// server and the tool. agy calls every MCP tool through `call_mcp_tool` with `ServerName` and `ToolName` (read from
    /// its binary's tool schema; no such call was recorded). Only where a picture is drawn depends on this, never a
    /// permission: `EnsembleToolPassThrough` does not trust the wrapper.
    public static func isImageToolRow(_ tool: ToolCallInfo) -> Bool {
        if toolNames.contains(tool.name) { return true }
        guard tool.name == "call_mcp_tool",
              let input = try? JSONDecoder().decode(JSONValue.self, from: Data(tool.inputJSON.utf8)),
              let server = input["ServerName"]?.stringValue else { return false }
        return input["ToolName"]?.stringValue == AgentToolName.generateImage.rawValue
            && EnsembleToolPassThrough.claimsEnsembleName(server)
    }

    /// The image tool row that asked for the card's picture and no other card uses. Engines show a call's row before
    /// they make the call, so the row is at or before the card's anchor (the newest row when the call arrived), and
    /// two calls made together are both shown before either arrives: the row whose prompt is the card's is taken
    /// first, searched from the start of the anchor's turn, else the newest row with that prompt. Without one, the
    /// first free image row from the anchor on (the newest without an anchor in `items`) whose prompt cannot be read,
    /// so a row that asked for another picture is left to its own card; any free row only when no row at all names
    /// the card's prompt (an engine that shows the input differently). Nil when there is none, for example for a
    /// call made by a subagent, whose row is in its own session.
    public static func row(for card: GeneratedImage, in items: [TranscriptItem], taken: Set<String>) -> String? {
        func candidate(_ item: TranscriptItem) -> ToolCallInfo? {
            guard case .tool(let tool) = item, isImageToolRow(tool), !taken.contains(tool.id) else { return nil }
            return tool
        }
        let anchorIndex = card.anchorItemID.flatMap { anchor in items.firstIndex { $0.id == anchor } }
        let wanted = card.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        func asksForThisPicture(_ tool: ToolCallInfo) -> Bool { !wanted.isEmpty && prompt(of: tool) == wanted }
        if let anchorIndex {
            let turnStart = items[...anchorIndex].lastIndex { if case .user = $0 { true } else { false } } ?? items.startIndex
            if let match = items[turnStart...].lazy.compactMap(candidate).first(where: asksForThisPicture) { return match.id }
        }
        if let match = items.reversed().lazy.compactMap(candidate).first(where: asksForThisPicture) { return match.id }
        let promptIsShown = items.contains { item in
            guard case .tool(let tool) = item, isImageToolRow(tool) else { return false }
            return asksForThisPicture(tool)
        }
        func free(_ tool: ToolCallInfo) -> Bool { !promptIsShown || prompt(of: tool) == nil }
        if let anchorIndex {
            return items[anchorIndex...].lazy.compactMap(candidate).first(where: free)?.id
        }
        return items.reversed().lazy.compactMap(candidate).first(where: free)?.id
    }

    /// The prompt a `generate_image` row sent, cleaned as the tool cleans it (`AgentToolCall.parse`): the Claude and
    /// OpenCode calls carry it in their input, agy's generic call in its arguments (an object, or JSON text). Nil when
    /// the input holds none yet.
    static func prompt(of tool: ToolCallInfo) -> String? {
        guard let input = try? JSONDecoder().decode(JSONValue.self, from: Data(tool.inputJSON.utf8)) else { return nil }
        var arguments: JSONValue? = input
        if tool.name == "call_mcp_tool" {
            arguments = input["Arguments"]
            if let text = arguments?.stringValue { arguments = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
        }
        guard let raw = arguments?["prompt"]?.stringValue else { return nil }
        let cleaned = AgentToolText.clean(raw, limit: .max, multiline: true).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}

extension SessionStore {
    /// Hangs a saved picture on the row of the tool call that asked for it, so the phone shows it under that row. The
    /// row is found once and kept on the card (`toolItemID`). Returns true when the session's table changed.
    @discardableResult
    public func attachGeneratedPicture(_ cardID: String) -> Bool {
        guard let card = generatedImages.image(cardID), let attachment = card.attachment,
              let session = session(card.sessionID) else { return false }
        let rowID: String
        if let known = card.toolItemID {
            rowID = known
        } else {
            let taken = Set(generatedImages.images(for: card.sessionID).filter { $0.id != cardID }.compactMap(\.toolItemID))
            guard let found = GeneratedPictureRows.row(for: card, in: session.items, taken: taken) else { return false }
            rowID = found
            generatedImages.update(cardID) { $0.toolItemID = found }
        }
        var list = session.attachments[rowID] ?? []
        if let index = list.firstIndex(where: { $0.id == attachment.id }) {
            guard list[index] != attachment else { return false }
            list[index] = attachment
        } else {
            list.append(attachment)
        }
        session.attachments[rowID] = list
        return true
    }

    /// Takes a picture off its tool row, before its card is taken away, so the phone stops showing it as the Mac does.
    /// The file stays. Returns true when the session's table changed.
    @discardableResult
    public func detachGeneratedPicture(_ cardID: String) -> Bool {
        guard let card = generatedImages.image(cardID), let row = card.toolItemID, let session = session(card.sessionID),
              var list = session.attachments[row], list.contains(where: { $0.id == card.attachmentID }) else { return false }
        list.removeAll { $0.id == card.attachmentID }
        session.attachments[row] = list.isEmpty ? nil : list
        return true
    }

    /// Hangs every saved picture of an open session on its row, for example after a relaunch. Returns the sessions
    /// whose table changed.
    @discardableResult
    public func attachGeneratedPictures() -> Set<String> {
        var changed: Set<String> = []
        for card in generatedImages.records where card.status == .saved {
            if attachGeneratedPicture(card.id) { changed.insert(card.sessionID) }
        }
        return changed
    }

    /// Calls `changed` with each session whose pictures on tool rows changed, until the task is cancelled. The phone
    /// gets a session's attachments table only with its whole transcript, so the phone host sends that session's
    /// transcript again (`RemoteUpdate.transcriptUpdated`) when called. `baseline` is what the phone already has; nil
    /// means what is attached now.
    public func followGeneratedPictures(from baseline: [String: Set<String>]? = nil,
                                        _ changed: @escaping @MainActor (String) -> Void) async {
        var last = baseline ?? generatedPictureAttachments()
        while !Task.isCancelled {
            let next = generatedPictureAttachments()
            for id in Set(last.keys).union(next.keys).sorted() where last[id] != next[id] { changed(id) }
            last = next
            // Starts watching before anything else runs on the main actor, so no change falls between the read above
            // and the wait.
            await GeneratedPictureWatch.nextChange { _ = self.generatedPictureAttachments() }
        }
    }

    /// The saved pictures of each open session, by attachment id: what a phone host compares to know when to send a
    /// session's whole transcript again (`RemoteUpdate.transcriptUpdated`).
    public func generatedPictureAttachments() -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for card in generatedImages.records where card.status == .saved && card.toolItemID != nil {
            guard let session = session(card.sessionID), let row = card.toolItemID,
                  session.attachments[row]?.contains(where: { $0.id == card.attachmentID }) == true else { continue }
            result[card.sessionID, default: []].insert(card.attachmentID)
        }
        return result
    }
}

/// Waits for the next change of what a main-actor read reads, or for the task's cancellation.
private enum GeneratedPictureWatch {
    @MainActor
    static func nextChange(_ read: @MainActor () -> Void) async {
        let gate = Gate()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                gate.arm(continuation)
                withObservationTracking { read() } onChange: { gate.open() }
            }
        } onCancel: {
            gate.open()
        }
    }

    /// Resumes its waiter once, whichever comes first: the change, or the cancellation (which can come before the
    /// waiter is armed).
    private final class Gate: Sendable {
        private struct State {
            var waiter: CheckedContinuation<Void, Never>?
            var opened = false
        }
        private let state = Mutex(State())

        func arm(_ waiter: CheckedContinuation<Void, Never>) {
            let resumeNow = state.withLock { state -> Bool in
                if state.opened { return true }
                state.waiter = waiter
                return false
            }
            if resumeNow { waiter.resume() }
        }

        func open() {
            let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.opened = true
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume()
        }
    }
}
