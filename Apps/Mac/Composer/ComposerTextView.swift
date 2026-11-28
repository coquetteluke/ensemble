import SwiftUI
import AppKit
import EnsembleKit

/// Multi-line message field. Return sends, Shift-Return inserts a new line, Shift-Tab cycles the permission mode,
/// Command-Up and Command-Down walk through the messages already sent (when the composer takes them), Esc goes to the
/// composer (its menus, then Stop while the agent works).
/// Grows with its text up to `maxHeight`, then scrolls. Pasting or dropping files or a picture attaches them.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var focusToken: Int
    /// Point size; follows the window zoom.
    var fontSize: CGFloat = 14
    var textColor: NSColor
    var accentColor: NSColor
    var onSubmit: () -> Void
    /// Option-Return: steer the running agent immediately instead of queuing.
    var onSteer: (() -> Void)? = nil
    var onCycleMode: () -> Void
    /// Arrow keys, Tab, Return, Esc, Command-Up and Command-Down go here first (the composer's menus and message
    /// recall use them). Return true to consume.
    var onKey: (ComposerKey) -> Bool = { _ in false }
    /// The text was edited by hand, or the cursor moved (the `@` menu follows the word at the cursor).
    var onCursor: (ComposerCursorEvent) -> Void = { _ in }
    /// The composer's handle for changing the text through the text view (a picked file, a recalled message).
    var editor: ComposerTextEditor?
    /// Voice dictation: its text goes in at the cursor (replacing the selection), updated as recognition improves.
    var dictation: DictationController?
    /// Files and pictures pasted or dropped into the field.
    var onAttach: ([URL]) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = ComposerNSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.font = NSFont.systemFont(ofSize: fontSize)
        textView.textColor = textColor
        textView.insertionPointColor = accentColor
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        context.coordinator.settingText = true
        textView.string = text
        context.coordinator.settingText = false
        textView.setAccessibilityLabel("Message")
        context.coordinator.textView = textView
        context.coordinator.connect(dictation)
        editor?.coordinator = context.coordinator
        (textView as? ComposerNSTextView)?.onAttach = { [weak coordinator = context.coordinator] urls in
            coordinator?.parent.onAttach(urls)
        }
        DispatchQueue.main.async {
            context.coordinator.updateHeight()
            textView.window?.makeFirstResponder(textView)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.connect(dictation)
        editor?.coordinator = context.coordinator
        guard let textView = scroll.documentView as? NSTextView else { return }
        if textView.string != text {
            // The draft was changed elsewhere (sent, edited from the queue): dictated text has no place to go now.
            if context.coordinator.dictationRange != nil { dictation?.cancel() }
            // No cursor notice from here: this runs inside a view update, and the composer sees the new draft itself.
            context.coordinator.settingText = true
            textView.string = text
            context.coordinator.settingText = false
            context.coordinator.updateHeight()
            // The edits Undo holds were made to the text that was here; replayed on this one they would change the
            // wrong words, or fail on a range it no longer has.
            context.coordinator.undo.removeAllActions()
        }
        textView.textColor = textColor
        textView.insertionPointColor = accentColor
        if textView.font?.pointSize != fontSize {
            textView.font = NSFont.systemFont(ofSize: fontSize)
            context.coordinator.updateHeight()
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: NSTextView?
        var lastFocusToken: Int
        /// Where the text dictated so far sits, while dictating.
        var dictationRange: NSRange?
        private var dictationNeedsSpace = false
        private var applyingDictation = false
        private weak var connectedDictation: DictationController?
        /// The text is being set from the draft: no cursor notices.
        var settingText = false
        /// The composer is changing the text through `ComposerTextEditor`: it knows, so no cursor notices.
        private var applyingEdit = false
        /// The field's own Undo history, not the window's, so it can be cleared when a draft comes in from outside
        /// (another session's, the empty box after a send) without touching any other field's.
        let undo = UndoManager()

        init(_ parent: ComposerTextView) {
            self.parent = parent
            self.lastFocusToken = parent.focusToken
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            updateHeight()
            // Typing while dictating ends dictation; what was dictated stays.
            if !applyingDictation, dictationRange != nil { parent.dictation?.cancel() }
            if !applyingDictation, !applyingEdit { notifyCursor(textView, edited: true) }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !settingText, !applyingEdit, let textView = notification.object as? NSTextView else { return }
            notifyCursor(textView, edited: false)
        }

        /// The field lost the keyboard: there is no cursor to follow. Told a moment later, since the field can lose
        /// the keyboard in the middle of a view update.
        func textDidEndEditing(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let text = textView.string
            DispatchQueue.main.async { [weak self] in
                guard let self, self.textView?.window?.firstResponder !== self.textView else { return }
                self.parent.onCursor(ComposerCursorEvent(text: text, cursor: nil, edited: false, focused: false))
            }
        }

        private func notifyCursor(_ textView: NSTextView, edited: Bool) {
            let selection = textView.selectedRange()
            parent.onCursor(ComposerCursorEvent(text: textView.string, cursor: selection.length == 0 ? selection.location : nil,
                                                edited: edited))
        }

        // MARK: Edits from the composer

        /// Replaces `range` with `string` as one step Undo takes back, and puts the cursor at `cursor`. False, with
        /// nothing changed, when the range does not fit the text.
        func replace(_ range: NSRange, with string: String, cursor: Int) -> Bool {
            guard let textView, range.location >= 0, NSMaxRange(range) <= (textView.string as NSString).length,
                  textView.shouldChangeText(in: range, replacementString: string) else { return false }
            applyingEdit = true
            textView.replaceCharacters(in: range, with: string)
            textView.didChangeText()
            let length = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: min(max(cursor, 0), length), length: 0))
            applyingEdit = false
            textView.scrollRangeToVisible(textView.selectedRange())
            return true
        }

        /// Replaces the whole text and puts the cursor at its end.
        func setText(_ string: String) -> Bool {
            guard let textView else { return false }
            return replace(NSRange(location: 0, length: (textView.string as NSString).length), with: string,
                           cursor: (string as NSString).length)
        }

        /// Replaces the whole text and the attached files as one step (`withFiles`).
        func setText(_ string: String, files: [URL], previousFiles: [URL], currentFiles: @escaping @MainActor () -> [URL],
                     setFiles: @escaping @MainActor ([URL]) -> Void) -> Bool {
            withFiles(files, previousFiles: previousFiles, currentFiles: currentFiles, setFiles: setFiles) { setText(string) }
        }

        /// Replaces `range` with `string`, puts the cursor at `cursor` and changes the attached files, as one step
        /// (`withFiles`).
        func replace(_ range: NSRange, with string: String, cursor: Int, files: [URL], previousFiles: [URL],
                     currentFiles: @escaping @MainActor () -> [URL], setFiles: @escaping @MainActor ([URL]) -> Void) -> Bool {
            withFiles(files, previousFiles: previousFiles, currentFiles: currentFiles, setFiles: setFiles) {
                replace(range, with: string, cursor: cursor)
            }
        }

        /// Makes `edit` and moves the attached files from `previousFiles` to `files`, as one step: Undo takes the text
        /// back with the files this step added or took away (a file attached since, by a paste or a drop, stays), Redo
        /// brings both again.
        private func withFiles(_ files: [URL], previousFiles: [URL], currentFiles: @escaping @MainActor () -> [URL],
                               setFiles: @escaping @MainActor ([URL]) -> Void, edit: () -> Bool) -> Bool {
            guard let textView else { return false }
            guard let undo = textView.undoManager else {
                guard edit() else { return false }
                setFiles(files)
                return true
            }
            // Typing just before stays its own step.
            textView.breakUndoCoalescing()
            undo.beginUndoGrouping()
            let changed = edit()
            if changed {
                let added = files.filter { !ComposerAttachments.contains($0, in: previousFiles) }
                let removed = previousFiles.filter { !ComposerAttachments.contains($0, in: files) }
                registerFiles(adding: removed, removing: added, currentFiles: currentFiles, setFiles: setFiles, in: undo)
                setFiles(files)
            }
            undo.endUndoGrouping()
            return changed
        }

        /// Undo takes `removing` out of the files attached by then and puts `adding` back, and registers the opposite
        /// step, which is what Redo then runs.
        private func registerFiles(adding: [URL], removing: [URL], currentFiles: @escaping @MainActor () -> [URL],
                                   setFiles: @escaping @MainActor ([URL]) -> Void, in undo: UndoManager) {
            // The history is the field's own, so its steps hold it weakly (it would never be freed otherwise).
            undo.registerUndo(withTarget: self) { [weak undo] coordinator in
                MainActor.assumeIsolated {
                    setFiles(ComposerAttachments.adding(adding, to: ComposerAttachments.removing(removing, from: currentFiles())))
                    guard let undo else { return }
                    coordinator.registerFiles(adding: removing, removing: adding, currentFiles: currentFiles, setFiles: setFiles,
                                              in: undo)
                }
            }
        }

        // MARK: Dictation

        func connect(_ dictation: DictationController?) {
            guard let dictation, dictation !== connectedDictation else { return }
            connectedDictation = dictation
            dictation.onBegin = { [weak self] in self?.beginDictation() }
            dictation.onText = { [weak self] text in self?.insertDictated(text) }
            dictation.onEnd = { [weak self] in self?.dictationRange = nil }
        }

        private func beginDictation() {
            guard let textView else { return }
            textView.window?.makeFirstResponder(textView)
            let range = textView.selectedRange()
            dictationRange = range
            let string = textView.string as NSString
            if range.location > 0, range.location <= string.length {
                let previous = string.substring(with: NSRange(location: range.location - 1, length: 1))
                dictationNeedsSpace = previous.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            } else {
                dictationNeedsSpace = false
            }
        }

        /// Replaces the text dictated so far with the newest transcription and keeps the cursor after it.
        private func insertDictated(_ transcription: String) {
            guard let textView, let range = dictationRange,
                  NSMaxRange(range) <= (textView.string as NSString).length else { return }
            let piece = (dictationNeedsSpace && !transcription.isEmpty ? " " : "") + transcription
            guard textView.shouldChangeText(in: range, replacementString: piece) else { return }
            applyingDictation = true
            textView.replaceCharacters(in: range, with: piece)
            textView.didChangeText()
            applyingDictation = false
            let inserted = NSRange(location: range.location, length: (piece as NSString).length)
            dictationRange = inserted
            textView.setSelectedRange(NSRange(location: NSMaxRange(inserted), length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                } else if flags.contains(.option), let onSteer = parent.onSteer {
                    onSteer()
                } else if !parent.onKey(.submit) {
                    parent.onSubmit()
                }
                return true
            }
            let keys: [Selector: ComposerKey] = [
                #selector(NSResponder.moveUp(_:)): .up,
                #selector(NSResponder.moveDown(_:)): .down,
                #selector(NSResponder.insertTab(_:)): .tab,
                #selector(NSResponder.cancelOperation(_:)): .escape,
                // Command-Up and Command-Down. Not consumed, they move the cursor to the start or the end as usual.
                #selector(NSResponder.moveToBeginningOfDocument(_:)): .recallOlder,
                #selector(NSResponder.moveToEndOfDocument(_:)): .recallNewer,
            ]
            if let key = keys[selector], parent.onKey(key) { return true }
            if selector == #selector(NSResponder.insertBacktab(_:)) {
                parent.onCycleMode()
                return true
            }
            return false
        }

        func updateHeight() {
            guard let textView, let container = textView.textContainer, let layout = textView.layoutManager else { return }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height
            let lineHeight = layout.defaultLineHeight(for: textView.font ?? NSFont.systemFont(ofSize: parent.fontSize))
            let height = ceil(max(used, lineHeight) + textView.textContainerInset.height * 2)
            if abs(parent.height - height) > 0.5 {
                parent.height = height
            }
        }
    }
}

