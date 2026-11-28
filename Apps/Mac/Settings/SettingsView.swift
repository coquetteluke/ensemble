import AppKit
import SwiftUI
import EnsembleKit

/// The Settings page in a window of its own. The main window shows `SettingsPage` in its centre instead; this stays
/// for anything that still opens Settings as a window. Back and Esc close the window.
struct SettingsView: View {
    let store: SessionStore
    var remote: RemoteControlController? = nil
    @AppStorage(Zoom.storageKey) private var zoom = 1.0

    var body: some View {
        SettingsPage(store: store, remote: remote, onClose: { NSApp.keyWindow?.performClose(nil) })
            .frame(minWidth: 760, minHeight: 520)
            .ensembleTheme()
            .environment(\.zoom, CGFloat(Zoom.clamped(zoom)))
    }
}

/// Default model for new sessions, folder defaults, task routing and the list of models.
struct ModelsSettingsView: View {
    let store: SessionStore
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @AppStorage("defaultModel") private var defaultModel = ""
    @State private var modelBilling: [String: ModelBilling]?

    var body: some View {
        let folders = ModelCatalog.folders(store.models, billing: modelBilling)
        let selectedRef = ModelRef(string: defaultModel)
        let selection = Binding<String>(
            get: {
                guard !defaultModel.isEmpty else { return "" }
                return ModelCatalog.resolvedRef(for: selectedRef, in: folders)?.description ?? defaultModel
            },
            set: { defaultModel = $0 }
        )
        Form {
            Section {
                SettingsPicker("Default model", selection: selection, options: modelOptions(folders, selected: selectedRef), menuWidth: 340)
            } footer: {
                Text("Used for new sessions. Models without an account are disabled until you add one under Accounts.")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
            }
            FolderDefaultsSection(store: store)
            TaskRoutingSettingsSection(store: store, billing: modelBilling, loadsModels: !isSnapshot)
            ModelListSection(store: store, folders: folders, selected: selectedRef)
        }
        .settingsControls()
        .zoomedForm()
        .task(id: store.models.count) {
            guard let billing = store.engine as? any EngineModelBilling else { return }
            modelBilling = try? await billing.modelBilling()
        }
        .onChange(of: defaultModel) {
            store.defaultModel = ModelRef(string: defaultModel)
        }
    }

    /// First available, then each model once (by maker, the route the composer would use), unusable ones disabled.
    private func modelOptions(_ folders: [ModelFolder], selected: ModelRef?) -> [SettingsOption<String>] {
        var options = [SettingsOption(value: "", title: "First available")]
        for folder in folders {
            for choice in folder.all {
                guard let route = ModelCatalog.pickerRoute(for: choice, selected: selected) else { continue }
                options.append(SettingsOption(value: route.ref.description, title: choice.name,
                                              detail: choice.available ? route.providerName : "\(route.providerName), no account",
                                              disabled: !choice.available))
            }
        }
        return options
    }
}

/// Settings > Models > Models: every model the engine lists, once per maker's route, with whether it can run now in
/// words as well as colour. Before the engine answered it says so; with no models it says where they come from.
struct ModelListSection: View {
    let store: SessionStore
    let folders: [ModelFolder]
    let selected: ModelRef?
    @Environment(\.theme) private var theme

