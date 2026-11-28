import Foundation
import Testing
@testable import EnsembleKit

/// The Gemini group of the model picker from `agy acp` 1.5.10's `session/new` answer on the Google AI Pro plan,
/// recorded on 2026-11-28 with no prompt sent (`Fixtures/acp/agy-session-new-google-ai-pro.json`).
@Suite struct AntigravityModelListTests {
    static func setup() throws -> ACPSessionSetup {
        let json = try JSONDecoder().decode(JSONValue.self, from: Fixtures.data("acp/agy-session-new-google-ai-pro.json"))
        return ACPSessionSetup(result: json["result"] ?? .null)
    }

    static func models() throws -> [ModelInfo] {
        let setup = try setup()
        let options = setup.configOptions ?? []
        let modelOption = try #require(options.first { $0.category == "model" })
        let levels = options.first { $0.category == "thought_level" }?.choices.map(\.value) ?? []
        return ACPModelList.models(modelOption.choices,
                                   effortsByModel: ACPModelList.effortsByModel(modelOption.choices, levels: levels, listed: setup.models),
                                   fallbackEfforts: levels, definition: ACPAgentRegistry.antigravity, contextSizes: [:], available: true,
                                   inputKinds: ["text", "image"])
    }

    @Test func everyBaseModelIsOneRowWithItsOwnEfforts() throws {
        let models = try Self.models()
        #expect(models.map(\.ref.id) == ["gemini-4-neon", "gemini-4-carbon", "gemini-4-argon", "gemini-4-hydrogen",
                                         "gemini-pro-orchestrator-neon", "gemini-pro-orchestrator", "gemini-pro-orchestrator-argon",
                                         "gemini-3.8-flash", "claude-opus-5-5", "claude-sonnet-5-5", "gpt-oss-120b-medium"])
        let efforts = Dictionary(uniqueKeysWithValues: models.map { ($0.ref.id, $0.variants) })
        #expect(efforts["gemini-4-neon"] == ["low", "medium", "high", "xhigh"])
        #expect(efforts["gemini-4-hydrogen"] == ["low", "medium", "high", "xhigh"])
        #expect(efforts["gemini-4-carbon"] == ["low", "medium", "high"])
        #expect(efforts["gemini-3.8-flash"] == ["low", "medium", "high"])
        #expect(efforts["claude-opus-5-5"] == ["low", "medium", "high"])
        // Listed once, with no effort of its own.
        #expect(efforts["gemini-pro-orchestrator"] == [])
        #expect(efforts["gpt-oss-120b-medium"] == [])
    }

    @Test func otherMakersAreMarkedAsRunningThroughAntigravity() throws {
        let names = try Self.models().map(\.name)
        #expect(names.contains("Claude Opus 5.5 (through Antigravity)"))
        #expect(names.contains("GPT-OSS 120B (Medium) (through Antigravity)"))
        #expect(names.contains("Gemini 4 Neon"))
        #expect(names.contains("Orchestrator (Neon)"))
        #expect(!names.contains { $0.hasPrefix("Gemini") && $0.contains("Antigravity") })
    }

    @Test func theGeminiFolderShowsEveryModelAndTheClaudeFolderNone() throws {
        let claudeEngine = [ModelInfo(ref: ModelRef(providerID: "claude-code", id: "opus"), name: "Opus 5.5",
                                      providerName: "Claude (your subscription)")]
        let folders = ModelCatalog.folders(claudeEngine + (try Self.models()),
                                           billing: ["claude-code": .subscription, "antigravity": .subscription])
        let gemini = try #require(folders.first { $0.id == "gemini" })
        #expect(gemini.current.map(\.name) == ["Gemini 4 Neon", "Gemini 4 Carbon", "Gemini 4 Argon", "Gemini 4 Hydrogen",
                                               "Orchestrator (Neon)", "Orchestrator (Carbon)", "Orchestrator (Argon)",
                                               "Gemini 3.8 Flash", "Claude Opus 5.5 (through Antigravity)",
                                               "Claude Sonnet 5.5 (through Antigravity)", "GPT-OSS 120B (through Antigravity)"])
        #expect(gemini.older.isEmpty)
        // List rows drop the label and say it in a note instead.
        #expect(gemini.current.filter(\.runsThroughAntigravity).map(\.rowName) == ["Claude Opus 5.5", "Claude Sonnet 5.5", "GPT-OSS 120B"])
        #expect(gemini.current[0].rowName == "Gemini 4 Neon" && !gemini.current[0].runsThroughAntigravity)
        let claude = try #require(folders.first { $0.id == "claude" })
        #expect(claude.all.map(\.name) == ["Opus 5.5"])
        #expect(claude.all[0].routes.map(\.ref.providerID) == ["claude-code"])
        #expect(!folders.contains { $0.id == "chatgpt" })
    }

    @Test func withoutAPerEffortListEveryLevelApplies() {
        let choices = [ACPConfigChoice(value: "m", name: "M", description: nil)]
        #expect(ACPModelList.effortsByModel(choices, levels: ["low", "high"], listed: []) == ["m": ["low", "high"]])
    }

    @Test func otherAgentsKeepTheirNames() {
        #expect(ACPModelList.displayName("Claude Opus 5.5", id: "claude-opus-5-5", agentID: "opencode-acp") == "Claude Opus 5.5")
    }
}
