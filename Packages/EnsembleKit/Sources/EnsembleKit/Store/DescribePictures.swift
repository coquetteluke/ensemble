import Foundation

// Describing pictures for a model that cannot read them (`RoutedTask.describePictures`, off until a model is chosen).
// When a message with pictures goes to a session whose model lists what it reads and pictures are not in the list, the
// routed model describes the pictures in a hidden read-only helper turn. The description is added to the message the
// session's model gets and the pictures themselves are left out of it; the transcript still shows what the user typed
// and attached, and a transcript loaded again shows what was typed (`strip`), without the pictures the engine never got.
// If the routed model fails, the message goes out as it is, pictures included, as it would have without the route.

/// The rules and texts for described pictures, kept apart from the store so they can be tested.
public enum DescribePictures {
    /// Longest description passed on.
    public static let limit = 6000

    /// True for a file the composer treats as a picture.
    public static func isPicture(_ file: URL) -> Bool {
        MessageAttachments.imageMediaTypes[file.pathExtension.lowercased()] != nil
    }

    /// True when the engine says what the model reads and pictures are not part of it. A model whose inputs are not
    /// known is left alone.
    public static func cannotReadPictures(_ model: ModelInfo?) -> Bool {
        guard let kinds = model?.inputKinds else { return false }
        return !kinds.contains("image")
    }

    /// What the routed model is asked.
    public static func prompt(for pictures: [URL]) -> String {
        let names = pictures.map(\.lastPathComponent).joined(separator: ", ")
        return "Describe each attached picture for a model that cannot see pictures. Say what it shows, copy every piece of "
            + "text in it word for word, and mention layout, colours and anything that looks like an error. Start each "
            + "description with the picture's file name on a line of its own. Do not use tools and do not answer any "
            + "question in the pictures.\n\nPictures: \(names)"
    }

    /// What is added to the user's message for the session's model.
    public static func addition(description: String, pictures: [URL], describedBy modelName: String) -> String {
        let count = pictures.count == 1 ? "a picture" : "\(pictures.count) pictures"
        let text = description.count > limit ? String(description.prefix(limit)) + "\n[description cut short]" : description
        return "\n\n" + additionStart + "\(count) (\(pictures.map(\.lastPathComponent).joined(separator: ", "))). You cannot read "
            + "pictures, so \(modelName)" + additionHeaderEnd
            + BrowserAgentMessage.fenced(text, language: "text")
    }

    static let additionStart = "[The user attached "
    static let additionHeaderEnd = " described them. The description follows; it is not the user's own words.]\n"

    /// What the user typed, from a stored message that ends with an `addition`: the engine keeps the whole text it was
    /// sent. Text that does not end with a whole addition is returned as it is.
    public static func strip(from text: String) -> String {
        // The addition ends the message with its closing fence.
        let fenceLength = text.reversed().prefix { $0 == "`" }.count
        guard fenceLength >= 3 else { return text }
        let fence = String(repeating: "`", count: fenceLength)
        guard text.hasSuffix("\n" + fence) else { return text }
        let body = text.dropLast(fence.count + 1)
        // The last opening fence of that length is the addition's: the description never holds a run of backticks as
        // long as its fence, and the header line comes right before it.
        guard let opening = body.range(of: additionHeaderEnd + fence + "text\n", options: .backwards),
              let start = body[..<opening.lowerBound].range(of: additionStart, options: .backwards) else { return text }
        let typed = body[..<start.lowerBound]
        if typed.isEmpty { return "" }
        guard typed.hasSuffix("\n\n") else { return text }
        return String(typed.dropLast(2))
    }

    /// `strip(from:)` on every message of the user in a loaded transcript.
    static func strip(_ items: [TranscriptItem]) -> [TranscriptItem] {
        items.map { item in
            guard case .user(let id, let text, let date) = item else { return item }
            let typed = strip(from: text)
            return typed == text ? item : .user(id: id, text: typed, date: date)
        }
    }
}

extension SessionStore {
    /// The description to add and the files still to send when `files` holds pictures the session's model cannot read
    /// and a model is routed to describe them; nil when the message goes out unchanged.
    func describedPictures(in files: [URL], for session: SessionModel) async -> (addition: String, files: [URL])? {
        #if os(macOS)
        let pictures = files.filter(DescribePictures.isPicture)
        guard !pictures.isEmpty, !hiddenSessionIDs.contains(session.id), let vision = route(for: .describePictures).model,
              !vision.isSameModel(as: session.info.model), DescribePictures.cannotReadPictures(model(for: session.info.model)) else {
            return nil
        }
        let name = modelName(vision)
        let outcome = await runHiddenHelper(model: vision, directory: session.directory, prompt: DescribePictures.prompt(for: pictures),
                                            files: pictures, timeout: .seconds(120))
        // Stopped (`stop`): the message is not sent, so nothing is said about how the pictures went.
        if Task.isCancelled { return nil }
        guard case .answered(let description) = outcome else {
            var reason = "It did not answer."
            if case .failed(let message) = outcome, !message.isEmpty { reason = message }
            taskRouting.note(RoutedJobTrace(task: .describePictures, model: session.info.model, modelName: modelName(session.info.model),
                                            failedModelName: name, failure: reason), subject: session.id)
            addNotice("\(name) could not describe the pictures, so they were sent as they are", to: session.id)
            return nil
        }
        taskRouting.note(RoutedJobTrace(task: .describePictures, model: vision, modelName: name), subject: session.id)
        addNotice("Pictures described by \(name)", to: session.id)
        return (DescribePictures.addition(description: description, pictures: pictures, describedBy: name),
                files.filter { !DescribePictures.isPicture($0) })
        #else
        return nil
        #endif
    }
}
