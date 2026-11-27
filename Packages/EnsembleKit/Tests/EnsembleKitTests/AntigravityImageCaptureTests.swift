import Foundation
import Testing
@testable import EnsembleKit

/// The one recorded agy turn that was asked for a picture (`Fixtures/acp/agy-image-subagent.jsonl`, agy 1.5.10). agy
/// hands the picture to its built-in image subagent and ends the turn before the picture exists, so a one-off helper
/// turn cannot bring a picture back, and Ensemble does not offer Gemini through Antigravity for image generation.
@Suite struct AntigravityImageCaptureTests {
    static let name = "agy-image-subagent.jsonl"

    @Test func theHelperAskedForOnePictureOnFlashInDefaultMode() throws {
        let sent = try ACPFixtures.lines(Self.name).filter { !$0.incoming }.map(\.message)
        let methods = sent.compactMap { $0["method"]?.stringValue }
        #expect(methods == ["initialize", "session/new", "session/set_config_option", "session/set_config_option",
                            "session/set_config_option", "session/prompt", "session/close"])
        let options = sent.filter { $0["method"]?.stringValue == "session/set_config_option" }
            .compactMap { message -> String? in
                guard let id = message["params"]?["configId"]?.stringValue, let value = message["params"]?["value"]?.stringValue else { return nil }
                return "\(id)=\(value)"
            }
        #expect(options == ["model=gemini-3.8-flash", "thought_level=low", "mode=default"])
        #expect(sent[1]["params"]?["mcpServers"] == .array([]))
        let prompt = try #require(sent.first { $0["method"]?.stringValue == "session/prompt" }?["params"]?["prompt"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(prompt.contains("generate_image"))
        #expect(prompt.contains("ImageName"))
    }

    @Test func agyStartsItsImageSubagentAndEndsTheTurnWithoutAPicture() throws {
        let replay = try ACPFixtures.replay(Self.name)
        let tools = ACPFixtures.tools(replay.state.items)
        // agy never called generate_image itself: the subagent, then a timer to check on it.
        #expect(tools.map(\.name) == ["invoke_subagent", "schedule"])
        #expect(!tools.contains { $0.name.contains("image") && $0.name != "invoke_subagent" })
        #expect(tools.map(\.title) == ["Subagent: Image Generator", "Timer, 60 s: Subagent timeout check"])
        #expect(tools[0].inputJSON.contains("image-generator"))
        #expect(tools.allSatisfy { $0.outputPreview == nil })
        // Nothing asked for permission, and the turn ended on its own while the subagent still worked.
        #expect(replay.asks.isEmpty)
        #expect(ACPFixtures.texts(replay.state.items) == ["Waiting for the image generator subagent to finish generating the picture."])
        let stop = try #require(try ACPFixtures.result(Self.name, method: "session/prompt"))
        #expect(stop["stopReason"]?.stringValue == "end_turn")
        // No picture file was named anywhere in what agy sent.
        let received = try ACPFixtures.lines(Self.name).filter(\.incoming).map { $0.message.prettyJSONText }.joined(separator: "\n")
        for picture in [".png", ".jpg", ".jpeg", ".webp", "ensemble-image-probe."] {
            #expect(!received.contains(picture), "\(picture)")
        }
    }

    @Test func otherToolsKeepTheirOwnTitles() {
        #expect(ACPFormatting.agentToolTitle(name: "invoke_subagent", rawInput: ["Role": "Browser", "TypeName": "browser"]) == "Subagent: Browser")
        #expect(ACPFormatting.agentToolTitle(name: "invoke_subagent", rawInput: ["TypeName": "image-generator"]) == "Subagent: image-generator")
        #expect(ACPFormatting.agentToolTitle(name: "invoke_subagent", rawInput: [:]) == nil)
        #expect(ACPFormatting.agentToolTitle(name: "schedule", rawInput: ["DurationSeconds": 600]) == "Timer, 10 min")
        #expect(ACPFormatting.agentToolTitle(name: "schedule", rawInput: ["CronExpression": "0 9 * * *"]) == nil)
        #expect(ACPFormatting.agentToolTitle(name: "run_command", rawInput: ["Role": "x"]) == nil)
        #expect(ACPFormatting.agentToolTitle(name: nil, rawInput: ["Role": "x"]) == nil)
    }
}
