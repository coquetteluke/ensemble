import CoreGraphics
import Foundation
import ImageIO

// Sample image models and a drawn picture, so previews and snapshots show the routing row and the image card with data.
// Nothing leaves the Mac.
extension PreviewEngine: EngineImageGeneration {
    /// One free model, one on this Mac and two billed to API keys, one of which has no key yet.
    public static let sampleImageModels: [ImageModel] = [
        ImageModel(ref: ModelRef(providerID: "google", id: "gemini-3-pro-image"), name: "Gemini 3 Pro Image", providerName: "Google",
                   acceptsImages: true, billing: .apiKey),
        ImageModel(ref: ModelRef(providerID: "opencode", id: "grok-imagine-image-2.0"), name: "Grok Imagine Image 2.0",
                   providerName: "OpenCode Zen", acceptsImages: true, billing: .free),
        ImageModel(ref: ModelRef(providerID: "local-images", id: "flux-schnell"), name: "FLUX schnell", providerName: "Local images",
                   billing: .local),
        ImageModel(ref: ModelRef(providerID: "openai", id: "gpt-image-2"), name: "GPT Image 2", providerName: "OpenAI", billing: .apiKey,
                   available: false),
    ]

    public func imageModels() async throws -> [ImageModel] { Self.sampleImageModels }

    public func generateImage(_ request: ImageGenerationRequest) async throws -> GeneratedImageData {
        guard let model = Self.sampleImageModels.first(where: { $0.ref.isSameModel(as: request.model) }), model.available else {
            throw ImageGenerationError.cannotMakeImages("\(request.model) is not an image model.")
        }
        guard let data = Self.samplePicture(aspect: request.aspect) else { throw ImageGenerationError.noImage }
        return GeneratedImageData(data: data, mime: "image/png", costUSD: model.billing == .apiKey ? 0.04 : 0)
    }

    /// A small PNG with a soft diagonal gradient, in the asked shape.
    public static func samplePicture(aspect: String? = nil, longSide: Int = 256) -> Data? {
        var ratio = 1.0
        if let parts = aspect?.split(separator: ":"), parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0 {
            ratio = w / h
        }
        let width = ratio >= 1 ? longSide : max(1, Int(Double(longSide) * ratio))
        let height = ratio >= 1 ? max(1, Int(Double(longSide) / ratio)) : longSide
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.55, green: 0.49, blue: 0.96, alpha: 1),
                                                                     CGColor(red: 0.98, green: 0.72, blue: 0.52, alpha: 1)] as CFArray,
                                        locations: [0, 1]) else { return nil }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