/// The message field's text view. A paste or a drop that carries files or a picture attaches them instead of typing
/// a path (a plain `NSTextView` types the path, and ignores a picture that has no file, such as a screenshot on the
/// clipboard).
final class ComposerNSTextView: NSTextView {
    var onAttach: (([URL]) -> Void)?

    override func paste(_ sender: Any?) {
        let urls = ComposerPasteboard.attachments(from: .general)
        if !urls.isEmpty, let onAttach {
            onAttach(urls)
        } else {
            super.paste(sender)
        }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        // Paste stays on with a picture on the clipboard (the text view only looks for text).
        if item.action == #selector(paste(_:)), ComposerPasteboard.hasAttachments(.general) { return true }
        return super.validateUserInterfaceItem(item)
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.fileURL, .png, .tiff]
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        ComposerPasteboard.hasAttachments(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        ComposerPasteboard.hasAttachments(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = ComposerPasteboard.attachments(from: sender.draggingPasteboard)
        if !urls.isEmpty, let onAttach {
            onAttach(urls)
            return true
        }
        return super.performDragOperation(sender)
    }
}

/// What on a pasteboard gets attached to the message instead of typed.
@MainActor
enum ComposerPasteboard {
    private static func fileURLs(_ pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    /// A picture with no text beside it: a screenshot, or a picture copied out of an app. Text with a picture (a
    /// copied part of a web page) is pasted as text.
    private static func hasLonePicture(_ pasteboard: NSPasteboard) -> Bool {
        let types = pasteboard.types ?? []
        return !types.contains(.string) && (types.contains(.png) || types.contains(.tiff))
    }

    static func hasAttachments(_ pasteboard: NSPasteboard) -> Bool {
        !fileURLs(pasteboard).isEmpty || hasLonePicture(pasteboard)
    }

    /// Files as they are; a picture that has no file is saved as a PNG in the picture cache first.
    static func attachments(from pasteboard: NSPasteboard,
                            cache: MessagePictureCache = MessagePictureCache(directory: MessagePictureCache.appDirectory)) -> [URL] {
        let files = fileURLs(pasteboard)
        if !files.isEmpty { return files }
        guard hasLonePicture(pasteboard) else { return [] }
        if let png = pasteboard.data(forType: .png), let url = cache.store(data: png) { return [url] }
        if let tiff = pasteboard.data(forType: .tiff), let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:]), let url = cache.store(data: png) {
            return [url]
        }
        return []
    }
}

