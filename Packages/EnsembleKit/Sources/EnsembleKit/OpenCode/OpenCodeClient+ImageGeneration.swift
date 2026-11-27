import Foundation

// Image generation through OpenCode 2.3 (`EngineImageGeneration`).
//
// - Image models are not in the default model list: `GET /api/model?types=image` lists them.
// - `POST /api/experimental/generate/image` (`Generate.ImageRequest`: `model`, `prompt`, `aspect?`, `resolution?`) makes
//   the picture with the server's base configuration and answers `{"data": {"images": [{"data": <base64>, "mime"}],
//   "cost"?, "tokens"?}}`. It is stateless: no session, nothing stored, and a folder's own `opencode.json` is not read.
//   `n` is never sent, so one call makes one picture.
// - The endpoint is experimental: answers are decoded leniently and 404 and 422 mean "this model cannot make images".
// - Checked against OpenCode 2.3.0 and the mock provider (`ImageGenerationLiveTests`): for an OpenAI-compatible image
//   provider OpenCode sends `POST <baseURL>/images/generations` with `{"model", "prompt", "response_format": "b64_json",
//   "size": "1360x768"}` (16:9 at 1K), and answers with `mime: "image/png"` and neither `cost` nor `tokens`. A chat
//   model gets "mock/mock-1 is a chat model, not a image model", an unknown one "Model not found: nobody/none".
extension OpenCodeClient: EngineImageGeneration {
    /// How long one picture may take before the call fails. Kept under the two minutes MCP clients commonly allow a
    /// tool call.
    public static let imageGenerationTimeout: Duration = .seconds(110)

    public func imageModels() async throws -> [ImageModel] {
        let location = Self.location(defaultDirectory)
        async let providerList: Wire.LocationEnvelope<[Wire.Lossy<Wire.Provider>]> = get("/api/provider", query: location)
        async let integrationList = integrations()
        let response: Wire.LocationEnvelope<[Wire.Lossy<ImageWire.Model>]> = try await get(
            "/api/model", query: location + [URLQueryItem(name: "types", value: "image")])
        let providers = ((try? await providerList.data) ?? []).compactMap(\.value)
        let names = Dictionary(providers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let integrationIDs = Dictionary(providers.map { ($0.id, $0.integrationID ?? $0.id) }, uniquingKeysWith: { a, _ in a })
        let integrations = Dictionary(((try? await integrationList) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return response.data.compactMap(\.value).compactMap { model in
            // The filter is repeated here in case a server ignores `types`.
            guard model.type == "image" || model.capabilities?.output?.contains("image") == true,
                  model.status != "deprecated" else { return nil }
            let integration = integrations[integrationIDs[model.providerID] ?? model.providerID]
            let billing = ModelBillingRules.billing(integrationID: integration?.id ?? model.providerID, integration: integration,
                                                    baseURL: model.settings?.baseURL,
                                                    apiKey: model.settings?.keyIsPublic == true ? "public" : nil, cost: model.cost)
            return ImageModel(ref: ModelRef(providerID: model.providerID, id: model.id), name: model.name,
                              providerName: names[model.providerID] ?? model.providerID,
                              acceptsImages: model.capabilities?.input?.contains("image") == true, billing: billing,
                              available: model.enabled ?? true)
        }
    }

    public func generateImage(_ request: ImageGenerationRequest) async throws -> GeneratedImageData {
        var body: [String: JSONValue] = [
            "model": ["providerID": .string(request.model.providerID), "id": .string(request.model.id)],
            "prompt": .string(request.prompt),
        ]
        if let aspect = request.aspect { body["aspect"] = .string(aspect) }
        if let resolution = request.resolution { body["resolution"] = .string(resolution) }
        let payload = JSONValue.object(body)
        let timeout = Self.imageGenerationTimeout
        do {
            return try await withThrowingTaskGroup(of: GeneratedImageData.self) { group in
                group.addTask {
                    let response: Wire.DataEnvelope<ImageWire.Result> = try await self.send(
                        "POST", "/api/experimental/generate/image", body: payload, patient: true)
                    guard let image = response.data.images.compactMap(\.value).first,
                          let data = Data(base64Encoded: image.data, options: [.ignoreUnknownCharacters]), !data.isEmpty else {
                        throw ImageGenerationError.noImage
                    }
                    return GeneratedImageData(data: data, mime: image.mime ?? "image/png", costUSD: response.data.cost,
                                              inputTokens: response.data.tokens?.input.map { Int($0) },
                                              outputTokens: response.data.tokens?.output.map { Int($0) })
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw ImageGenerationError.timedOut(seconds: Int(timeout.components.seconds))
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw ImageGenerationError.noImage }
                return first
            }
        } catch {
            throw Self.imageError(error)
        }
    }

    /// OpenCode's answer in Ensemble's words. 404 (provider or model not found) and 422 (`UnsupportedModelError`) mean
    /// the chosen model cannot be used; 502 and 503 are the provider's or the service's own failure.
    static func imageError(_ error: any Error) -> ImageGenerationError {
        if let known = error as? ImageGenerationError { return known }
        if error is CancellationError { return .cancelled }
        if let url = error as? URLError {
            switch url.code {
            case .cancelled: return .cancelled
            case .timedOut: return .timedOut(seconds: Int(imageGenerationTimeout.components.seconds))
            default: return .other(url.localizedDescription)
            }
        }
        guard case OpenCodeError.http(let status, _, let message)? = error as? OpenCodeError else {
            return .other(error.localizedDescription)
        }
        let detail = AgentToolText.clean(message, limit: 300)
        switch status {
        case 404, 422: return .cannotMakeImages(detail)
        case 502, 503: return .provider(detail.isEmpty ? "The provider did not answer." : detail)
        default: return .other(detail.isEmpty ? "OpenCode returned \(status)." : detail)
        }
    }
}

/// Wire shapes only image generation reads.
enum ImageWire {
    /// `Model.Info` for an image model. Of `settings` only the address and whether the key is the public one are kept:
    /// a real key in it is never stored.
    struct Model: Decodable {
        let id: String
        let providerID: String
        let name: String
        let type: String?
        let status: String?
        let enabled: Bool?
        let capabilities: Wire.ModelCapabilities?
        let cost: JSONValue?
        let settings: Settings?
    }

    struct Settings: Decodable {
        let baseURL: String?
        let keyIsPublic: Bool

        private enum CodingKeys: String, CodingKey { case baseURL, apiKey }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            baseURL = try? container.decodeIfPresent(String.self, forKey: .baseURL)
            keyIsPublic = (try? container.decodeIfPresent(String.self, forKey: .apiKey)) == "public"
        }
    }

    /// `Generate.ImageResult`.
    struct Result: Decodable {
        let images: [Wire.Lossy<Output>]
        let cost: Double?
        let tokens: Tokens?

        private enum CodingKeys: String, CodingKey { case images, cost, tokens }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            images = (try? container.decodeIfPresent([Wire.Lossy<Output>].self, forKey: .images)) ?? []
            cost = try? container.decodeIfPresent(Double.self, forKey: .cost)
            tokens = try? container.decodeIfPresent(Tokens.self, forKey: .tokens)
        }
    }

    struct Output: Decodable {
        let data: String
        let mime: String?
    }

    struct Tokens: Decodable {
        let input: Double?
        let output: Double?
    }
}
