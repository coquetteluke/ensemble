#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// A saved picture hangs on the row of the tool call that asked for it, in the session's attachments table, and goes
/// to the phone with the transcript: no new row kind, no new message.
@MainActor @Suite struct GeneratedPictureRowsTests {
    static func tool(_ id: String, _ name: String, input: String = "{}") -> TranscriptItem {
        .tool(ToolCallInfo(id: id, name: name, title: name, inputJSON: input, status: .succeeded))
    }

    static func saved(id: String = "Card-1:x", session: String = "s1", anchor: String?, path: String = "/tmp/pics/fox.png",
                      format: String? = "PNG", tool: String? = nil) -> GeneratedImage {
        GeneratedImage(id: id, sessionID: session, prompt: "A fox", modelName: "Mock Image 1", path: path, format: format,
                       status: .saved, anchorItemID: anchor, toolItemID: tool)
    }

    @Test func theAttachmentIDIsStableAndSafeForThePhonesCache() throws {
        let card = Self.saved(anchor: nil)
        #expect(card.attachmentID == "generated-card-1x")
        let attachment = try #require(card.attachment)
        #expect(attachment.id == card.attachmentID)
        #expect(attachment.kind == .image)
        #expect(attachment.name == "fox.png")
        #expect(attachment.mediaType == "image/png")
        #expect(attachment.path == "/tmp/pics/fox.png")
        #expect(Self.saved(anchor: nil, path: "/tmp/a.jpg", format: nil).attachment?.mediaType == "image/jpeg")
        // Only a saved picture with a file is an attachment.
        var waiting = card
        waiting.status = .generating
        #expect(waiting.attachment == nil)
        #expect(Self.saved(anchor: nil, path: "").attachment == nil)
    }

