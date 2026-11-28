import SwiftUI
import EnsembleKit

/// Settings > General > Safety check for Auto: the switch, the model, Accept edits, and what it does and does not
/// protect against. Saved in `UserDefaults` (`SafetyCheckSettings.Key`) and applied to the store at once; a new store
/// reads them at start.
struct SafetyCheckSettingsSection: View {
    let store: SessionStore
    /// Snapshots pass their own defaults and a model list instead of asking the engine.
    var loadsModels = true
    @AppStorage private var enabledSetting: String
    @AppStorage private var modelSetting: String
    @AppStorage private var checkAcceptEdits: Bool
    @Environment(\.theme) private var theme

    init(store: SessionStore, defaults: UserDefaults = .standard, loadsModels: Bool = true) {
        self.store = store
        self.loadsModels = loadsModels
        _enabledSetting = AppStorage(wrappedValue: "", SafetyCheckSettings.Key.enabled, store: defaults)
        _modelSetting = AppStorage(wrappedValue: "", SafetyCheckSettings.Key.model, store: defaults)
        _checkAcceptEdits = AppStorage(wrappedValue: false, SafetyCheckSettings.Key.checkAcceptEdits, store: defaults)
    }

    var body: some View {
        let check = store.safetyCheck
        Section {
            // A chosen model that is not cheap keeps the check off until the switch is turned on, so the switch shows off.
            Toggle("Let a model approve routine commands", isOn: Binding(
                get: { check.isOn && !check.chosenModelNeedsSwitch },
                set: { enabledSetting = $0 ? "on" : "off" }
            ))
            SettingsPicker("Model", selection: $modelSetting, options: modelOptions(check.models), menuWidth: 380)
                .disabled(!check.isOn)
            if check.chosenModelNeedsSwitch {
                Text("This model costs more than $1 per million input tokens or $5 per million output tokens, so the check stays off until you turn the switch on.")
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Also check commands in Accept edits", isOn: $checkAcceptEdits)
                .disabled(!check.isOn)
        } header: {
            Text("Safety check for Auto")
        } footer: {
            VStack(alignment: .leading, spacing: theme.z(6)) {
                Text("OpenCode agents in Auto ask before any command outside a short read-only list. With this on, a model reads each such command with your latest message and may approve it only if it is a build, a test, a linter or a read-only command such as ls or grep. Everything else asks as before, and so does every command when the model is unsure, answers in any other way, fails or takes longer than 5 seconds. A model on this Mac gets 30 seconds, because it may have to load first. Approved tool cards show Checked, and each session lists the decisions in its side panel.")
                Text(dataLine)
                Text("Read-only git (status, log, diff, show, branch lists) runs on its own. Always asks, whatever the model says: git that changes things, network access, files outside the project, hidden and protected files, commands such as rm -r, sudo, installs and publishing packages, and shell syntax the check cannot read, such as wildcards or $(...).")
                Text("Gemini agents in Auto ask Ensemble before every edit and command. Edits inside the project, except hidden and protected files, and the same read-only commands run on their own, and a request to run outside Antigravity's sandbox always asks. Other commands go to the model chosen above. With Same provider as each session they ask, because Gemini's provider is not one this check can use.")
                Text("Not a sandbox: an approved command runs with your permissions, and project scripts it starts, such as npm test or make, can do anything. Claude agents use their own auto mode.")
            }
            .font(theme.font(size: 11.5))
            .foregroundStyle(theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .task {
            apply()
            if loadsModels { await store.loadSafetyCheckModels() }
        }
        .onChange(of: enabledSetting) { apply() }
        .onChange(of: modelSetting) { apply() }
        .onChange(of: checkAcceptEdits) { apply() }
    }

    /// "Same provider as each session", each model the check can use, and the saved model when it is no longer offered.
    private func modelOptions(_ models: [SafetyCheckModel]) -> [SettingsOption<String>] {
        var options = [SettingsOption(value: "", title: "Same provider as each session")]
        options += models.map { SettingsOption(value: $0.ref.description, title: Self.label($0)) }
        if !modelSetting.isEmpty, !models.contains(where: { $0.ref.description == modelSetting }) {
            options.append(SettingsOption(value: modelSetting, title: "\(modelSetting) (not available, each session's provider is used)"))
        }
        return options
    }

    /// Copies the saved choices into the store.
    private func apply() {
        var settings = store.safetyCheck.settings
        settings.enabled = enabledSetting == "on" ? true : (enabledSetting == "off" ? false : nil)
        settings.model = ModelRef(string: modelSetting)
        settings.checkAcceptEdits = checkAcceptEdits
        store.safetyCheck.settings = settings
    }

    /// Where the check's data goes, for the model chosen now.
    private var dataLine: String {
        let chosen = store.safetyCheck.models.first { $0.ref.description == modelSetting }
        if let chosen {
            let provider = chosen.providerName ?? chosen.ref.providerID
            return "Where the data goes: the command, the project folder and your latest message go to \(provider) for every session, whichever provider the session uses."
        }
        return "Where the data goes: the command, the project folder and your latest message go only to the provider the session already uses, to a small model it offers or else the session's own model. Choosing a model above sends them to that model's provider instead."
    }

    /// "Mini, OpenAI, $0.25 / $2 per million tokens", "Big Pickle, OpenCode, free" or "qwen2.5-coder:7b, Ollama, on this
    /// Mac" (`SafetyCheckModel.priceLabel`).
    static func label(_ model: SafetyCheckModel) -> String {
        var parts = [model.name]
        if let provider = model.providerName, !provider.isEmpty { parts.append(provider) }
        parts.append(model.priceLabel)
        return parts.joined(separator: ", ")
    }
}

extension SafetyCheckState {
    /// True when the switch was never chosen and the model chosen in Settings is not cheap (`SafetyCheckModel.isCheap`):
    /// `readiness` then leaves every session unchecked until the switch is turned on.
    var chosenModelNeedsSwitch: Bool {
        guard settings.enabled == nil, let chosen = settings.model,
              let model = models.first(where: { $0.ref.isSameModel(as: chosen) }) else { return false }
        return !model.isCheap
    }
}