    var body: some View {
        let choices = folders.flatMap(\.all).compactMap { choice in
            ModelCatalog.pickerRoute(for: choice, selected: selected).map { (choice: choice, route: $0) }
        }
        Section {
            if choices.isEmpty {
                if store.isLoaded {
                    Text("No models yet. Add an account under Accounts, or start a model server on this Mac.")
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: theme.z(8)) {
                        Spinner(size: 10)
                        Text("Loading models")
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            }
            ForEach(choices, id: \.choice.id) { entry in
                HStack(spacing: theme.z(8)) {
                    Text(entry.choice.name)
                        .foregroundStyle(entry.choice.available ? theme.textPrimary : theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: theme.z(8))
                    Text(entry.route.ref.description)
                        .font(theme.font(size: 11.5, design: .monospaced))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: theme.z(5)) {
                        StatusDot(entry.choice.available ? theme.success : theme.textTertiary.opacity(0.5))
                        Text(entry.choice.available ? "Ready" : "Not set up")
                            .font(theme.font(size: 11.5))
                            .foregroundStyle(entry.choice.available ? theme.textSecondary : theme.textTertiary)
                    }
                    .frame(width: theme.z(84), alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Models")
        } footer: {
            Text("Every model the engine lists. Not set up means its provider has no key or sign-in yet (add one under Accounts), or its server on this Mac is not running.")
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Folders whose own agent settings, hooks and MCP servers may load (see `WorkspaceTrust`).
struct TrustedFoldersSection: View {
    private let trust = WorkspaceTrust.shared
    @Environment(\.theme) private var theme
    @State private var error: String?

    var body: some View {
        Section {
            ForEach(trust.folders + trust.onlyThisFolder, id: \.self) { folder in
                HStack(spacing: theme.z(8)) {
                    Image(systemName: "folder")
                        .font(theme.font(size: 12))
                        .foregroundStyle(theme.textSecondary)
                    Text(Self.display(folder))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder)
                    if trust.onlyThisFolder.contains(folder) {
                        Text("Only this folder")
                            .font(theme.font(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                    }
                    Spacer(minLength: 0)
                    Button("Remove") { run { try trust.revoke(folder) } }
                }
            }
            Button("Add Folder\u{2026}", action: addFolder)
            if let error {
                Text(error)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.danger)
            }
        } header: {
            Text("Trusted folders")
        } footer: {
            Text("Agents load a trusted folder's own settings, hooks and MCP servers. Elsewhere they run with your settings only, and Gemini does not start. Trusting a folder trusts the folders inside it, except your home folder, which is trusted on its own.")
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Trust"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // The home folder is trusted on its own: trusting what is inside it would trust every project.
        let isHome = WorkspaceTrust.resolvedPath(url.path) == trust.homeFolder
        run { try trust.trust(url.path, includingSubfolders: !isHome) }
    }

    private func run(_ change: () throws -> Void) {
        do {
            try change()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The path with the home folder shown as ~.
    static func display(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

/// Appearance, palette, default permission mode, the safety check, trusted folders and worktrees.
struct GeneralSettingsView: View {
    let store: SessionStore
    @AppStorage("appearance") private var appearance = AppearanceSetting.dark.rawValue
    @AppStorage(ThemePreset.storageKey) private var themePresetRaw = ThemePreset.gray.rawValue
    @AppStorage("defaultPermissionMode") private var defaultMode = PermissionMode.auto.rawValue
    @Environment(\.theme) private var theme

    private var selectedPreset: ThemePreset { ThemePreset(rawValue: themePresetRaw) ?? .gray }

    var body: some View {
        Form {
            Section("Look") {
                SettingsPicker("Appearance", selection: $appearance, options: AppearanceSetting.allCases.map {
                    SettingsOption(value: $0.rawValue, title: $0.label, symbol: Self.symbol(for: $0))
                }, menuWidth: 220)
                VStack(alignment: .leading, spacing: theme.z(10)) {
                    Text("Palette")
                    HStack(spacing: theme.z(8)) {
                        ForEach(ThemePreset.allCases) { preset in
                            ThemeSwatchCard(preset: preset, selected: selectedPreset == preset) {
                                themePresetRaw = preset.rawValue
                            }
                        }
                    }
                }
                .padding(.vertical, theme.z(4))
            }
            Section("New sessions") {
                SettingsPicker("Permission mode", selection: $defaultMode, options: PermissionMode.allCases.map { mode in
                    SettingsOption(value: mode.rawValue, title: mode.label, detail: mode.summary, symbol: mode.symbolName,
                                   tint: mode.isDangerous ? theme.danger : nil)
                })
            }
            DictationSettingsSection()
            FontSettingsSection()
            SafetyCheckSettingsSection(store: store)
            TrustedFoldersSection()
            WorktreesSettingsSection(store: store)
        }
        .settingsControls()
        .zoomedForm()
        .onChange(of: defaultMode) {
            store.defaultPermissionMode = PermissionMode(rawValue: defaultMode) ?? .auto
        }
    }

    private static func symbol(for setting: AppearanceSetting) -> String {
        switch setting {
        case .dark: "moon"
        case .light: "sun.max"
        case .system: "circle.lefthalf.filled"
        }
    }
}

/// Clickable palette swatch card in General Settings.
private struct ThemeSwatchCard: View {
    let preset: ThemePreset
    let selected: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: theme.z(6)) {
                HStack(spacing: theme.z(4)) {
                    Circle().fill(Color(hex: preset.darkAccentHex)).frame(width: theme.z(9), height: theme.z(9))
                    Circle().fill(Color(hex: preset.darkSecondaryHex)).frame(width: theme.z(7), height: theme.z(7))
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(theme.font(size: 11))
                            .foregroundStyle(Color(hex: preset.darkAccentHex))
                    }
                }
                Text(preset.label)
                    .font(theme.font(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(Color(hex: 0xF1F4FB))
                    .lineLimit(1)
            }
            .padding(.horizontal, theme.z(10))
            .padding(.vertical, theme.z(8))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: theme.z(9), style: .continuous)
                    .fill(Color(hex: preset.darkSurfaceHex))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.z(9), style: .continuous)
                    .strokeBorder(selected ? Color(hex: preset.darkAccentHex) : (hovering ? theme.border : Color.white.opacity(0.1)),
                                  lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(preset.summary)
    }
}

/// The engine Ensemble runs on: whether the OpenCode service answers, its version and its address. Installing and
/// updating happen on the launch screens (`EngineSetupView`, `EngineStatusView`), not here.
struct EngineSettingsView: View {
    let store: SessionStore
    @Environment(\.theme) private var theme

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    HStack(spacing: theme.z(6)) {
                        StatusDot(store.isPreview ? theme.warning : (store.engineVersion == nil ? theme.danger : theme.success))
                        Text(store.isPreview ? "Preview data (no engine connected)" : (store.engineVersion == nil ? "Not reachable" : "Running"))
                    }
                }
                LabeledContent("Version", value: store.engineVersion ?? "Unknown")
                LabeledContent("URL", value: store.engineURL?.absoluteString ?? "Unknown")
                LabeledContent("Minimum version", value: EnsembleKit.minimumEngineVersion)
            } footer: {
                Text("Ensemble runs on the OpenCode service. It installs OpenCode in ~/.opencode/bin itself and offers to update it when it opens if the version is too old.")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
            }
        }
        .settingsControls()
        .zoomedForm()
    }
}

extension View {
    /// Native form controls follow the window zoom through the font and control size.
    func zoomedForm() -> some View { modifier(ZoomedForm()) }
}

private struct ZoomedForm: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .font(theme.font(size: 13))
            .controlSize(controlSize)
    }

    private var controlSize: ControlSize {
        switch theme.scale {
        case ..<0.9: .small
        case ..<1.2: .regular
        case ..<1.6: .large
        default: .extraLarge
        }
    }
}
