#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// OpenCode's place for a session on a model that reads text only and a helper on a model that reads pictures: every
/// prompt is recorded, and a prompt to the picture model is answered at once.
final class PictureFakeEngine: RouterFakeEngine, @unchecked Sendable {
    struct Sent: Equatable, Sendable {
        var model: ModelRef?
        var text: String
        var files: [String]
    }

    static let textOnly = ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b")
    static let vision = ModelRef(providerID: "lmstudio", id: "gemma-vision")
    static let unknown = ModelRef(providerID: "custom", id: "mystery")

    let sent = Mutex<[Sent]>([])
    let visionFails = Mutex(false)
    var prompts: [Sent] { sent.withLock { $0 } }

    override func prompt(_ sessionID: String, text: String, files: [URL]) async throws {
        let model = state.withLock { state in state.sessions.first { $0.id == sessionID }?.model }
        sent.withLock { $0.append(Sent(model: model, text: text, files: files.map(\.lastPathComponent))) }
        guard model == Self.vision else { return }
        if visionFails.withLock({ $0 }) {
            send(.executionEnded(sessionID: sessionID, outcome: "failed", error: "The model is not loaded"))
        } else {
            send(.textEnded(sessionID: sessionID, itemID: "description", text: "shot.png\nA login form. The red text says: Name is empty."))
            send(.executionEnded(sessionID: sessionID, outcome: "completed", error: nil))
        }
    }
}

@MainActor
@Suite(.serialized) struct DescribePicturesTests {
    /// A store on the fake, a folder with one picture and one text file, and a session on `model`.
    static func make(sessionModel: ModelRef = PictureFakeEngine.textOnly)
        async throws -> (store: SessionStore, engine: PictureFakeEngine, session: SessionModel, picture: URL, notes: URL, folder: URL) {
        let engine = PictureFakeEngine(name: "opencode")
        engine.state.withLock {
            $0.models = [
                ModelInfo(ref: PictureFakeEngine.textOnly, name: "Qwen 2.5 Coder", providerName: "Ollama", inputKinds: ["text"]),
                ModelInfo(ref: PictureFakeEngine.vision, name: "Gemma Vision", providerName: "LM Studio", inputKinds: ["text", "image"]),
                ModelInfo(ref: PictureFakeEngine.unknown, name: "Mystery", providerName: "Custom"),
            ]
        }
        let store = SessionStore(engine: EngineRouter(fallback: engine))
        await store.start()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ens-describe-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = folder.appendingPathComponent("shot.png")
        let notes = folder.appendingPathComponent("notes.txt")
        try TestPictures.png.write(to: picture)
        try "the steps".write(to: notes, atomically: true, encoding: .utf8)
        let session = try await store.newSession(directory: folder.path, model: sessionModel, permissionMode: .ask)
        return (store, engine, session, picture, notes, folder)
    }

    @Test func aModelThatCannotReadPicturesGetsADescriptionInTheirPlace() async throws {
        let (store, engine, session, picture, notes, folder) = try await Self.make()
        defer {
            store.stopListening()
            try? FileManager.default.removeItem(at: folder)
        }
        store.taskRouting.setRoute(.model(PictureFakeEngine.vision), for: .describePictures)
        await store.send("What is wrong here?", files: [picture, notes], to: session.id)

        // The routed model got only the picture, in a helper that never shows and is deleted.
        let prompts = engine.prompts
        #expect(prompts.count == 2)
        #expect(prompts.first?.model == PictureFakeEngine.vision && prompts.first?.files == ["shot.png"])
        #expect(prompts.first?.text.contains("Pictures: shot.png") == true)
        // The session's model got the user's words, the description, and the other file; not the picture.
        let own = try #require(prompts.last)
        #expect(own.model == PictureFakeEngine.textOnly && own.files == ["notes.txt"])
        #expect(own.text.hasPrefix("What is wrong here?"))
        #expect(own.text.contains("The red text says: Name is empty.") && own.text.contains("Gemma Vision described them"))
        #expect(own.text.contains("it is not the user's own words"))
        // The transcript shows what the user typed and attached, and one line saying who described the pictures.
        guard case .user(let rowID, let shown, _)? = session.items.first else {
            Issue.record("no user row: \(session.items)")
            return
        }
        #expect(shown == "What is wrong here?")
        #expect(session.attachments[rowID]?.count == 2)
        #expect(session.items.contains { if case .notice(_, let text) = $0 { text == "Pictures described by Gemma Vision" } else { false } })
        #expect(store.taskRouting.trace(for: .describePictures, subject: session.id)?.label == "Written by Gemma Vision")
        try await waitUntil("the helper to be forgotten") { store.hiddenSessionIDs.isEmpty }
        #expect(engine.calls.contains { $0.hasPrefix("delete:") })
        #expect(store.sidebarOrder.map(\.id) == [session.id])
    }

