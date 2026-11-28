import Foundation

// How an ACP agent's model choices become picker rows. Antigravity names each model twice: once per base model in its
// `model` config option ("gemini-4-hydrogen"), and once per base model and effort in the older `models` field
// ("gemini-4-hydrogen-xhigh"). Ensemble shows one row per base model, and each row's Effort control offers only the
// levels the agent lists for that model (Hydrogen and Neon have Extra, Carbon has not, the orchestrators have none).

enum ACPModelList {
    /// The effort levels of `model`: those of `levels` for which the agent lists `<model>-<level>`. When the agent sends
    /// no per-effort list at all, every level applies (the agent's own `thought_level` option is all there is).
    static func efforts(for model: String, levels: [String], listed: [ACPConfigChoice]) -> [String] {
        guard !listed.isEmpty else { return levels }
        let ids = Set(listed.map { $0.value.lowercased() })
        let lower = model.lowercased()
        return levels.filter { ids.contains("\(lower)-\($0.lowercased())") }
    }

    /// Efforts of every model of `choices`.
    static func effortsByModel(_ choices: [ACPConfigChoice], levels: [String], listed: [ACPConfigChoice]) -> [String: [String]] {
        Dictionary(choices.map { ($0.value, efforts(for: $0.value, levels: levels, listed: listed)) }, uniquingKeysWith: { a, _ in a })
    }

    /// True for a model of another maker that Antigravity runs on the user's Google plan (Claude, GPT-OSS).
    static func isOtherMaker(id: String, name: String) -> Bool {
        let id = id.lowercased(), name = name.lowercased()
        return !(id.hasPrefix("gemini") || name.hasPrefix("gemini") || name.hasPrefix("orchestrator"))
    }

    /// The suffix that marks a model of another maker run by Antigravity. `ModelCatalog` reads it too.
    static let throughAntigravity = "(through Antigravity)"

    /// The row name: Antigravity's own, with models of other makers marked so they are never taken for the Claude
    /// engine's or an API key's model of the same name.
    static func displayName(_ name: String, id: String, agentID: String) -> String {
        guard agentID == ACPAgentRegistry.antigravity.id, isOtherMaker(id: id, name: name) else { return name }
        return "\(name) \(throughAntigravity)"
    }

    /// The picker's models for an agent's catalog.
    static func models(_ choices: [ACPConfigChoice], effortsByModel: [String: [String]], fallbackEfforts: [String],
                       definition: ACPAgentDefinition, contextSizes: [String: Int], available: Bool,
                       inputKinds: [String]?) -> [ModelInfo] {
        choices.map { choice in
            ModelInfo(ref: ModelRef(providerID: definition.id, id: choice.value),
                      name: displayName(choice.name, id: choice.value, agentID: definition.id),
                      providerName: definition.providerName, contextLimit: contextSizes[choice.value],
                      variants: effortsByModel[choice.value] ?? fallbackEfforts, available: available,
                      supportsTools: true, inputKinds: inputKinds)
        }
    }
}
