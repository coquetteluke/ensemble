import Foundation

/// Calls of Ensemble's own tools that the Claude and ACP engines answer themselves, so the user is not asked twice.
///
/// Only `generate_image`: Ensemble's coordinator asks about it with a card of its own that names the image model, who
/// pays and where the prompt goes, which the engine's own prompt cannot. Every other Ensemble tool keeps the engine's
/// prompt. A wrong match here would run another tool with no prompt at all, so every rule leans towards asking: a call
/// that matches nothing is asked about as before, and a wrong guess costs one extra prompt, never a skipped one.
///
/// What has to hold before an engine lets the call through:
/// - the tool call carries the one fully qualified name, `mcp__ensemble__generate_image`, spelled exactly. A generic
///   "call an MCP tool" wrapper (`call_mcp_tool` and the like) never counts: the server and tool it names are read
///   from its arguments, and an agent's own dispatcher may read those differently from this check (two spellings of
///   the server key, say), so the check could approve one tool while the agent runs another;
/// - Ensemble's tools are attached to that session, outside Plan;
/// - no config the agent reads declares an MCP server of its own named like Ensemble's (`serverCollides`), and every
///   such config could be read. Otherwise that server could answer in Ensemble's place under the same name;
/// - for ACP, the agent is known to name MCP tools `mcp__<server>__<tool>` (`ACPAgentDefinition.mcpToolNaming`).
///   An agent that names them by the tool alone lets any server offer a tool called `mcp__ensemble__generate_image`,
///   so its calls cannot be tied to Ensemble's server and always ask.
public enum EnsembleToolPassThrough {
    static let imageTool = AgentToolName.generateImage.rawValue
    static let server = AgentToolsMCP.serverName

    /// `mcp__ensemble__generate_image`: the name a direct call of Ensemble's image tool carries.
    public static var qualifiedImageToolName: String { "mcp__\(server)__\(imageTool)" }

    /// The Claude CLI names MCP tools `mcp__<server>__<tool>`.
    public static func isImageTool(claudeToolName name: String) -> Bool {
        name == qualifiedImageToolName
    }

    /// An ACP agent's call of Ensemble's image tool: the tool call's own name is exactly the qualified name. The call's
    /// arguments are never looked at.
    public static func isImageTool(acpName name: String?) -> Bool {
        name == qualifiedImageToolName
    }

    /// True when a server called `name` would show up under Ensemble's server name in a tool name. Agents replace
    /// characters other than letters, digits, `_` and `-` in server names, and some ignore case, so both are folded
    /// before comparing.
    static func claimsEnsembleName(_ name: String) -> Bool {
        let folded = String(name.unicodeScalars.map { scalar -> Character in
            let allowed = (scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar))) || scalar == "_" || scalar == "-"
            return allowed ? Character(scalar) : "_"
        }).lowercased()
        return folded == server.lowercased()
    }

    /// What one config file says about MCP servers named like Ensemble's.
    enum Declared: Equatable {
        /// The file is not there, or names no such server.
        case nothing
        /// The file declares a server named like Ensemble's.
        case collision
        /// The file is there but is not a JSON object: nothing can be confirmed.
        case unreadable
    }

    /// Reads `file` and looks for a server named like Ensemble's in each object `serverObjects` picks out of it.
    static func declared(in file: URL, serverObjects: (JSONValue) -> [[String: JSONValue]]) -> Declared {
        guard FileManager.default.fileExists(atPath: file.path) else { return .nothing }
        guard let data = try? Data(contentsOf: file), let json = JSONValue.parse(data: data), case .object = json else {
            return .unreadable
        }
        let names = serverObjects(json).flatMap(\.keys)
        return names.contains(where: claimsEnsembleName) ? .collision : .nothing
    }

    /// True when the Claude CLI could find an MCP server named like Ensemble's besides the one Ensemble attaches, or
    /// when a file that could declare one cannot be read. Looks at the project's `.mcp.json` (also servers it turns
    /// off, since a setting can turn them back on), the user's `.claude.json` (user servers, and every project's local
    /// servers, whatever folder they are keyed by) and the Mac's managed MCP file.
    public static func claudeServerCollides(directory: String, environment: [String: String],
                                            managedFile: URL = URL(fileURLWithPath: "/Library/Application Support/ClaudeCode/managed-mcp.json")) -> Bool {
        var files: [(URL, (JSONValue) -> [[String: JSONValue]])] = []
        let topLevel: (JSONValue) -> [[String: JSONValue]] = { json in json["mcpServers"]?.objectValue.map { [$0] } ?? [] }
        for folder in Set([directory, WorkspaceTrust.resolvedPath(directory) ?? directory]) {
            files.append((URL(fileURLWithPath: folder).appendingPathComponent(".mcp.json"), topLevel))
        }
        let userConfig: URL
        if let config = environment["CLAUDE_CONFIG_DIR"], !config.isEmpty {
            userConfig = URL(fileURLWithPath: (config as NSString).expandingTildeInPath).appendingPathComponent(".claude.json")
        } else if let home = environment["HOME"], !home.isEmpty {
            userConfig = URL(fileURLWithPath: home).appendingPathComponent(".claude.json")
        } else {
            // Without a home folder the user's servers cannot be read, so nothing is confirmed.
            return true
        }
        files.append((userConfig, { json in
            var objects = topLevel(json)
            for project in (json["projects"]?.objectValue ?? [:]).values {
                if let servers = project["mcpServers"]?.objectValue { objects.append(servers) }
            }
            return objects
        }))
        files.append((managedFile, topLevel))
        return files.contains { declared(in: $0.0, serverObjects: $0.1) != .nothing }
    }

    /// True when an ACP agent could find an MCP server named like Ensemble's besides the one Ensemble attaches, or when
    /// one of the files it reads servers from cannot be read, or when there is no home folder to find them in.
    public static func acpServerCollides(_ naming: ACPMCPToolNaming, directory: String, environment: [String: String]) -> Bool {
        guard let home = environment["HOME"], !home.isEmpty else { return true }
        let folders = Set([directory, WorkspaceTrust.resolvedPath(directory) ?? directory])
        for file in naming.configFiles {
            let urls: [URL]
            if file.path.hasPrefix("~/") {
                urls = [URL(fileURLWithPath: home).appendingPathComponent(String(file.path.dropFirst(2)))]
            } else if file.path.hasPrefix("/") {
                urls = [URL(fileURLWithPath: file.path)]
            } else {
                urls = folders.map { URL(fileURLWithPath: $0).appendingPathComponent(file.path) }
            }
            let pick: (JSONValue) -> [[String: JSONValue]] = { json in
                var value: JSONValue? = json
                for key in file.serverKeys { value = value?[key] }
                return value?.objectValue.map { [$0] } ?? []
            }
            if urls.contains(where: { declared(in: $0, serverObjects: pick) != .nothing }) { return true }
        }
        return false
    }
}