    @Test func aFailedDescriptionSendsThePicturesAsTheyAre() async throws {
        let (store, engine, session, picture, notes, folder) = try await Self.make()
        defer {
            store.stopListening()
            try? FileManager.default.removeItem(at: folder)
        }
        store.taskRouting.setRoute(.model(PictureFakeEngine.vision), for: .describePictures)
        engine.visionFails.withLock { $0 = true }
        await store.send("What is wrong here?", files: [picture, notes], to: session.id)
        let own = try #require(engine.prompts.last)
        #expect(own == PictureFakeEngine.Sent(model: PictureFakeEngine.textOnly, text: "What is wrong here?", files: ["shot.png", "notes.txt"]))
        #expect(session.items.contains {
            if case .notice(_, let text) = $0 { text == "Gemma Vision could not describe the pictures, so they were sent as they are" } else { false }
        })
        let trace = try #require(store.taskRouting.trace(for: .describePictures, subject: session.id))
        #expect(trace.failedModelName == "Gemma Vision" && trace.failure == "The model is not loaded")
    }

    @Test func nothingIsDescribedWhenItIsNotNeeded() async throws {
        // Off (no model routed): the message goes out as it is.
        let (store, engine, session, picture, notes, folder) = try await Self.make()
        defer {
            store.stopListening()
            try? FileManager.default.removeItem(at: folder)
        }
        await store.send("Look", files: [picture, notes], to: session.id)
        #expect(engine.prompts == [PictureFakeEngine.Sent(model: PictureFakeEngine.textOnly, text: "Look", files: ["shot.png", "notes.txt"])])
        // Routed, but no picture is attached.
        store.taskRouting.setRoute(.model(PictureFakeEngine.vision), for: .describePictures)
        engine.send(.executionEnded(sessionID: session.id, outcome: "completed", error: nil))
        try await waitUntil("the turn to end") { !session.isWorking }
        await store.send("Read this", files: [notes], to: session.id)
        #expect(engine.prompts.count == 2 && engine.prompts.last?.files == ["notes.txt"])

        // A session whose model reads pictures, and one whose model does not say what it reads, get the pictures.
        for model in [PictureFakeEngine.vision, PictureFakeEngine.unknown] {
            let (other, otherEngine, otherSession, otherPicture, _, otherFolder) = try await Self.make(sessionModel: model)
            defer {
                other.stopListening()
                try? FileManager.default.removeItem(at: otherFolder)
            }
            other.taskRouting.setRoute(.model(PictureFakeEngine.vision), for: .describePictures)
            await other.send("Look", files: [otherPicture], to: otherSession.id)
            #expect(otherEngine.prompts.last?.text == "Look" && otherEngine.prompts.last?.files == ["shot.png"], "\(model)")
            #expect(otherEngine.prompts.count == 1, "no helper was asked for \(model)")
        }
        #expect(DescribePictures.isPicture(URL(fileURLWithPath: "/tmp/a.JPG")) && !DescribePictures.isPicture(URL(fileURLWithPath: "/tmp/a.pdf")))
        #expect(!DescribePictures.cannotReadPictures(nil))
        let long = DescribePictures.addition(description: String(repeating: "x", count: 7000), pictures: [picture, picture], describedBy: "M")
        #expect(long.contains("2 pictures") && long.contains("[description cut short]") && long.count < 6500)
    }
}
#endif
