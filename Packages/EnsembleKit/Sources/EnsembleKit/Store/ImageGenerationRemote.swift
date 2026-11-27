import Foundation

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

    /// A tool row of a `generate_image` call: the Claude and OpenCode names, or an ACP agent's generic MCP call whose
    /// input names the tool.
    public static func isImageToolRow(_ tool: ToolCallInfo) -> Bool {
        if toolNames.contains(tool.name) { return true }
        return tool.name == "call_mcp_tool" && tool.inputJSON.contains(AgentToolName.generateImage.rawValue)
    }

    /// The first image tool row from the card's anchor on (the newest row when the call arrived, which engines show
    /// before they call the tool) that no other card uses. Without an anchor in `items`, the newest such row. Nil when
    /// there is none, for example for a call made by a subagent, whose row is in its own session.
    public static func row(for card: GeneratedImage, in items: [TranscriptItem], taken: Set<String>) -> String? {
        func candidate(_ item: TranscriptItem) -> String? {
            guard case .tool(let tool) = item, isImageToolRow(tool), !taken.contains(tool.id) else { return nil }
            return tool.id
        }
        if let anchor = card.anchorItemID, let start = items.firstIndex(where: { $0.id == anchor }) {
            return items[start...].lazy.compactMap(candidate).first
        }
        return items.reversed().lazy.compactMap(candidate).first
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
