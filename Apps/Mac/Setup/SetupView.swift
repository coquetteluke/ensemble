import SwiftUI
import AppKit
import AVFoundation
import UserNotifications
import EnsembleKit

/// The setup screen on first launch, over the main window: welcome, look, accounts, a first folder, dictation and
/// notifications, then a new session in that folder. Every step after the welcome can be skipped; Help > Run Setup
/// Again shows it again.
struct SetupView: View {
    let store: SessionStore
    let window: WindowState
    let onFinish: () -> Void

    /// `initialStep` is for snapshots.
    init(store: SessionStore, window: WindowState, onFinish: @escaping () -> Void, initialStep: Step = .welcome) {
        self.store = store
        self.window = window
        self.onFinish = onFinish
        _step = State(initialValue: initialStep)
    }

    enum Step: Int, CaseIterable {
        case welcome, look, accounts, folder, extras, done

        var title: String {
            switch self {
            case .welcome: "Welcome"
            case .look: "Look"
            case .accounts: "Models"
            case .folder: "Folder"
            case .extras: "Voice and alerts"
            case .done: "Ready"
            }
        }
    }

    static let completedKey = "setupCompleted"

    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @AppStorage("appearance") private var appearance = AppearanceSetting.dark.rawValue
    @State private var step: Step
    @State private var forward = true
    @State private var folder = ""
    @State private var voice: VoiceState = .off
    /// The System Settings pane that fixes a refused microphone.
    @State private var voiceSettingsURL: URL?
    @State private var notifications: NotificationState = .off
    @AppStorage(DictationModelChoice.storageKey) private var voiceModelRaw = DictationModelChoice.apple.rawValue
    @State private var voiceSetup = DictationSetup()
    @State private var appeared = false

    enum VoiceState: Equatable {
        case off
        case working(String)
        case ready
        case failed(String)
    }

    enum NotificationState: Equatable { case off, on, denied }

