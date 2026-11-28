import SwiftUI
import AppKit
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
    /// The memory Local models compares model sizes with. Nil is this Mac's; snapshots pass a fixed amount.
    var localModelsMemory: UInt64?
    /// What Local models' form that adds a server starts with, as address and name. Snapshots fill it in.
    var localModelsAddForm: (address: String, name: String) = ("", "")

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
                    // Escape in a field of a section, when the field gets it before Back does: leave the field.
                    .onExitCommand { _ = SettingsEscape.leaveField(after: NSApp.currentEvent, in: NSApp.keyWindow) }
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
            SettingsBackButton(onClose: onClose)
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
        case .localModels:
            // Check again sits on the title's line, as a page action.
            AdaptiveScroll(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: theme.z(12)) {
                        title
                        Spacer(minLength: 0)
                        if let center = store.localModels {
                            LocalModelsCheckButton(center: center)
                                // The title has 26 points above and 18 below: this centres the button on its text.
                                .padding(.top, theme.z(8))
                                .padding(.trailing, theme.z(SettingsPage.contentInset))
                        }
                    }
                    LocalModelsSettingsView(store: store, physicalMemory: localModelsMemory ?? ProcessInfo.processInfo.physicalMemory,
                                            addAddress: localModelsAddForm.address, addName: localModelsAddForm.name)
                        .settingsControls()
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, theme.z(SettingsPage.contentInset))
                        .padding(.bottom, theme.z(32))
                }
                .frame(maxWidth: theme.z(SettingsPage.maxContentWidth + 2 * SettingsPage.contentInset), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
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
            case .accounts, .customizations, .remote, .localModels: EmptyView()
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
    case localModels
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
        case .localModels: "Local models"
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
        case .localModels: "laptopcomputer"
        case .engine: "server.rack"
        case .power: "cup.and.saucer"
        case .remote: "iphone"
        case .github: "arrow.triangle.pull"
        case .customizations: "puzzlepiece.extension"
        }
    }
}

/// Settings' Back button. It owns Escape for the page (`.cancelAction`), but Escape typed while a text field has the
/// keyboard only takes the keyboard out of the field: what was typed stays, and Settings stays open. The next Escape
/// goes back. A click always goes back.
struct SettingsBackButton: View {
    let onClose: () -> Void
    @Environment(\.theme) private var theme
    @State private var pressed = PressMark()

    var body: some View {
        Button {
            if SettingsEscape.leaveField(after: NSApp.currentEvent, in: NSApp.keyWindow) { return }
            pressed.date = Date()
            onClose()
        } label: {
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
        // In full screen macOS slides its title strip over the top of the window when the pointer comes near, and
        // that strip takes the click meant for Back. The catcher sees a click on Back's spot anyway.
        .background(ClickCatcher(onClick: {
            // The button had the click itself: Back has already run.
            if let date = pressed.date, Date().timeIntervalSince(date) < 0.5 { return }
            onClose()
        }))
    }
}

/// When Back last ran from the button itself.
@MainActor
private final class PressMark {
    var date: Date?
}

/// Watches the app's mouse clicks and calls `onClick` for a click that starts and ends on this view's spot on
/// screen, whichever window or view macOS gave the click to. A second call after the button's own is harmless for
/// Back (closing Settings twice does nothing).
private struct ClickCatcher: NSViewRepresentable {
    let onClick: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onClick = onClick
    }

    static func dismantleNSView(_ view: CatcherView, coordinator: ()) {
        view.stop()
    }

    final class CatcherView: NSView {
        var onClick: (() -> Void)?
        private var monitor: Any?
        private var downInside = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stop() } else { start() }
        }

        private var screenRect: NSRect? {
            guard let window, !isHiddenOrHasHiddenAncestor else { return nil }
            return window.convertToScreen(convert(bounds, to: nil))
        }

        private func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) {
            guard let rect = screenRect else { return }
            let inside = rect.contains(NSEvent.mouseLocation)
            if event.type == .leftMouseDown {
                downInside = inside
            } else if downInside, inside {
                downInside = false
                // Later in this turn of the run loop, after the button's own action if it got the click.
                DispatchQueue.main.async { [weak self] in self?.onClick?() }
            } else {
                downInside = false
            }
        }
    }
}

/// Escape on the Settings page while a text field has the keyboard.
@MainActor
enum SettingsEscape {
    /// When `event` is a press of Escape and a text field in its window (else `window`) has the keyboard, the field
    /// gives the keyboard up and this returns true. Otherwise it changes nothing and returns false: Escape with no field
    /// in use, and any click, go back.
    static func leaveField(after event: NSEvent?, in window: NSWindow?) -> Bool {
        guard let event, event.type == .keyDown, event.keyCode == 53,
              let window = event.window ?? window,
              let editor = window.firstResponder as? NSTextView, editor.isEditable else { return false }
        window.makeFirstResponder(nil)
        return true
    }
}
