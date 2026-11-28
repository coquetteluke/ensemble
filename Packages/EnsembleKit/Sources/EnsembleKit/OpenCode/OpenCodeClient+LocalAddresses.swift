import Foundation

// Where OpenCode reaches Ollama and LM Studio: `GET /api/model` lists each model with its provider's `settings.baseURL`.
extension OpenCodeClient: EngineLocalRuntimeAddresses {
    public func localRuntimeAddresses() async -> [String: String]? {
        let response: Wire.LocationEnvelope<[Wire.Lossy<ImageWire.Model>]>
        do {
            response = try await get("/api/model", query: Self.location(defaultDirectory))
        } catch {
            return nil
        }
        let local = Set(LocalRuntime.known.map(\.id))
        var addresses: [String: String] = [:]
        for model in response.data.compactMap(\.value) where local.contains(model.providerID) && addresses[model.providerID] == nil {
            if let base = model.settings?.baseURL, !base.isEmpty { addresses[model.providerID] = base }
        }
        return addresses
    }
}
