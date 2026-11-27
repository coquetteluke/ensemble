import Foundation

// Gemini pictures on the Google AI plan. Gemini on the plan runs through Antigravity (`agy`, an ACP agent) with no API
// key, so OpenCode cannot reach Gemini's image models for it, and the only way would be an Antigravity session asked
// to use its own `generate_image` tool. The one recorded turn that was asked for a picture
// (`Tests/EnsembleKitTests/Fixtures/acp/agy-image-subagent.jsonl`, agy 1.5.10; notes in
// `docs/reference/antigravity-engine-notes.md`) showed it cannot work for Ensemble's image tool: the main agent hands
// the picture to a background `image-generator` subagent and ends its turn before the picture exists, the subagent
// saves into agy's own folder under a name it picks, and closing the session stops it. So Ensemble offers no image
// route through Antigravity, and the image row in Settings says why instead of leaving Gemini out silently.

public enum GeminiPictures {
    /// Antigravity is installed and signed in: its Gemini models are listed and can run.
    public static func planIsReady(chatModels: [ModelInfo]) -> Bool {
        chatModels.contains { $0.ref.providerID == ACPAgentRegistry.antigravity.id && $0.available }
    }

    /// Why Gemini on the Google AI plan is not among the image models.
    public static let planCannotMakePictures = "Gemini on your Google AI plan, through Antigravity, cannot make "
        + "pictures here: Antigravity hands each picture to a background helper that finishes after its reply and keeps "
        + "the file in its own folder."

    /// How to get Gemini's image models.
    public static let addKey = "For Gemini's image models, add a Google AI Studio key under Accounts."

    /// The image row's note in Settings: how to get image models when none can run, and Gemini's in particular while
    /// no Google image model can run, with the reason the plan's Gemini is not offered when Antigravity is signed in.
    /// Nil while the image models are not known yet, and when a Google image model can run.
    public static func imageRowNote(imageModels: [ImageModel]?, chatModels: [ModelInfo]) -> String? {
        guard let imageModels else { return nil }
        let usable = imageModels.filter(\.available)
        let hasGemini = usable.contains { $0.ref.providerID.hasPrefix("google") }
        var parts: [String] = []
        if usable.isEmpty {
            parts.append("No model that makes pictures is set up. Image models appear here once a provider that has "
                + "them is added under Accounts.")
        }
        if !hasGemini {
            if planIsReady(chatModels: chatModels) { parts.append(planCannotMakePictures) }
            parts.append(addKey)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