/// Keys the composer offers to its menus and to message recall before handling them itself.
enum ComposerKey {
    case up, down, tab, escape, submit
    /// Command-Up: bring back the message sent before the one shown.
    case recallOlder
    /// Command-Down: the newer message again.
    case recallNewer
}

/// What the message field tells the composer when its text is edited by hand or its cursor moves.
struct ComposerCursorEvent: Equatable {
    var text: String
    /// The insertion point as a UTF-16 offset. Nil while text is selected, or when the field has lost the keyboard.
    var cursor: Int?
    /// True for an edit, false when only the cursor moved.
    var edited: Bool
    /// False when the field has just lost the keyboard.
    var focused = true
}

/// The composer's handle on its message field, for changes that belong in the field's own history: a picked file
/// put where its `@word` was, a recalled message swapped in. Undo takes them back and the cursor lands where typing
/// goes on. Both calls answer false, with nothing changed, while no field is on screen (snapshots).
@MainActor
final class ComposerTextEditor {
    fileprivate weak var coordinator: ComposerTextView.Coordinator?

    /// Replaces `range` (UTF-16 units) with `text` and puts the cursor at `cursor`.
    func replace(_ range: NSRange, with text: String, cursor: Int) -> Bool {
        coordinator?.replace(range, with: text, cursor: cursor) ?? false
    }

