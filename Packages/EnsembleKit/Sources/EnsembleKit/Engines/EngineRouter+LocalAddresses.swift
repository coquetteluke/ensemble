import Foundation

/// An engine that says where it reaches the local runtimes (Ollama, LM Studio): OpenCode's config can move a provider
/// to another address with `settings.baseURL`, and `LocalModelsCenter.followEngineAddresses` then looks there.
public protocol EngineLocalRuntimeAddresses: Sendable {
    /// The base address of each local runtime's provider id the engine lists. Nil when the engine did not answer.
    func localRuntimeAddresses() async -> [String: String]?
}

// The local runtimes are OpenCode providers, so the fallback engine, the shared OpenCode service, answers.
extension EngineRouter: EngineLocalRuntimeAddresses {
    public func localRuntimeAddresses() async -> [String: String]? {
        guard let fallback = registrations.first(where: \.isFallback),
              let engine = fallback.engine as? any EngineLocalRuntimeAddresses else { return nil }
        return await engine.localRuntimeAddresses()
    }
}
