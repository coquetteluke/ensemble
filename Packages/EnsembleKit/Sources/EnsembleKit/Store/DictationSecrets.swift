#if os(macOS)
import Foundation

/// The OpenAI API key the Mac app's dictation uses when "OpenAI" is the voice model. Kept in `SecretVault` with the
/// app's other secrets, so an update asks for the keychain once, not once more for this.
public enum DictationSecrets {
    static let service = "Ensemble dictation OpenAI key"
    private static let account = "openai"

    public static func openAIKey() -> String? {
        guard let data = try? SecretVault.shared.read(service: service, account: account),
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    public static func setOpenAIKey(_ key: String?) throws {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try SecretVault.shared.delete(service: service, account: account)
        } else {
            try SecretVault.shared.write(Data(trimmed.utf8), service: service, account: account)
        }
    }
}
#endif
