import Foundation

/// Calls of Ensemble's own tools that the Claude and ACP engines answer themselves, so the user is not asked twice.
///
/// Only `generate_image`: Ensemble's coordinator asks about it with a card of its own that names the image model, who
/// pays and where the prompt goes, which the engine's own prompt cannot. Every other Ensemble tool keeps the engine's
/// prompt. An engine lets the call through only outside Plan and only while Ensemble's tools are attached to the
/// session; a call that matches nothing here is asked about as before, so a wrong guess costs one extra prompt and
/// never a skipped one.
public enum EnsembleToolPassThrough {
    static let imageTool = AgentToolName.generateImage.rawValue
    static let server = AgentToolsMCP.serverName

    /// The Claude CLI names MCP tools `mcp__<server>__<tool>`.
    public static func isImageTool(claudeToolName name: String) -> Bool {
        name == "mcp__\(server)__\(imageTool)"
    }

    /// An ACP agent's tool call for Ensemble's image tool: either named for the server and the tool, or a generic
    /// "call an MCP tool" call whose arguments name both. The server must be Ensemble's and the tool `generate_image`;
    /// a tool of the same name on another server is not let through.
    ///
    /// Not captured from a real agent: agy's `call_mcp_tool` was seen in its tool list only, so its argument names are
    /// covered in the spellings agy uses elsewhere (`ServerName`, `ToolName`) and the common ones.
    public static func isImageTool(acpName name: String?, rawInput: JSONValue?) -> Bool {
        let lowered = name?.lowercased() ?? ""
        let direct = ["mcp__\(server)__\(imageTool)", "mcp_\(server)_\(imageTool)", "\(server)__\(imageTool)",
                      "\(server)_\(imageTool)", "\(server).\(imageTool)", "\(server)/\(imageTool)"]
        if direct.contains(lowered) { return true }
        guard ["call_mcp_tool", "mcp_tool", "use_mcp_tool"].contains(lowered), let input = rawInput?.objectValue else { return false }
        func value(_ keys: [String]) -> String? {
            for key in keys { if let text = input[key]?.stringValue { return text } }
            return nil
        }
        return value(["ServerName", "serverName", "server_name", "server"]) == server
            && value(["ToolName", "toolName", "tool_name", "tool", "name"]) == imageTool
    }
}
