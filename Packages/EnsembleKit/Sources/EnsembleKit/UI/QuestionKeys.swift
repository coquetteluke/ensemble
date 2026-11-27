import Foundation

/// What a key does to a question the app asks inside its own window, in place of a system alert or confirmation
/// dialog: Return or Enter answers with the question's action, Escape cancels it.
public enum QuestionKeys {
    public enum Answer: Equatable, Sendable {
        /// Do what the question asks about.
        case confirm
        /// Leave everything as it is.
        case cancel
    }

    /// The answer `key` gives, as `NSEvent.charactersIgnoringModifiers` reports the key (Escape is "\u{1B}"), or nil
    /// for a key that does not answer. Space never answers: it is too easy to hit. `typing` is true while a text field
    /// or the message box has the keyboard: Return then belongs to what is being typed, and only Escape answers.
    public static func answer(for key: Character, typing: Bool = false) -> Answer? {
        switch key {
        case "\u{1B}": .cancel
        case "\r", "\u{3}": typing ? nil : .confirm
        default: nil
        }
    }

    /// Whether Escape should close a page shown in the window (the screens that replaced sheets). A popover open over
    /// the page closes first, so one press never closes both.
    public static func escapeClosesPage(popoverOpen: Bool) -> Bool {
        !popoverOpen
    }
}
