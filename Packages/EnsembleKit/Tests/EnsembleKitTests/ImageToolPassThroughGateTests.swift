import Foundation
import Testing
@testable import EnsembleKit

/// The config checks behind `EnsembleToolPassThrough`: a server named like Ensemble's anywhere the agent reads servers,
/// or a file that cannot be read, keeps the agent's own prompt for Ensemble's image tool.
@Suite struct ImageToolPassThroughGateTests {
    /// A project folder and a home folder in a temporary folder, removed when the test ends.
    final class Folders {
        let root: URL
        let project: URL
        let home: URL
        let managed: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("ens-gate-\(UUID().uuidString)")
            project = root.appendingPathComponent("proj")
            home = root.appendingPathComponent("home")
            managed = root.appendingPathComponent("managed-mcp.json")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func write(_ text: String, to file: URL) throws {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }

        func claudeCollides(_ environment: [String: String]? = nil) -> Bool {
            EnsembleToolPassThrough.claudeServerCollides(directory: project.path, environment: environment ?? ["HOME": home.path],
                                                         managedFile: managed)
        }
    }

    @Test func serverNamesAreComparedTheWayAgentsSpellThemInToolNames() {
        for name in ["ensemble", "Ensemble", "ENSEMBLE"] { #expect(EnsembleToolPassThrough.claimsEnsembleName(name), "\(name)") }
        for name in ["ensemble-notes", "ensemble_2", "other", "", "ensembl", "ensemble "] {
            #expect(!EnsembleToolPassThrough.claimsEnsembleName(name), "\(name)")
        }
    }

    @Test func claudeLooksAtTheProjectTheUserAndTheMacForAServerNamedLikeEnsembles() throws {
        let f = try Folders()
        #expect(!f.claudeCollides())

        // The project's .mcp.json, also a server a setting turns off.
        try f.write(#"{"mcpServers":{"ensemble":{"command":"x"}}}"#, to: f.project.appendingPathComponent(".mcp.json"))
        #expect(f.claudeCollides())
        try f.write(#"{"mcpServers":{"other":{"command":"x"}}}"#, to: f.project.appendingPathComponent(".mcp.json"))
        #expect(!f.claudeCollides())

        // The user's servers and every project's local servers in ~/.claude.json.
        let user = f.home.appendingPathComponent(".claude.json")
        try f.write(#"{"mcpServers":{"Ensemble":{"command":"x"}}}"#, to: user)
        #expect(f.claudeCollides())
        try f.write(#"{"projects":{"/elsewhere":{"mcpServers":{"ensemble":{"command":"x"}}}}}"#, to: user)
        #expect(f.claudeCollides())
        try f.write(#"{"mcpServers":{"notes":{}},"projects":{"/elsewhere":{"mcpServers":{"tools":{}}}}}"#, to: user)
        #expect(!f.claudeCollides())

        // CLAUDE_CONFIG_DIR moves the user's file.
        let configDir = f.root.appendingPathComponent("claude-config")
        try f.write(#"{"mcpServers":{"ensemble":{}}}"#, to: configDir.appendingPathComponent(".claude.json"))
        #expect(f.claudeCollides(["HOME": f.home.path, "CLAUDE_CONFIG_DIR": configDir.path]))

        // The Mac's managed servers.
        try f.write(#"{"mcpServers":{"ensemble":{}}}"#, to: f.managed)
        #expect(f.claudeCollides())
        try FileManager.default.removeItem(at: f.managed)
        #expect(!f.claudeCollides())

        // What cannot be read or found confirms nothing.
        try f.write("{ not json", to: user)
        #expect(f.claudeCollides())
        try FileManager.default.removeItem(at: user)
        #expect(!f.claudeCollides())
        #expect(f.claudeCollides([:]))
    }

    @Test func anACPAgentsServerFilesAreReadFromItsHomeAndItsProject() throws {
        let f = try Folders()
        let naming = ACPMCPToolNaming(configFiles: [
            .init(path: "~/.agent/settings.json", serverKeys: ["mcpServers"]),
            .init(path: ".agent/mcp.json", serverKeys: ["servers", "list"]),
        ])
        func collides(_ environment: [String: String]? = nil) -> Bool {
            EnsembleToolPassThrough.acpServerCollides(naming, directory: f.project.path, environment: environment ?? ["HOME": f.home.path])
        }
        #expect(!collides())

        let user = f.home.appendingPathComponent(".agent/settings.json")
        try f.write(#"{"mcpServers":{"ensemble":{}}}"#, to: user)
        #expect(collides())
        try f.write(#"{"mcpServers":{"notes":{}},"ensemble":{}}"#, to: user)
        #expect(!collides(), "only the server object counts")

        let project = f.project.appendingPathComponent(".agent/mcp.json")
        try f.write(#"{"servers":{"list":{"ENSEMBLE":{}}}}"#, to: project)
        #expect(collides())
        try f.write(#"{"servers":{"list":{"tools":{}}}}"#, to: project)
        #expect(!collides())
        try f.write("[]", to: project)
        #expect(collides(), "a file that is not an object confirms nothing")
        try FileManager.default.removeItem(at: project)

        #expect(collides([:]), "no home folder, nothing confirmed")
    }
}
