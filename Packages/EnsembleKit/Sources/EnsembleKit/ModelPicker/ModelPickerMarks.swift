import Foundation

// What the model picker says about one model besides its name and how it is paid for: what the model's local runtime
// says (not running, no tool calling, a small context) and what the model cannot do for the job the picker chooses a
// model for (`ModelFit`). Pure rules, so the notes are tested without a view.

/// A short line under a model's name in the model picker.
public struct ModelPickerNote: Hashable, Sendable {
    public enum Tone: Hashable, Sendable {
        /// The picker's usual grey.
        case plain
        /// Works, but badly: drawn in the warning colour.
        case warning
    }

    public var text: String
    public var tone: Tone

    public init(_ text: String, tone: Tone = .plain) {
        self.text = text
        self.tone = tone
    }
}

/// The picker's marks on one model's row.
public struct ModelPickerMarks: Hashable, Sendable {
    /// False when the row is greyed out and cannot be picked.
    public var pickable: Bool
    public var note: ModelPickerNote?
    /// The context the right column shows instead of the engine's: what a local model really runs with.
    public var context: Int?
    /// Sentences added to the row's tooltip.
    public var help: [String]

    public init(pickable: Bool = true, note: ModelPickerNote? = nil, context: Int? = nil, help: [String] = []) {
        self.pickable = pickable
        self.note = note
        self.context = context
        self.help = help
    }

    /// Nothing to say: an ordinary row.
    public static let none = ModelPickerMarks()

    /// The marks for a model.
    ///
    /// - Parameters:
    ///   - name: the model's name, for the tooltip's sentences.
    ///   - local: what the model's runtime says about it. Nil for a model not on a local runtime Ensemble looks at, and
    ///     for one the runtime does not have (it is not running, or the model was removed).
    ///   - runtime: the runtime the model is on, when Ensemble looks at it.
    ///   - problem: why the runtime cannot run the model now. It greys the row out.
    ///   - fit: what the model cannot do for the job (`ModelFit.problems`), the most limiting first. A problem that
    ///     leaves nothing to send for greys the row out; the others are warnings.
    ///   - use: the job, for the tooltip's sentences.
    public static func marks(name: String, local: LocalModel?, runtime: LocalRuntime?, problem: LocalModelProblem?,
                             fit: [ModelFitProblem], use: ModelUse) -> ModelPickerMarks {
        var marks = ModelPickerMarks()
        if let local {
            marks.context = LocalModelText.shownContext(local)
            if let facts = LocalModelText.facts(local) { marks.help.append(facts) }
            if let context = LocalModelText.context(local) { marks.help.append("\(context) context") }
        }
        let small = local.flatMap(LocalModelText.tooSmallContext)
        if let problem {
            marks.pickable = false
            marks.note = ModelPickerNote(problem.text)
        } else if let first = fit.first {
            let canSend = ModelFit.canSendAnyway(first)
            marks.pickable = canSend
            marks.note = ModelPickerNote(note(for: first), tone: canSend ? .warning : .plain)
        } else if let small {
            marks.note = ModelPickerNote("\(LocalModelText.tokens(small)) context", tone: .warning)
        }
        for found in fit {
            marks.help.append(ModelFit.sentence(for: found, modelName: name, use: use))
        }
        if small != nil, let runtime {
            marks.help.append(LocalModelText.contextAdvice(runtime))
        }
        return marks
    }

    /// The note for a problem with the job, short enough for the line under a name.
    public static func note(for problem: ModelFitProblem) -> String {
        switch problem {
        case .noTools: "No tool calling"
        case .cannotReadPictures: "Cannot read pictures"
        case .conversationTooLong: "Too small for this conversation"
        }
    }
}
