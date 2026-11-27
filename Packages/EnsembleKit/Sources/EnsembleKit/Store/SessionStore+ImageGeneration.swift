import Foundation

// The store's side of image generation: the engine's image models for the routing row, the route the image tool uses,
// the call itself, and the cost booked in the usage ledger. The app hands these to `AgentToolsEnvironment` as they are.
extension SessionStore {
    /// Asks the engine for its image models and keeps them (`taskRouting.imageModels`) for the routing row and the image
    /// tool. An engine without image generation gives an empty list. A failed request keeps the last list.
    @discardableResult
    public func refreshImageModels() async -> [ImageModel] {
        guard let source = engine as? any EngineImageGeneration else {
            taskRouting.imageModels = []
            return []
        }
        do {
            let list = try await source.imageModels()
            taskRouting.imageModels = list
            return list
        } catch ImageGenerationError.notSupported {
            taskRouting.imageModels = []
            return []
        } catch {
            return taskRouting.imageModels ?? []
        }
    }

    /// The image model the user chose, as the `generate_image` tool needs it. While the engine's list is not known the
    /// saved model is used as it is and counts as billed to an API key, so Auto asks before using it.
    public var imageRoute: ImageRouteAnswer {
        let resolved = route(for: .imageGeneration)
        if let gone = resolved.unavailable { return .unavailable(name: gone.id) }
        guard let ref = resolved.model else { return .notSet }
        if let model = taskRouting.imageModels?.first(where: { $0.ref.isSameModel(as: ref) }) {
            return .route(ImageRoute(model: model.ref, name: model.name, providerName: model.providerName, billing: model.billing))
        }
        let provider = providers.first { $0.id == ref.providerID }?.name ?? ref.providerID
        return .route(ImageRoute(model: ref, name: ref.id, providerName: provider, billing: .apiKey))
    }

    /// Makes one picture on the engine. Never throws: the failure comes back as a value.
    public func generateImage(_ request: ImageGenerationRequest) async -> Result<GeneratedImageData, ImageGenerationError> {
        guard let source = engine as? any EngineImageGeneration else { return .failure(.notSupported) }
        do {
            return .success(try await source.generateImage(request))
        } catch let error as ImageGenerationError {
            return .failure(error)
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            return .failure(.other(error.localizedDescription))
        }
    }

    /// Books what a picture cost under the session that asked, so it shows in Usage and counts against the provider's
    /// daily cap.
    public func recordImageCost(_ record: ImageCostRecord) {
        usageTracker?.recordExtra(model: record.model, rootSessionID: record.rootSessionID,
                                  usage: Usage(inputTokens: record.inputTokens, outputTokens: record.outputTokens,
                                               costUSD: record.costUSD),
                                  billing: record.billing)
    }

    /// Why a helper run on `model` may not start now (its provider reached its daily spending cap), or nil.
    public func helperSpendingRefusal(_ model: ModelRef) -> String? {
        spendingCapRefusal(model: model)?.message
    }
}
