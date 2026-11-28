#if os(macOS)
import Foundation

/// The API keys the Mac app's dictation uses for cloud voice models (OpenAI, Groq, Google Gemini, OpenRouter, Deepgram,
/// ElevenLabs), one per service. Kept in `SecretVault` with the app's other secrets, so an update asks for the
/// keychain once, not once more per key.
public enum DictationSecrets {
    static let service = "Ensemble dictation OpenAI key"

    /// `provider` is the voice model's id ("openai", "groq", ...).
    public static func key(for provider: String) -> String? {
        guard let data = try? SecretVault.shared.read(service: service, account: provider),
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    public static func setKey(_ key: String?, for provider: String) throws {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try SecretVault.shared.delete(service: service, account: provider)
        } else {
            try SecretVault.shared.write(Data(trimmed.utf8), service: service, account: provider)
        }
    }

    public static func openAIKey() -> String? { key(for: "openai") }

    public static func setOpenAIKey(_ key: String?) throws { try setKey(key, for: "openai") }
}
#endif