    /// Replaces the whole text and puts the cursor at its end.
    func setText(_ text: String) -> Bool {
        coordinator?.setText(text) ?? false
    }

    /// Replaces the whole text and puts `files` in place of `previousFiles` through `setFiles`, as one step: Undo puts
    /// the text back and takes away only the files this step added (a recalled message's), restoring the ones it took
    /// away; files attached since stay. `currentFiles` reads the attached files when Undo or Redo runs. Redo brings
    /// both again.
    func setText(_ text: String, files: [URL], previousFiles: [URL], currentFiles: @escaping @MainActor () -> [URL],
                 setFiles: @escaping @MainActor ([URL]) -> Void) -> Bool {
        coordinator?.setText(text, files: files, previousFiles: previousFiles, currentFiles: currentFiles, setFiles: setFiles) ?? false
    }

    /// `replace(_:with:cursor:)` and the change from `previousFiles` to `files` as one step, the same way as
    /// `setText(_:files:previousFiles:currentFiles:setFiles:)`: Undo takes a picked file back with its `@word`.
    func replace(_ range: NSRange, with text: String, cursor: Int, files: [URL], previousFiles: [URL],
                 currentFiles: @escaping @MainActor () -> [URL], setFiles: @escaping @MainActor ([URL]) -> Void) -> Bool {
        coordinator?.replace(range, with: text, cursor: cursor, files: files, previousFiles: previousFiles,
                             currentFiles: currentFiles, setFiles: setFiles) ?? false
    }

    /// Forgets what Undo holds: the field shows another session's draft now.
    func clearUndo() {
        coordinator?.undo.removeAllActions()
    }

    /// The window the message field is in; nil while no field is on screen.
    var window: NSWindow? { coordinator?.textView?.window }

    /// True while the message field has the keyboard. `keyWindow` is the window a key was pressed in: a key pressed
    /// in another window (a popover, a second window) is not the field's.
    func hasKeyboard(in keyWindow: NSWindow?) -> Bool {
        guard let textView = coordinator?.textView, let window = textView.window else { return false }
        if let keyWindow, keyWindow !== window { return false }
        return window.firstResponder === textView
    }
}