    @Test func theRowIsTheFirstImageCallFromTheAnchorOnThatNoOtherCardUses() {
        let items: [TranscriptItem] = [
            .user(id: "u1", text: "Make two pictures", date: Date()),
            Self.tool("t0", "mcp__ensemble__generate_image"),
            .agentText(id: "a1", text: "One more", agentID: nil, streaming: false),
            Self.tool("t1", "bash"),
            Self.tool("t2", "ensemble_generate_image"),
            Self.tool("t3", "call_mcp_tool", input: #"{"ServerName": "ensemble", "ToolName": "generate_image"}"#),
            Self.tool("t4", "call_mcp_tool", input: #"{"ServerName": "rea", "ToolName": "read_bytes"}"#),
        ]
        #expect(GeneratedPictureRows.row(for: Self.saved(anchor: "u1"), in: items, taken: []) == "t0")
        #expect(GeneratedPictureRows.row(for: Self.saved(anchor: "u1"), in: items, taken: ["t0"]) == "t2")
        #expect(GeneratedPictureRows.row(for: Self.saved(anchor: "a1"), in: items, taken: ["t2"]) == "t3")
        // An older call before the anchor is never taken; a generic MCP call of another tool is not an image call.
        #expect(GeneratedPictureRows.row(for: Self.saved(anchor: "t4"), in: items, taken: []) == nil)
        // Without the anchor in the transcript, the newest image call.
        #expect(GeneratedPictureRows.row(for: Self.saved(anchor: "gone"), in: items, taken: []) == "t3")
        #expect(GeneratedPictureRows.row(for: Self.saved(anchor: nil), in: items, taken: ["t3", "t2"]) == "t0")
    }

    /// Two calls in one reply: engines show both rows before either call reaches Ensemble, so both cards anchor on the
    /// newer row. Each picture still hangs on the row that asked for it, whichever is saved first: the row's prompt
    /// tells them apart.
    @Test func callsMadeTogetherEachGetTheRowThatAskedForThem() {
        let items: [TranscriptItem] = [
            .user(id: "u1", text: "Draw a fox and an owl", date: Date()),
            Self.tool("t1", "mcp__ensemble__generate_image", input: #"{"prompt": "A fox", "path": "fox.png"}"#),
            Self.tool("t2", "mcp__ensemble__generate_image", input: #"{"prompt": "  An owl\n", "path": "owl.png"}"#),
        ]
        let fox = Self.saved(id: "fox", anchor: "t2")
        var owl = Self.saved(id: "owl", anchor: "t2")
        owl.prompt = "An owl"
        // The owl is saved first, then the fox.
        #expect(GeneratedPictureRows.row(for: owl, in: items, taken: []) == "t2")
        #expect(GeneratedPictureRows.row(for: fox, in: items, taken: ["t2"]) == "t1")
        // The fox is saved first, then the owl.
        #expect(GeneratedPictureRows.row(for: fox, in: items, taken: []) == "t1")
        #expect(GeneratedPictureRows.row(for: owl, in: items, taken: ["t1"]) == "t2")
        // A row another card already took is never taken twice, even with the same prompt, and a row that asked for
        // another picture is not this one's.
        #expect(GeneratedPictureRows.row(for: fox, in: items, taken: ["t1", "t2"]) == nil)
        #expect(GeneratedPictureRows.row(for: fox, in: items, taken: ["t1"]) == nil)
        // An engine that shows the input another way: no row names the card's prompt, so the first free image row from
        // the anchor on is used, as before.
        var shownOtherwise = Self.saved(id: "other", anchor: "u1")
        shownOtherwise.prompt = "A fox, drawn in ink"
        #expect(GeneratedPictureRows.row(for: shownOtherwise, in: items, taken: []) == "t1")
        #expect(GeneratedPictureRows.row(for: shownOtherwise, in: items, taken: ["t1"]) == "t2")
        // agy's generic MCP call carries the prompt in its arguments, as an object or as JSON text.
        let agy: [TranscriptItem] = [
            .user(id: "u1", text: "Draw", date: Date()),
            Self.tool("g1", "call_mcp_tool", input: #"{"ServerName": "ensemble", "ToolName": "generate_image", "Arguments": {"prompt": "A fox"}}"#),
            Self.tool("g2", "call_mcp_tool", input: #"{"ServerName": "ensemble", "ToolName": "generate_image", "Arguments": "{\"prompt\": \"An owl\"}"}"#),
        ]
        #expect(GeneratedPictureRows.row(for: owl, in: agy, taken: []) == "g2")
        #expect(GeneratedPictureRows.row(for: fox, in: agy, taken: ["g2"]) == "g1")
    }

    /// The same through the store: two pictures saved in the opposite order to their calls land on their own rows.
    @Test func picturesSavedOutOfOrderLandOnTheirOwnRows() throws {
        let store = SessionStore(engine: RouterFakeEngine(name: "fake"))
        store.seed(StoreSeed(sessions: [EngineSession(id: "s1", title: "Pictures", directory: "/tmp/p")],
                             transcripts: ["s1": [
                                .user(id: "u1", text: "Draw a fox and an owl", date: Date()),
                                Self.tool("t1", "ensemble_generate_image", input: #"{"prompt": "A fox"}"#),
                                Self.tool("t2", "ensemble_generate_image", input: #"{"prompt": "An owl"}"#),
                             ]]))
        var owl = Self.saved(id: "owl", anchor: "t2", path: "/tmp/pics/owl.png")
        owl.prompt = "An owl"
        store.generatedImages.add(owl)
        store.generatedImages.add(Self.saved(id: "fox", anchor: "t2"))
        #expect(store.attachGeneratedPicture("owl"))
        #expect(store.attachGeneratedPicture("fox"))
        let session = try #require(store.session("s1"))
        #expect(session.attachments["t1"]?.map(\.id) == ["generated-fox"])
        #expect(session.attachments["t2"]?.map(\.id) == ["generated-owl"])
    }

    /// agy's generic MCP call is a picture's row only when it names Ensemble's server and the image tool.
    @Test func aGenericMCPCallMustNameEnsemblesServerAndTheImageTool() {
        func row(_ input: String) -> Bool {
            GeneratedPictureRows.isImageToolRow(ToolCallInfo(id: "t", name: "call_mcp_tool", title: "", inputJSON: input, status: .succeeded))
        }
        #expect(row(#"{"ServerName": "ensemble", "ToolName": "generate_image", "Arguments": {"prompt": "A fox"}}"#))
        #expect(row(#"{"ServerName": "Ensemble", "ToolName": "generate_image"}"#))
        #expect(!row(#"{"ServerName": "pictures", "ToolName": "generate_image"}"#))
        #expect(!row(#"{"ServerName": "ensemble", "ToolName": "propose_session"}"#))
        #expect(!row(#"{"ServerName": "rea", "ToolName": "read_bytes", "Arguments": {"note": "generate_image ensemble"}}"#))
        #expect(!row(#"{"ToolName": "generate_image"}"#))
        #expect(!row("generate_image ensemble"))
        // agy's own image tool and other tools are not Ensemble's.
        #expect(!GeneratedPictureRows.isImageToolRow(ToolCallInfo(id: "t", name: "generate_image", title: "", status: .succeeded)))
        #expect(!GeneratedPictureRows.isImageToolRow(ToolCallInfo(id: "t", name: "invoke_subagent", title: "",
                                                                  inputJSON: #"{"TypeName": "image-generator"}"#, status: .succeeded)))
    }

    /// The phone host hears of each session whose pictures changed, once per change, and stops when cancelled.
    @Test func thePhoneHostHearsOfEachSessionWhosePicturesChanged() async throws {
        let store = SessionStore(engine: RouterFakeEngine(name: "fake"))
        store.seed(StoreSeed(sessions: [EngineSession(id: "s1", title: "Pictures", directory: "/tmp/p"),
                                        EngineSession(id: "s2", title: "Other", directory: "/tmp/q")],
                             transcripts: ["s1": [Self.tool("t1", "ensemble_generate_image"), Self.tool("t2", "ensemble_generate_image")],
                                           "s2": [Self.tool("t9", "mcp__ensemble__generate_image")]]))
        let heard = HeardSessions()
        let baseline = store.generatedPictureAttachments()
        let watching = Task { @MainActor in
            await store.followGeneratedPictures(from: baseline) { heard.ids.append($0) }
        }

        store.generatedImages.add(Self.saved(id: "c1", anchor: "t1"))
        #expect(store.attachGeneratedPicture("c1"))
        try await waitUntil("first picture heard") { heard.ids == ["s1"] }

        // A card that is still being made changes nothing the phone sees.
        var making = Self.saved(id: "c-making", session: "s2", anchor: "t9")
        making.status = .generating
        store.generatedImages.add(making)
        store.generatedImages.add(Self.saved(id: "c2", anchor: "t2"))
        #expect(store.attachGeneratedPicture("c2"))
        try await waitUntil("second picture heard") { heard.ids == ["s1", "s1"] }
        store.generatedImages.update("c-making") { $0.status = .saved }
        #expect(store.attachGeneratedPicture("c-making"))
        try await waitUntil("other session heard") { heard.ids == ["s1", "s1", "s2"] }

        watching.cancel()
        await watching.value
        // The watch has ended: a later picture is not heard.
        store.generatedImages.add(Self.saved(id: "c3", anchor: nil, tool: "t1"))
        #expect(store.attachGeneratedPicture("c3"))
        #expect(store.generatedPictureAttachments()["s1"]?.count == 3)
        #expect(heard.ids == ["s1", "s1", "s2"])
    }

    @Test func aSavedPictureHangsOnItsRowAndGoesToThePhoneWithoutItsPath() throws {
        let store = SessionStore(engine: RouterFakeEngine(name: "fake"))
        let photo = MessageAttachment(id: "u1:0", kind: .image, name: "sketch.png", mediaType: "image/png", path: "/tmp/sketch.png")
        store.seed(StoreSeed(sessions: [EngineSession(id: "s1", title: "Pictures", directory: "/tmp/p")],
                             transcripts: ["s1": [
                                .user(id: "u1", text: "", date: Date()),
                                Self.tool("t1", "mcp__ensemble__generate_image", input: #"{"prompt": "A fox"}"#),
                                .agentText(id: "a1", text: "Saved.", agentID: nil, streaming: false),
                             ]],
                             attachments: ["u1": [photo]]))
        let card = Self.saved(anchor: "u1")
        store.generatedImages.add(card)

        #expect(store.attachGeneratedPicture(card.id))
        let session = try #require(store.session("s1"))
        let expected = try #require(card.attachment)
        #expect(session.attachments["t1"] == [expected])
        #expect(store.generatedImages.image(card.id)?.toolItemID == "t1")
        // Again: nothing changes, and the user's own picture is untouched.
        #expect(!store.attachGeneratedPicture(card.id))
        #expect(session.attachments["u1"] == [photo])
        #expect(store.generatedPictureAttachments() == ["s1": [card.attachmentID]])

        let rows = RemoteTranscript.remoteRows(session.items, attachments: session.attachments)
        #expect(rows.attachments["t1"]?.map(\.id) == [card.attachmentID])
        #expect(rows.attachments["t1"]?.first?.path == nil)
        #expect(rows.attachments["u1"]?.first?.path == nil)
        // The stand-in words are for user rows only: the tool row keeps its shape.
        #expect(rows.items[0] == .user(id: "u1", text: "Picture", date: session.items[0].userDate ?? Date()))
        #expect(rows.items[1] == session.items[1])
    }

    /// Taking a saved card away takes its picture off the row, so the phone stops showing it; other pictures stay.
    @Test func aPictureLeavesItsRowWhenItsCardIsTakenAway() throws {
        let store = SessionStore(engine: RouterFakeEngine(name: "fake"))
        store.seed(StoreSeed(sessions: [EngineSession(id: "s1", title: "Pictures", directory: "/tmp/p")],
                             transcripts: ["s1": [Self.tool("t1", "ensemble_generate_image")]]))
        store.generatedImages.add(Self.saved(id: "c1", anchor: nil, tool: "t1"))
        store.generatedImages.add(Self.saved(id: "c2", anchor: nil, tool: "t1"))
        #expect(store.attachGeneratedPictures() == ["s1"])
        #expect(store.session("s1")?.attachments["t1"]?.count == 2)

        #expect(store.detachGeneratedPicture("c1"))
        #expect(store.session("s1")?.attachments["t1"]?.map(\.id) == ["generated-c2"])
        #expect(!store.detachGeneratedPicture("c1"))
        #expect(store.detachGeneratedPicture("c2"))
        #expect(store.session("s1")?.attachments["t1"] == nil)
        #expect(store.generatedPictureAttachments().isEmpty)
        // A card that never hung on a row changes nothing.
        store.generatedImages.add(Self.saved(id: "c3", anchor: nil))
        #expect(!store.detachGeneratedPicture("c3"))
    }

    @Test func cardsThatAreNotSavedOrHaveNoRowAddNothing() {
        let store = SessionStore(engine: RouterFakeEngine(name: "fake"))
        store.seed(StoreSeed(sessions: [EngineSession(id: "s1", title: "Pictures", directory: "/tmp/p")],
                             transcripts: ["s1": [.user(id: "u1", text: "Draw", date: Date()), Self.tool("t1", "bash")]]))
        var failed = Self.saved(id: "c-failed", anchor: "u1")
        failed.status = .failed("No")
        store.generatedImages.add(failed)
        store.generatedImages.add(Self.saved(id: "c-norow", anchor: "u1"))
        store.generatedImages.add(Self.saved(id: "c-gone", session: "gone", anchor: nil))
        #expect(store.attachGeneratedPictures().isEmpty)
        #expect(store.session("s1")?.attachments.isEmpty == true)
        #expect(store.generatedPictureAttachments().isEmpty)
    }

    @Test func savedPicturesComeBackOnTheirRowsAfterARelaunch() {
        let store = SessionStore(engine: RouterFakeEngine(name: "fake"))
        store.seed(StoreSeed(sessions: [EngineSession(id: "s1", title: "Pictures", directory: "/tmp/p")],
                             transcripts: ["s1": [Self.tool("t1", "ensemble_generate_image"), Self.tool("t2", "ensemble_generate_image")]]))
        store.generatedImages.add(Self.saved(id: "c1", anchor: nil, tool: "t1"))
        store.generatedImages.add(Self.saved(id: "c2", anchor: "t1"))
        #expect(store.attachGeneratedPictures() == ["s1"])
        #expect(store.session("s1")?.attachments["t1"]?.map(\.id) == ["generated-c1"])
        #expect(store.session("s1")?.attachments["t2"]?.map(\.id) == ["generated-c2"])
    }
}

/// The sessions a picture watch reported, in order.
@MainActor final class HeardSessions {
    var ids: [String] = []
}

private extension TranscriptItem {
    var userDate: Date? {
        if case .user(_, _, let date) = self { return date }
        return nil
    }
}

/// A Mac whose one session gets a generated picture while the phone has it open.
actor GeneratedPictureHost: RemoteHost {
    private var transcriptValue: RemoteTranscript
    private let picture: Data
    private var continuations: [UUID: AsyncStream<RemoteUpdate>.Continuation] = [:]

    init(transcript: RemoteTranscript, picture: Data) {
        transcriptValue = transcript
        self.picture = picture
    }

    func hubSnapshot() async -> RemoteHubSnapshot { RemoteHubSnapshot(sessions: []) }
    func transcript(sessionID: String) async throws -> RemoteTranscript {
        guard sessionID == transcriptValue.sessionID else { throw RemoteError(.notFound, "No session \(sessionID)") }
        return transcriptValue
    }
    func rooms() async -> [RemoteRoom] { [] }
    func usageSummary() async -> RemoteUsageSummary { RemoteUsageSummary() }
    func updates() async -> AsyncStream<RemoteUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<RemoteUpdate>.makeStream(bufferingPolicy: .bufferingNewest(64))
        continuations[id] = continuation
        return stream
    }
    func sendMessage(_ text: String, to target: RemoteTarget, agent: String?) async throws {}
    func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws {}
    func setPermissionMode(_ mode: PermissionMode, for target: RemoteTarget) async throws {}
    func interrupt(_ target: RemoteTarget) async throws {}
    func controlRoom(_ roomID: UUID, action: RemoteRoomAction) async throws {}

    func attachmentPreview(sessionID: String, attachmentID: String) async throws -> RemoteAttachmentPreview {
        guard sessionID == transcriptValue.sessionID,
              transcriptValue.attachments.values.flatMap({ $0 }).contains(where: { $0.id == attachmentID }) else {
            throw RemoteError(.notFound, "No picture \(attachmentID)")
        }
        return RemoteAttachmentPreview(attachmentID: attachmentID, mediaType: "image/png", data: picture)
    }

    /// The picture landed: the whole transcript goes out again, as the Mac's phone host does when
    /// `SessionStore.followGeneratedPictures` reports the session.
    func land(_ transcript: RemoteTranscript) {
        transcriptValue = transcript
        for continuation in continuations.values { continuation.yield(.transcriptUpdated(transcript: transcript)) }
    }
}

@MainActor @Suite(.serialized) struct GeneratedPictureLoopbackTests {
    @Test func aPictureThatLandsReachesTheOpenChatUnderItsToolRow() async throws {
        let store = SessionStore(engine: RouterFakeEngine(name: "fake"))
        let items: [TranscriptItem] = [
            .user(id: "u1", text: "Draw a fox", date: Date()),
            GeneratedPictureRowsTests.tool("t1", "mcp__ensemble__generate_image", input: #"{"prompt": "A fox"}"#),
        ]
        store.seed(StoreSeed(sessions: [EngineSession(id: "s1", title: "Pictures", directory: "/tmp/p")], transcripts: ["s1": items]))
        func remote() throws -> RemoteTranscript {
            let session = try #require(store.session("s1"))
            let rows = RemoteTranscript.remoteRows(session.items, attachments: session.attachments)
            return RemoteTranscript(sessionID: "s1", title: "Pictures", items: rows.items, attachments: rows.attachments)
        }
        let host = GeneratedPictureHost(transcript: try remote(), picture: TestPictures.png)
        let token = RemoteToken.generate()
        let server = RemoteServer(host: host, token: token, configuration: RemoteServer.Configuration(
            port: 0, bindAddresses: ["127.0.0.1"], macName: "Loopback Mac", heartbeatInterval: .seconds(15), helloTimeout: .seconds(30)))
        try await server.start()
        defer { Task { await server.stop() } }
        let port = try #require(await server.boundPort)
        let client = RemoteClient(pairing: RemotePairing(hosts: ["127.0.0.1"], port: Int(port), token: token, macName: "Loopback Mac"),
                                  deviceName: "Test Phone", deviceID: "test-\(UUID().uuidString)")
        client.handshakeTimeout = .seconds(30)
        client.requestTimeout = .seconds(60)
        client.start()
        defer { client.stop() }
        try await waitUntil("connected") { client.state.isConnected }
        try await client.open(sessionID: "s1")
        try await waitUntil("transcript open") { client.openTranscript?.sessionID == "s1" }
        #expect(client.openTranscript?.attachments.isEmpty == true)

        // As the Mac's phone host does: each session whose pictures changed goes out again whole.
        let baseline = store.generatedPictureAttachments()
        let watching = Task { @MainActor in
            await store.followGeneratedPictures(from: baseline) { sessionID in
                guard sessionID == "s1", let transcript = try? remote() else { return }
                Task { await host.land(transcript) }
            }
        }
        defer { watching.cancel() }
        let card = GeneratedPictureRowsTests.saved(anchor: "u1")
        store.generatedImages.add(card)
        #expect(store.attachGeneratedPicture(card.id))

        try await waitUntil("picture under the tool row") { client.openTranscript?.attachments["t1"]?.isEmpty == false }
        let picture = try #require(client.openTranscript?.attachments["t1"]?.first)
        #expect(picture.id == card.attachmentID)
        #expect(picture.kind == .image)
        #expect(picture.path == nil)
        #expect(client.openTranscript?.items == items)
        let preview = try await client.attachmentPreview(sessionID: "s1", attachmentID: picture.id)
        #expect(preview.data == TestPictures.png)
    }
}
#endif
