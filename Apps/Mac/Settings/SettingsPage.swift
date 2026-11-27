import SwiftUI
import EnsembleKit

/// Settings as a page in the centre of the main window: a header row with Back and the title, the sections on the
/// left, and the chosen section on the right. The chosen section is kept under `CustomizationsFocus.tabKey`, so
/// `CustomizationsFocus.show(folder:)` opens it on Customizations.
struct SettingsPage: View {
    let store: SessionStore
    /// Pairing with the iPhone remote; nil hides the Remote section.
    var remote: RemoteControlController? = nil
    /// Back button and Esc: the caller returns to the previous screen.
    let onClose: () -> Void
    /// Room on the left of the header row (for the window's traffic lights when the sidebar is hidden).
    var leadingInset: CGFloat = 0
    /// Snapshots pass a Customizations model with sample data.
    var customizationsModel: CustomizationsModel?

    @AppStorage(CustomizationsFocus.tabKey) private var tab = SettingsSection.general.rawValue
    @Environment(\.theme) private var theme

    /// Room the window's own buttons take at the right end of the header row.
    static let headerTrailingInset: CGFloat = 230

    private var section: SettingsSection { SettingsSection(rawValue: tab) ?? .general }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                sectionList
                VLine(color: theme.separator.opacity(0.7))
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: theme.z(8)) {
            if leadingInset > 0 {
                Color.clear.frame(width: leadingInset, height: 1)
            }
            Button(action: onClose) {
                HStack(spacing: theme.z(4)) {
                    Image(systemName: "chevron.left")
                        .font(theme.font(size: 11, weight: .semibold))
                    Text("Back")
                        .font(theme.font(size: 12.5))
                }
                .foregroundStyle(theme.textSecondary)
                .padding(.horizontal, theme.z(8))
                .frame(height: theme.z(26))
            }
            .buttonStyle(RowButtonStyle(cornerRadius: theme.z(7)))
            .keyboardShortcut(.cancelAction)
            .help("Back (Esc)")
            Text("Settings")
                .font(theme.font(size: 13.5, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
            Spacer(minLength: Self.headerTrailingInset)
        }
        .padding(.leading, theme.z(10))
        .frame(height: 46)
        .background(theme.background)
        .overlay(alignment: .bottom) { HLine(color: theme.separator.opacity(0.7)) }
    }

    // MARK: Section list

    private var sectionList: some View {
        VStack(alignment: .leading, spacing: theme.z(2)) {
            ForEach(SettingsSection.allCases.filter { $0 != .remote || remote != nil }) { item in
                let selected = item == section
                Button { tab = item.rawValue } label: {
                    HStack(spacing: theme.z(9)) {
                        Image(systemName: item.symbol)
                            .font(theme.font(size: 13))
                            .foregroundStyle(selected ? theme.textPrimary : theme.textSecondary)
                            .frame(width: theme.z(18))
                        Text(item.title)
                            .font(theme.font(size: 13, weight: selected ? .medium : .regular))
                            .foregroundStyle(selected ? theme.textPrimary : theme.textSidebar)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, theme.z(8))
                    .frame(height: theme.z(30))
                }
                .buttonStyle(RowButtonStyle(selected: selected, cornerRadius: theme.z(7), accentBar: true))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.z(10))
        .padding(.top, theme.z(14))
        .frame(width: theme.z(190))
        .frame(maxHeight: .infinity)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch section {
        case .accounts:
            // Accounts and Customizations scroll their own lists.
            VStack(alignment: .leading, spacing: 0) {
                title
                AccountsSettingsView(store: store)
                    .padding(.horizontal, theme.z(SettingsPage.contentInset - 20))
            }
            .frame(maxWidth: theme.z(SettingsPage.maxContentWidth + 2 * SettingsPage.contentInset), alignment: .leading)
        case .customizations:
            VStack(alignment: .leading, spacing: 0) {
                title
                Group {
                    if let customizationsModel {
                        CustomizationsSettingsTab(model: customizationsModel)
                    } else {
                        CustomizationsSettingsTab(store: store)
                    }
                }
                .padding(.horizontal, theme.z(SettingsPage.contentInset - 16))
            }
        case .remote:
            AdaptiveScroll(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    title
                    if let remote {
                        RemoteControlSettingsView(controller: remote)
                            .settingsControls()
                            .padding(.horizontal, theme.z(SettingsPage.contentInset))
                            .padding(.bottom, theme.z(32))
                    } else {
                        // The app makes Remote Control a moment after launch; until then the page says so.
                        Form {
                            Section {
                                Text("Remote Control is still starting. This page fills in a moment after Ensemble opens.")
                                    .foregroundStyle(theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .settingsControls()
                        .zoomedForm()
                        .padding(.horizontal, theme.z(SettingsPage.contentInset))
                        .padding(.bottom, theme.z(32))
                    }
                }
                .frame(maxWidth: theme.z(SettingsPage.maxContentWidth + 2 * SettingsPage.contentInset), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        default:
            AdaptiveScroll(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    title
                    form
                        .padding(.horizontal, theme.z(SettingsPage.contentInset))
                        .padding(.bottom, theme.z(32))
                }
                .frame(maxWidth: theme.z(SettingsPage.maxContentWidth + 2 * SettingsPage.contentInset), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    static let contentInset: CGFloat = 32
    static let maxContentWidth: CGFloat = 680

    private var title: some View { SettingsSectionTitle(section: section) }

    @ViewBuilder private var form: some View {
        Group {
            switch section {
            case .general: GeneralSettingsView(store: store)
            case .alerts: AttentionSettingsTab()
            case .models: ModelsSettingsView(store: store)
            case .engine: EngineSettingsView(store: store)
            case .power: PowerSettingsTab()
            case .github: GitHubSettingsTab()
            case .accounts, .customizations, .remote: EmptyView()
            }
        }
        .settingsControls()
        // Alerts, Power and GitHub open with a section named like the page.
        .environment(\.settingsHidesFirstHeader, [.alerts, .power, .github].contains(section))
        .foregroundStyle(theme.textPrimary)
    }
}

/// A section's title at the top of the Settings page's content column.
struct SettingsSectionTitle: View {
    let section: SettingsSection
    @Environment(\.theme) private var theme

    var body: some View {
        Text(section.title)
            .font(theme.font(size: 20, weight: .semibold))
            .foregroundStyle(theme.textPrimary)
            .padding(.horizontal, theme.z(SettingsPage.contentInset))
            .padding(.top, theme.z(26))
            .padding(.bottom, theme.z(section == .accounts || section == .customizations ? 2 : 18))
    }
}

/// The sections of the Settings page, stored by raw value under `CustomizationsFocus.tabKey`.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case accounts
    case alerts
    case models
    case engine
    case power
    case remote
    case github
    case customizations

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .accounts: "Accounts"
        case .alerts: "Alerts"
        case .models: "Models"
        case .engine: "Engine"
        case .power: "Power"
        case .remote: "Remote"
        case .github: "GitHub"
        case .customizations: "Customizations"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .accounts: "person.crop.circle"
        case .alerts: "bell.badge"
        case .models: "cpu"
        case .engine: "server.rack"
        case .power: "cup.and.saucer"
        case .remote: "iphone"
        case .github: "arrow.triangle.pull"
        case .customizations: "puzzlepiece.extension"
        }
    }
}
