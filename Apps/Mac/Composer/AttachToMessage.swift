import Foundation
import EnsembleKit

/// "Attach to message" from outside the message box (the Files pane): the file joins the attachments of a
/// session's message box, the same list the paperclip, a drop and a paste fill.
@MainActor
enum AttachToMessage {
    /// What the Files pane's button does for the session on screen: the selected session's message box takes the
    /// file (in split view that is the focused pane's session, the one the side pane shows). Nil when the window
    /// shows no session, in a room for one, and then the pane has no button.
    static func action(store: SessionStore, window: WindowState) -> ((String) -> Void)? {
        guard window.route == .session, let sessionID = store.selectedSessionID else { return nil }
        return { path in attach(path, to: sessionID, window: window) }
    }

    /// Adds the file to the session's message box and moves the keyboard there. A file that is already attached is
    /// not added twice, and a file that is gone (the viewer can show a path whose file was removed since) is not
    /// added at all. False when nothing was added.
    @discardableResult
    static func attach(_ path: String, to sessionID: String, window: WindowState) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let before = window.attachments[sessionID] ?? []
        let after = ComposerAttachments.adding([URL(fileURLWithPath: path)], to: before)
        window.composerFocusToken &+= 1
        guard after.count > before.count else { return false }
        window.attachments[sessionID] = after
        return true
    }
}
