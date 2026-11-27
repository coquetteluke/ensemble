import Foundation

/// OpenCode's turn errors as the transcript shows them. Most pass through as they are; the ones that mean nothing to
/// a person become a plain sentence that says what to do.
public enum EngineErrorText {
    /// OpenCode fails a turn with "Compaction summary did not match the required template" when the model's context
    /// is too small for its own instructions (seen live with an 8,192 token context; about 10k is needed).
    public static let contextTooSmall = "This model's context is too small for the engine's instructions. Use a model with a larger context, or raise its context in the runtime's settings."

    /// The text the transcript shows for an error OpenCode reported.
    public static func shown(_ message: String) -> String {
        if message.localizedCaseInsensitiveContains("Compaction summary did not match the required template") {
            return contextTooSmall
        }
        return message
    }

    /// True when `shown` replaced the engine's text with a sentence of its own.
    static func isRewritten(_ message: String) -> Bool {
        shown(message) != message
    }
}