    var body: some View {
        ZStack {
            backdrop
            VStack(spacing: 0) {
                progress
                    .padding(.top, theme.z(28))
                ZStack {
                    page(step)
                        .id(step)
                        .transition(.asymmetric(
                            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                footer
                    .padding(.horizontal, theme.z(28))
                    .padding(.bottom, theme.z(24))
            }
            .frame(maxWidth: theme.z(720), maxHeight: theme.z(620))
            .background(RoundedRectangle(cornerRadius: theme.z(20), style: .continuous).fill(theme.background))
            .overlay(RoundedRectangle(cornerRadius: theme.z(20), style: .continuous).strokeBorder(theme.border))
            .shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.15), radius: theme.z(40), y: theme.z(12))
            .padding(theme.z(40))
            .scaleEffect(appeared || isSnapshot ? 1 : 0.96)
            .opacity(appeared || isSnapshot ? 1 : 0)
        }
        .onAppear {
            folder = window.newSessionDirectory ?? store.projects.first?.directory ?? ""
            withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { appeared = true }
            Task { await refreshPermissionStates() }
        }
        .background { keyShortcuts }
    }

    // MARK: Frame

    private var backdrop: some View {
        ZStack {
            theme.canvas
            RadialGradient(colors: [theme.accent.opacity(theme.isDark ? 0.22 : 0.14), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 700)
            RadialGradient(colors: [theme.accentSecondary.opacity(theme.isDark ? 0.16 : 0.10), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 650)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
    }

    private var progress: some View {
        HStack(spacing: theme.z(6)) {
            ForEach(Step.allCases, id: \.self) { item in
                Capsule()
                    .fill(item.rawValue <= step.rawValue ? theme.accent : theme.raisedFill)
                    .frame(width: item == step ? theme.z(26) : theme.z(8), height: theme.z(6))
                    .accessibilityHidden(true)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: step)
        .accessibilityElement()
        .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count): \(step.title)")
    }

    private var footer: some View {
        HStack(spacing: theme.z(10)) {
            if step != .welcome && step != .done {
                Button("Back") { go(-1) }
                    .buttonStyle(SecondaryButtonStyle())
            }
            Spacer()
            if step == .welcome {
                Button("Skip setup") { onFinish() }
                    .buttonStyle(.plain)
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.trailing, theme.z(6))
            } else if step != .done, step != .look {
                Button("Skip") { go(1) }
                    .buttonStyle(.plain)
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.trailing, theme.z(6))
            }
            Button(primaryTitle) { primaryAction() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(step == .folder && folder.isEmpty)
        }
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: "Get started"
        case .done: folder.isEmpty ? "Open Ensemble" : "Start a session"
        default: "Continue"
        }
    }

    private func primaryAction() {
        if step == .done { finish() } else { go(1) }
    }

    private func go(_ delta: Int) {
        guard let next = Step(rawValue: step.rawValue + delta) else { return }
        forward = delta > 0
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { step = next }
    }

    private func finish() {
        onFinish()
        if !folder.isEmpty { window.beginNewSession(in: folder) }
    }

    /// Return continues, Esc goes back.
    private var keyShortcuts: some View {
        ZStack {
            Button("Continue") { if !(step == .folder && folder.isEmpty) { primaryAction() } }
                .keyboardShortcut(.defaultAction)
            Button("Back") { if step != .welcome { go(-1) } }
                .keyboardShortcut(.cancelAction)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    // MARK: Pages

    @ViewBuilder private func page(_ step: Step) -> some View {
        switch step {
        case .welcome: welcomePage
        case .look: lookPage
        case .accounts: accountsPage
        case .folder: folderPage
        case .extras: extrasPage
        case .done: donePage
        }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            Text(title)
                .font(theme.font(size: 22, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
            Text(detail)
                .font(theme.font(size: 13))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var welcomePage: some View {
        VStack(spacing: theme.z(18)) {
            Spacer(minLength: 0)
            WelcomeMark()
            VStack(spacing: theme.z(8)) {
                Text("Welcome to Ensemble")
                    .font(theme.font(size: 28, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("Code with several AI models at once, side by side, on your Mac and from your iPhone.")
                    .font(theme.font(size: 14))
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: theme.z(420))
            }
            HStack(spacing: theme.z(10)) {
                featurePill("square.split.2x1", "Sessions side by side")
                featurePill("person.3", "Rooms of agents")
                featurePill("iphone", "iPhone remote")
            }
            .padding(.top, theme.z(6))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.z(40))
    }

    private func featurePill(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: theme.z(6)) {
            Image(systemName: symbol)
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.accent)
            Text(title)
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
        }
        .padding(.horizontal, theme.z(11))
        .frame(height: theme.z(28))
        .background(Capsule().fill(theme.raisedFill))
    }

    private var lookPage: some View {
        VStack(alignment: .leading, spacing: theme.z(22)) {
            heading("Choose a look", "You can change it any time in Settings.")
            HStack(spacing: theme.z(14)) {
                ForEach(AppearanceSetting.allCases) { option in
                    AppearanceTile(option: option, selected: appearance == option.rawValue) {
                        withAnimation(.easeOut(duration: 0.25)) { appearance = option.rawValue }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.z(40))
        .padding(.top, theme.z(28))
    }

    private var accountsPage: some View {
        VStack(alignment: .leading, spacing: theme.z(14)) {
            heading("Connect your models",
                    "Sign in with a subscription you already pay for, or paste an API key. Connect as many as you like.")
                .padding(.horizontal, theme.z(40))
            AccountsSettingsView(store: store)
                .clipShape(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous).strokeBorder(theme.border))
                .padding(.horizontal, theme.z(28))
        }
        .padding(.top, theme.z(28))
        .padding(.bottom, theme.z(12))
    }

    private var folderPage: some View {
        VStack(alignment: .leading, spacing: theme.z(18)) {
            heading("Pick a project folder", "Agents read and edit the files in the folder a session works in.")
            Button(action: chooseFolder) {
                HStack(spacing: theme.z(14)) {
                    Image(systemName: folder.isEmpty ? "folder.badge.plus" : "folder.fill")
                        .font(theme.font(size: 22))
                        .foregroundStyle(theme.accent)
                        .frame(width: theme.z(44), height: theme.z(44))
                        .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.accent.opacity(0.12)))
                    VStack(alignment: .leading, spacing: theme.z(3)) {
                        Text(folder.isEmpty ? "Choose a folder" : Format.folderName(folder))
                            .font(theme.font(size: 14, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                        if !folder.isEmpty {
                            Text(Format.abbreviatedPath(folder))
                                .font(theme.font(size: 12))
                                .foregroundStyle(theme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    Spacer()
                    Text(folder.isEmpty ? "Choose" : "Change")
                        .font(theme.font(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.accent)
                }
                .padding(theme.z(14))
                .background(RoundedRectangle(cornerRadius: theme.z(14), style: .continuous).fill(theme.elevated))
                .overlay(RoundedRectangle(cornerRadius: theme.z(14), style: .continuous)
                    .strokeBorder(folder.isEmpty ? theme.border : theme.accent.opacity(0.5)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            let recent = store.projects.map(\.directory).filter { $0 != folder }.prefix(4)
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: theme.z(6)) {
                    Text("Recent")
                        .font(theme.font(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textTertiary)
                    ForEach(Array(recent), id: \.self) { path in
                        Button { withAnimation(.easeOut(duration: 0.15)) { folder = path } } label: {
                            HStack(spacing: theme.z(8)) {
                                Image(systemName: "folder")
                                    .font(theme.font(size: 12))
                                    .foregroundStyle(theme.textSecondary)
                                Text(Format.folderName(path))
                                    .font(theme.font(size: 13))
                                    .foregroundStyle(theme.textPrimary)
                                Text(Format.abbreviatedPath(path))
                                    .font(theme.font(size: 11.5))
                                    .foregroundStyle(theme.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                Spacer()
                            }
                            .padding(.horizontal, theme.z(10))
                            .frame(height: theme.z(30))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7)))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.z(40))
        .padding(.top, theme.z(28))
    }

    private var extrasPage: some View {
        VStack(alignment: .leading, spacing: theme.z(18)) {
            heading("Voice and alerts", "Both are optional. macOS asks for permission when you turn them on.")
            SetupOptionCard(
                symbol: "mic.fill",
                title: "Dictation",
                detail: voiceDetail,
                status: voiceStatus,
                buttonTitle: voiceButton,
                busy: { if case .working = voice { true } else { false } }(),
                action: {
                    if case .failed = voice, let url = voiceSettingsURL {
                        NSWorkspace.shared.open(url)
                        voiceSettingsURL = nil
                    } else {
                        Task { await enableVoice() }
                    }
                })
            SetupVoiceModelPicker(choiceRaw: $voiceModelRaw, setup: voiceSetup)
            SetupOptionCard(
                symbol: "bell.badge.fill",
                title: "Notifications",
                detail: notifications == .denied
                    ? "Notifications are off for Ensemble. Turn them on in System Settings > Notifications."
                    : "Get told when an agent finishes or needs your answer while Ensemble is in the background.",
                status: notifications == .on ? .done : (notifications == .denied ? .problem : .none),
                buttonTitle: notifications == .denied ? "Open Settings" : (notifications == .on ? nil : "Turn on"),
                busy: false,
                action: { Task { await enableNotifications() } })
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.z(40))
        .padding(.top, theme.z(28))
    }

    private var voiceDetail: String {
        switch voice {
        case .off: "Talk instead of typing: the mic button in the message box turns your speech into text with the voice model below."
        case .working(let what): what
        case .ready: "Ready. Press the mic button in the message box to dictate, and Esc to stop."
        case .failed(let message): message
        }
    }

    private var voiceStatus: SetupOptionCard.Status {
        switch voice {
        case .ready: .done
        case .failed: .problem
        default: .none
        }
    }

    private var voiceButton: String? {
        switch voice {
        case .off: "Turn on"
        case .working: nil
        case .ready: nil
        case .failed: voiceSettingsURL == nil ? "Try again" : "Open Settings"
        }
    }

    private var donePage: some View {
        VStack(spacing: theme.z(16)) {
            Spacer(minLength: 0)
            ZStack {
                Circle()
                    .fill(theme.success.opacity(0.14))
                    .frame(width: theme.z(84), height: theme.z(84))
                Image(systemName: "checkmark")
                    .font(theme.font(size: 34, weight: .bold))
                    .foregroundStyle(theme.success)
                    .symbolEffect(.bounce, value: step == .done)
            }
            Text("You're all set")
                .font(theme.font(size: 26, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
            Text(folder.isEmpty ? "Start a session from the sidebar whenever you're ready."
                 : "Your first session starts in \(Format.folderName(folder)).")
                .font(theme.font(size: 14))
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: theme.z(8)) {
                shortcutRow("Command-N", "New session")
                shortcutRow("Shift-Command-N", "New room")
                shortcutRow("Shift-Command-P", "Command palette")
            }
            .padding(theme.z(14))
            .background(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous).fill(theme.raisedFill))
            .padding(.top, theme.z(6))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.z(40))
    }

    private func shortcutRow(_ keys: String, _ title: String) -> some View {
        HStack(spacing: theme.z(12)) {
            Text(keys)
                .font(theme.font(size: 11.5, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .padding(.horizontal, theme.z(7))
                .frame(height: theme.z(22))
                .background(RoundedRectangle(cornerRadius: theme.z(5), style: .continuous).fill(theme.elevated))
                .overlay(RoundedRectangle(cornerRadius: theme.z(5), style: .continuous).strokeBorder(theme.border))
                .frame(width: theme.z(140), alignment: .leading)
            Text(title)
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.textSecondary)
        }
    }

    // MARK: Actions

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if !folder.isEmpty { panel.directoryURL = URL(fileURLWithPath: folder) }
        if panel.runModal() == .OK, let url = panel.url {
            withAnimation(.easeOut(duration: 0.15)) { folder = url.path }
        }
    }

    private func refreshPermissionStates() async {
        if AVAudioApplication.shared.recordPermission == .granted, await DictationEngines.modelInstalled() {
            voice = .ready
        }
        let settings = await UNUserNotificationCenterBridge.status()
        notifications = settings
    }

    private func enableVoice() async {
        if let problem = DictationController.buildProblem() {
            voice = .failed(problem.message)
            return
        }
        voice = .working("Asking for microphone access...")
        if let problem = await DictationPermissions.check() {
            voice = .failed(problem.message)
            voiceSettingsURL = problem.settingsURL
            return
        }
        guard (DictationModelChoice(rawValue: voiceModelRaw) ?? .apple) == .apple else {
            voice = .ready
            return
        }
        voice = .working("Downloading Apple's speech model. This happens once.")
        do {
            _ = try await DictationEngines.prepareModel()
            voice = .ready
        } catch {
            voice = .failed("The speech model could not download: \(error.localizedDescription)")
        }
    }

    private func enableNotifications() async {
        if notifications == .denied {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        let granted = await AttentionNotifier.requestAuthorization()
        notifications = granted ? .on : .denied
    }
}

/// The notification permission as the setup screen shows it.
enum UNUserNotificationCenterBridge {
    static func status() async -> SetupView.NotificationState {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return .on
        case .denied: return .denied
        default: return .off
        }
    }
}

/// One optional feature on the setup screen: icon, name, what it does, and its button or a check.
private struct SetupOptionCard: View {
    enum Status { case none, done, problem }

    let symbol: String
    let title: String
    let detail: String
    let status: Status
    let buttonTitle: String?
    let busy: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: theme.z(14)) {
            Image(systemName: symbol)
                .font(theme.font(size: 17))
                .foregroundStyle(theme.accent)
                .frame(width: theme.z(40), height: theme.z(40))
                .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.accent.opacity(0.12)))
            VStack(alignment: .leading, spacing: theme.z(3)) {
                Text(title)
                    .font(theme.font(size: 14, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                Text(detail)
                    .font(theme.font(size: 12))
                    .foregroundStyle(status == .problem ? theme.warning : theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: theme.z(10))
            if busy {
                ProgressView().controlSize(.small)
            } else if status == .done {
                Image(systemName: "checkmark.circle.fill")
                    .font(theme.font(size: 18))
                    .foregroundStyle(theme.success)
                    .transition(.scale.combined(with: .opacity))
            }
            if let buttonTitle, !busy {
                Button(buttonTitle, action: action)
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(theme.z(14))
        .background(RoundedRectangle(cornerRadius: theme.z(14), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(14), style: .continuous).strokeBorder(theme.border))
        .animation(.easeOut(duration: 0.2), value: status)
        .animation(.easeOut(duration: 0.2), value: busy)
    }
}

/// A small picture of the window in each look, to pick from.
private struct AppearanceTile: View {
    let option: AppearanceSetting
    let selected: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: theme.z(10)) {
                // On a clear base, so the two halves of "Match system" never make its tile wider than the others.
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: theme.z(150))
                    .overlay { preview }
                    .clipShape(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                        .strokeBorder(selected ? theme.accent : theme.border, lineWidth: selected ? 2 : 1))
                HStack(spacing: theme.z(6)) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(theme.font(size: 12))
                        .foregroundStyle(selected ? theme.accent : theme.textTertiary)
                    Text(option.label)
                        .font(theme.font(size: 13, weight: selected ? .medium : .regular))
                        .foregroundStyle(theme.textPrimary)
                }
            }
            .frame(maxWidth: .infinity)
            .scaleEffect(hovering && !selected ? 1.02 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var preview: some View {
        switch option {
        case .dark: miniWindow(dark: true)
        case .light: miniWindow(dark: false)
        case .system:
            HStack(spacing: 0) {
                miniWindow(dark: false)
                miniWindow(dark: true)
            }
        }
    }

    private func miniWindow(dark: Bool) -> some View {
        let base = dark ? Color(white: 0.11) : Color(white: 0.97)
        let side = dark ? Color(white: 0.15) : Color(white: 0.92)
        let line = dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule().fill(index == 0 ? theme.accent.opacity(0.8) : line).frame(height: 5)
                }
                Spacer()
            }
            .padding(8)
            .frame(width: 44)
            .background(side)
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(line).frame(width: 60, height: 5)
                Capsule().fill(line).frame(width: 80, height: 5)
                Spacer()
                RoundedRectangle(cornerRadius: 5).fill(side).frame(height: 18)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(line))
            }
            .padding(9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(base)
    }
}

/// Ensemble's mark on the welcome page, with the stars drifting in.
private struct WelcomeMark: View {
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var shown = false
    @State private var glow = false

    var body: some View {
        ZStack {
            Circle()
                .fill(theme.accent.opacity(glow ? 0.22 : 0.10))
                .frame(width: theme.z(130), height: theme.z(130))
                .blur(radius: theme.z(24))
            ConstellationMark(size: 84, badge: true)
                .scaleEffect(shown || isSnapshot ? 1 : 0.6)
                .rotationEffect(.degrees(shown || isSnapshot ? 0 : -25))
                .opacity(shown || isSnapshot ? 1 : 0)
        }
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.6).delay(0.1)) { shown = true }
            withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { glow = true }
        }
    }
}

/// The setup screen's voice model choice: one tile per model, and under it what the chosen model still needs
/// (Whisper installed and its model downloaded, or an OpenAI key). The same choice as Settings > General > Dictation.
private struct SetupVoiceModelPicker: View {
    @Binding var choiceRaw: String
    let setup: DictationSetup
    @Environment(\.theme) private var theme
    @State private var key = ""

    private var choice: DictationModelChoice { DictationModelChoice(rawValue: choiceRaw) ?? .apple }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(10)) {
            Text("Voice model")
                .font(theme.font(size: 12, weight: .medium))
                .foregroundStyle(theme.textTertiary)
            HStack(spacing: theme.z(10)) {
                tile(.apple, selected: choice == .apple)
                tile(.whisper, selected: choice == .whisper)
                cloudTile
            }
            // The tiles share the tallest one's height, and no more.
            .fixedSize(horizontal: false, vertical: true)
            needs
                .animation(.easeOut(duration: 0.2), value: choiceRaw)
        }
        .task(id: choiceRaw) { await setup.refresh() }
    }

    /// The cloud services share one tile; the service is picked under it.
    private var cloudTile: some View {
        tile(title: "A cloud service", symbol: "cloud",
             detail: "OpenAI, Google Gemini, OpenRouter, Groq, Deepgram or ElevenLabs, with your own API key. Text appears when you stop.",
             selected: choice.isCloud) {
            if !choice.isCloud { choiceRaw = lastCloud.rawValue }
        }
    }

    /// The service the cloud tile picks: the last one with a key, else Google Gemini.
    private var lastCloud: DictationModelChoice {
        DictationModelChoice.cloud.first { setup.hasKey($0) } ?? .gemini
    }

    private func tile(_ option: DictationModelChoice, selected: Bool) -> some View {
        tile(title: option.title, symbol: option.symbol, detail: option.detail, selected: selected) {
            choiceRaw = option.rawValue
        }
    }

    private func tile(title: String, symbol: String, detail: String, selected: Bool, pick: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { pick() }
        } label: {
            VStack(alignment: .leading, spacing: theme.z(6)) {
                HStack(spacing: theme.z(6)) {
                    Image(systemName: symbol)
                        .font(theme.font(size: 12))
                        .foregroundStyle(selected ? theme.accent : theme.textSecondary)
                    Text(title)
                        .font(theme.font(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(theme.font(size: 12))
                        .foregroundStyle(selected ? theme.accent : theme.textTertiary)
                }
                Text(detail)
                    .font(theme.font(size: 11))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .padding(theme.z(11))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous).fill(theme.elevated))
            .overlay(RoundedRectangle(cornerRadius: theme.z(11), style: .continuous)
                .strokeBorder(selected ? theme.accent.opacity(0.7) : theme.border, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// What the chosen model still needs, with the button that does it.
    @ViewBuilder private var needs: some View {
        switch choice {
        case .apple:
            EmptyView()
        case .whisper:
            if setup.whisperCLI == nil {
                needRow(setup.whisperProblem ?? "Whisper runs through whisper.cpp, installed with Homebrew.",
                        problem: setup.whisperProblem != nil) {
                    if setup.installingWhisper {
                        ProgressView().controlSize(.small)
                    } else if WhisperLocal.brewPath() != nil {
                        Button("Install") { Task { await setup.installWhisper() } }.buttonStyle(SecondaryButtonStyle())
                    } else {
                        Button("Get Homebrew") { NSWorkspace.shared.open(URL(string: "https://brew.sh")!) }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
            } else if setup.whisperModel == nil {
                needRow(setup.modelProblem ?? "The Whisper model downloads once (\(WhisperLocal.modelSize)).",
                        problem: setup.modelProblem != nil) {
                    if let progress = setup.modelProgress {
                        ProgressView(value: progress).frame(width: theme.z(110))
                    } else {
                        Button("Download") { setup.downloadModel() }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            } else {
                readyRow("Whisper is ready.")
            }
        default:
            VStack(alignment: .leading, spacing: theme.z(8)) {
                SettingsPicker("Service", selection: $choiceRaw, options: DictationModelChoice.cloud.map {
                    SettingsOption(value: $0.rawValue, title: $0.title, detail: $0.detail)
                }, menuWidth: 340)
                .padding(.horizontal, theme.z(12))
                if choice == .openrouter {
                    OpenRouterModelPicker(setup: setup)
                        .padding(.horizontal, theme.z(12))
                }
                if setup.hasKey(choice) {
                    readyRow("Your \(choice.service) key is saved.")
                } else {
                    needRow(setup.keyProblem ?? "API key", problem: setup.keyProblem != nil) {
                        HStack(spacing: theme.z(8)) {
                            InputField(choice.keyPlaceholder, text: $key, secure: true)
                                .frame(minWidth: theme.z(160), maxWidth: theme.z(300))
                            Button("Save") {
                                setup.saveKey(key, for: choice)
                                key = ""
                            }
                            .buttonStyle(SecondaryButtonStyle())
                            .fixedSize()
                            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if let page = choice.keyPage {
                                Button("Get a key") { NSWorkspace.shared.open(page) }
                                    .buttonStyle(SecondaryButtonStyle())
                                    .fixedSize()
                            }
                        }
                    }
                }
            }
        }
    }

    private func needRow<Trailing: View>(_ text: String, problem: Bool, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: theme.z(10)) {
            Text(text)
                .font(theme.font(size: 12))
                .foregroundStyle(problem ? theme.warning : theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: theme.z(8))
            trailing()
        }
        .padding(.horizontal, theme.z(12))
        .padding(.vertical, theme.z(9))
        .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.raisedFill))
    }

    private func readyRow(_ text: String) -> some View {
        HStack(spacing: theme.z(6)) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(theme.success)
            Text(text)
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
        }
        .padding(.horizontal, theme.z(4))
    }
}
