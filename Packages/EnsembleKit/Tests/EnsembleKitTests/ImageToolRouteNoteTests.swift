#if os(macOS)
import Foundation
import Synchronization
import Testing
@testable import EnsembleKit

/// A host whose image route can be switched, for the server's tool list.
final class ImageRouteHost: AgentToolsHost, Sendable {
    private let routed = Mutex(false)

    func set(_ value: Bool) { routed.withLock { $0 = value } }

    func handle(_ call: AgentToolCall, caller: AgentToolsCaller) async -> AgentToolResult { .text("ok") }
    func session(_ sessionID: String, isIn folder: String, server: String) async -> Bool { false }
    func rootSession(of sessionID: String) async -> String? { sessionID }
    func record(_ entry: AgentToolsLogEntry) async {}
    func imageRouteIsSet() async -> Bool { routed.withLock { $0 } }
}

/// Engines keep their own image tools. Only while the user has an image model chosen do the server's instructions and
/// `generate_image`'s description ask agents to use Ensemble's tool for pictures instead.
@Suite(.serialized) struct ImageToolRouteNoteTests {
    static func imageDescription(_ list: JSONValue) -> String? {
        (list["tools"]?.arrayValue ?? []).first { $0["name"]?.stringValue == "generate_image" }?["description"]?.stringValue
    }

    @Test func theTextsAskForEnsemblesToolOnlyWhileAModelIsChosen() throws {
        let routed = try #require(Self.imageDescription(AgentToolsMCP.toolsList(imageRouteSet: true)))
        let open = try #require(Self.imageDescription(AgentToolsMCP.toolsList(imageRouteSet: false)))
        #expect(routed.contains("instead of an image tool of your own"))
        #expect(!open.contains("instead of an image tool of your own"))
        #expect(open.contains("use an image tool of your own if you have one"))
        #expect(open.contains("No image model is chosen yet"))
        #expect(AgentToolsMCP.instructions(imageRouteSet: true).contains("instead of an image tool of your own"))
        #expect(!AgentToolsMCP.instructions(imageRouteSet: false).contains("instead of an image tool of your own"))
        #expect(AgentToolsMCP.instructions(imageRouteSet: false).contains("use an image tool of your own if you have one"))
        // The tools themselves never change, so a session started before the choice can still call it.
        let names: (JSONValue) -> [String] = { ($0["tools"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue } }
        #expect(names(AgentToolsMCP.toolsList(imageRouteSet: true)) == names(AgentToolsMCP.toolsList(imageRouteSet: false)))
        #expect(names(AgentToolsMCP.toolsList) == AgentToolName.allCases.map(\.rawValue))
        // No em dashes in what agents read.
        #expect(!(routed + open + AgentToolsMCP.instructions(imageRouteSet: true)).contains("\u{2014}"))
    }

    @Test func theServerAsksTheHostWhenAnEngineConnects() throws {
        let server = AgentToolsServer(limits: .init())
        let host = ImageRouteHost()
        try server.start(host: host, executable: "/usr/bin/false", processes: AgentToolsFakeProcesses())
        defer { server.stop() }
        let path = try #require(server.socketPath)
        let key = try #require(server.attachment(for: .session("A"))).key

        func connect() throws -> (instructions: String?, description: String?) {
            let client = try AgentToolsRawClient(path: path)
            client.hello(key)
            client.request(1, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]])
            let instructions = client.next()?["result"]?["instructions"]?.stringValue
            client.request(2, "tools/list")
            let description = client.next().flatMap { $0["result"] }.flatMap(Self.imageDescription)
            return (instructions, description)
        }

        let before = try connect()
        #expect(before.instructions?.contains("use an image tool of your own if you have one") == true)
        #expect(before.description?.contains("No image model is chosen yet") == true)

        host.set(true)
        let after = try connect()
        #expect(after.instructions?.contains("instead of an image tool of your own") == true)
        #expect(after.description?.contains("instead of an image tool of your own") == true)
    }

    /// The app hangs a picture on its tool row (for the phone) only once the file is saved, once per picture.
    @Test @MainActor func theAppHearsOfEachSavedPictureOnce() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        app.add("A", mode: .bypass)
        let coordinator = app.coordinator()
        let caller = AgentToolsCaller(sessionID: "A", canUseSiteGrants: false)
        #expect(!(await coordinator.handle(.generateImage(GenerateImageInput(prompt: "A red fox")), caller: caller)).isError)
        let saved = try #require(coordinator.imageCards(for: "A").first)
        #expect(saved.status == .saved)
        #expect(app.savedCards == [saved.id])
        // A failed picture is not reported.
        app.answer = { _ in .failure(.provider("Busy")) }
        app.add("A", mode: .bypass, turn: "2")
        #expect(await coordinator.handle(.generateImage(GenerateImageInput(prompt: "A blue fox")), caller: caller).isError)
        #expect(app.savedCards == [saved.id])
    }

    @Test @MainActor func theCoordinatorCountsOnlyAModelThatIsOffered() async throws {
        let app = try ImageToolApp()
        defer { app.cleanUp() }
        let coordinator = app.coordinator()
        #expect(await coordinator.imageRouteIsSet())
        app.route = .notSet
        #expect(await !coordinator.imageRouteIsSet())
        app.route = .unavailable(name: "gone-image-1")
        #expect(await !coordinator.imageRouteIsSet())
    }
}
#endif
