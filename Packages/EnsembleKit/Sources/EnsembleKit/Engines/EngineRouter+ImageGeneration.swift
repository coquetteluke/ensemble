import Foundation

// Forwards `EngineImageGeneration` (Store/ImageGeneration.swift) to the fallback engine, the shared OpenCode service:
// its stateless image call uses the server's base configuration only, so no folder's own config is read, and it has
// every credential (the private server for untrusted folders has no browser sign-ins). The calling session's own engine
// does not matter: a Claude or Gemini session gets its pictures the same way.
extension EngineRouter: EngineImageGeneration {
    public func imageModels() async throws -> [ImageModel] {
        try await imageEngine().imageModels()
    }

    public func generateImage(_ request: ImageGenerationRequest) async throws -> GeneratedImageData {
        try await imageEngine().generateImage(request)
    }

    private func imageEngine() throws -> any EngineImageGeneration {
        guard let fallback = registrations.first(where: \.isFallback),
              let engine = fallback.engine as? any EngineImageGeneration else {
            throw ImageGenerationError.notSupported
        }
        return engine
    }
}
