import SwiftUI
import AppKit
import EnsembleKit

/// Shown in place of the main window until the engine is ready, or when it cannot start: starting, not installed
/// (the guided setup), too old (how to update the copy in use), and failed.
struct EngineStatusView: View {
    let status: EngineStatus
    /// What `opencode --version` reported for the copy in use; nil while unknown.
    var installedVersion: EngineVersion?
    /// Checks the engine again.
    let retry: () -> Void
    /// Restarts the OpenCode service, then checks again.
    var restart: () -> Void = {}
    /// Checks the engine again and returns once the check is done, so Check again can say when it finished. Without
    /// it, Check again calls `retry` and gives the check a moment before it says so.
    var checkAgain: (@MainActor () async -> Void)?
    /// Snapshots pass a fixed plan, install state, Check again state and zoom; the app looks on disk and uses
    /// View > Zoom.
    var fixedPlan: EngineUpdatePlan?
    var fixedInstall: EngineSetupView.Install?
    var fixedCheck: EngineCheckAgain?
    var zoomOverride: CGFloat?

    @AppStorage(Zoom.storageKey) private var zoom = 1.0

    var body: some View {
        Group {
            if status == .notInstalled {
                // The guided setup: one button installs the engine, and the screen moves on when it arrives.
                EngineSetupView(retry: retry)
            } else {
                EngineStatusMessage(status: status, installedVersion: installedVersion, retry: retry, restart: restart,
                                    checkAgain: checkAgain, fixedPlan: fixedPlan, install: fixedInstall ?? .idle,
                                    check: fixedCheck ?? .idle)
            }
        }
        // The main window's zoom is set by `MainView`, which is not on screen yet.
        .ensembleTheme()
        .environment(\.zoom, zoomOverride ?? CGFloat(Zoom.clamped(zoom)))
    }
}

/// What pressing Check again on the too-old screen did, so a check that finds nothing new still shows that it ran.
enum EngineCheckAgain: Equatable {
    case idle
    case checking
    /// Done, at this time, and the screen is unchanged.
    case checked(Date)
}

/// Starting, too old and failed, in the look of the setup screen.
private struct EngineStatusMessage: View {
    let status: EngineStatus
    let installedVersion: EngineVersion?
    let retry: () -> Void
    let restart: () -> Void
    let checkAgain: (@MainActor () async -> Void)?
    let fixedPlan: EngineUpdatePlan?

    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var install: EngineSetupView.Install
    @State private var copied = false
    /// Looked up when the screen appears, not on every redraw: it reads the disk.
    @State private var plan: EngineUpdatePlan?
    @State private var check: EngineCheckAgain

    /// How long Check again waits for an answer it cannot hear (no `checkAgain`): about what finding the copy and
    /// asking its version takes.
    private static let unheardCheck: Duration = .seconds(1.5)
    /// "Checking" stays at least this long, so a fast check is still seen to run.
    private static let shortestCheck: Duration = .seconds(0.6)

    init(status: EngineStatus, installedVersion: EngineVersion?, retry: @escaping () -> Void, restart: @escaping () -> Void,
         checkAgain: (@MainActor () async -> Void)?, fixedPlan: EngineUpdatePlan?, install: EngineSetupView.Install,
         check: EngineCheckAgain) {
        self.status = status
        self.installedVersion = installedVersion
        self.retry = retry
        self.restart = restart
        self.checkAgain = checkAgain
        self.fixedPlan = fixedPlan
        _install = State(initialValue: install)
        _plan = State(initialValue: fixedPlan)
        _check = State(initialValue: check)
    }

    private var isWorking: Bool { if case .working = install { true } else { false } }

    var body: some View {
        Group {
            switch status {
            case .starting, .running, .notInstalled:
                starting
            case .tooOld(let found, let required):
                // Until the disk has been read, which takes a moment, the screen stays on "Starting".
                if let plan {
                    // While Ensemble's own update runs its progress stays on screen, even if a background check
                    // already sees the new copy on disk.
                    column { tooOld(found: found, required: required, plan: isWorking ? .ensembleInstalls : plan) }
                } else {
                    starting
                }
            case .failed(let message):
                column { failed(message) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
        .task(id: PlanKey(status: status, installedVersion: installedVersion)) {
            guard fixedPlan == nil, case .tooOld = status else { return }
            plan = EngineUpdatePlan.plan(installedVersion: installedVersion)
        }
        // What the screen says changed: the last Check again's line no longer applies.
        .onChange(of: PlanKey(status: status, installedVersion: installedVersion)) { check = .idle }
    }

    /// The plan is worked out again when the status or the version on disk changes.
    private struct PlanKey: Equatable {
        let status: EngineStatus
        let installedVersion: EngineVersion?
    }

    private var starting: some View {
        VStack(spacing: theme.z(16)) {
            ConstellationSpinner(size: 34)
            Text("Starting the engine")
                .font(theme.font(size: 15, weight: .medium))
                .foregroundStyle(theme.textPrimary)
        }
        .padding(theme.z(40))
        .accessibilityElement(children: .combine)
    }

    /// A left-aligned column in the middle of the window, scrolling when the window is too short for it.
    private func column<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let column = VStack(alignment: .leading, spacing: theme.z(18)) { content() }
            .frame(maxWidth: theme.z(560), alignment: .leading)
            .padding(theme.z(40))
        return ViewThatFits(in: .vertical) {
            column
            ScrollView { column }
        }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            Text(title)
                .font(theme.font(size: 20, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(theme.font(size: 13))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: theme.z(12)) { content() }
            .padding(theme.z(14))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.elevated))
            .overlay(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    private func explanation(_ text: String) -> some View {
        Text(text)
            .font(theme.font(size: 12.5))
            .foregroundStyle(theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Too old

    @ViewBuilder
    private func tooOld(found: String, required: String, plan: EngineUpdatePlan) -> some View {
        switch plan {
        case .restartService:
            heading("The OpenCode service is still version \(found)",
                    "OpenCode on this Mac is \(installedVersion?.description ?? "newer"), which Ensemble can use, but its background service was started by the older version. Ensemble needs \(required) or newer.")
            card {
                explanation("Restarting the service ends any turn that other OpenCode windows are running in it now.")
                HStack(spacing: theme.z(10)) {
                    Button("Restart the service", action: restart)
                        .buttonStyle(PrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                    checkAgainButton(primary: false)
                }
                checkResult(found: found, service: true)
            }
        case .ensembleInstalls:
            heading("OpenCode \(found) is too old", "Ensemble runs its agents through OpenCode and needs version \(required) or newer.")
            updateCard(found: found)
        case .homebrew:
            heading("OpenCode \(found) is too old", "Ensemble runs its agents through OpenCode and needs version \(required) or newer.")
            card {
                explanation("This OpenCode was installed with Homebrew. Run this in Terminal, then press Check again.")
                HStack(spacing: theme.z(8)) {
                    Text(EngineUpdatePlan.homebrewCommand)
                        .font(theme.font(size: 12, design: .monospaced))
                        .foregroundStyle(theme.textPrimary)
                        .selectableText()
                    Button(copied ? "Copied" : "Copy", action: copyCommand)
                        .buttonStyle(SecondaryButtonStyle())
                        .accessibilityLabel("Copy the Homebrew command")
                }
                checkAgainButton(primary: true)
                checkResult(found: found, service: false)
            }
        case .manual(let path):
            heading("OpenCode \(found) is too old", "Ensemble runs its agents through OpenCode and needs version \(required) or newer.")
            card {
                explanation("Ensemble is using the OpenCode at \(Format.abbreviatedPath(path)). Update that copy the way it was installed, then press Check again.")
                checkAgainButton(primary: true)
                checkResult(found: found, service: false)
            }
        }
    }

    /// Ensemble's own update: the same download, checks and folder as the first install, then a service restart.
    private func updateCard(found: String) -> some View {
        card {
            switch install {
            case .idle, .failed:
                explanation("Ensemble downloads the newest OpenCode (about 110 MB) from OpenCode's own releases, checks that it is the file OpenCode published and signed, puts it in ~/.opencode/\u{2060}bin in place of the old one, and restarts the OpenCode service.")
                if case .failed(let message) = install {
                    Text(message)
                        .font(theme.font(size: 12.5))
                        .foregroundStyle(theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .selectableText()
                }
                HStack(spacing: theme.z(10)) {
                    Button(install == .idle ? "Update the engine" : "Try again", action: updateEngine)
                        .buttonStyle(PrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                    checkAgainButton(primary: false)
                }
                checkResult(found: found, service: false)
            case .working(let stage):
                Text(EngineSetupView.label(for: stage))
                    .font(theme.font(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.track)
                        Capsule().fill(theme.accent)
                            .frame(width: max(theme.z(8), proxy.size.width * EngineSetupView.fraction(for: stage)))
                    }
                }
                .frame(height: theme.z(6))
                .accessibilityLabel("Engine update progress")
                .accessibilityValue("\(Int(EngineSetupView.fraction(for: stage) * 100)) percent")
            }
        }
    }

    private func updateEngine() {
        guard !isWorking else { return }
        install = .working(.finding)
        Task {
            do {
                try await EngineInstaller().install { stage in
                    Task { @MainActor in
                        if case .working = install { install = .working(stage) }
                    }
                }
                install = .idle
                // The service is still the old version until it is restarted.
                restart()
            } catch {
                install = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Check again

    @ViewBuilder
    private func checkAgainButton(primary: Bool) -> some View {
        let button = Button("Check again", action: pressCheckAgain)
            .disabled(check == .checking)
        if primary {
            button.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
        } else {
            button.buttonStyle(SecondaryButtonStyle())
        }
    }

    /// Under the buttons: "Checking" while Check again runs, then when it finished and that nothing changed (a
    /// check that finds a new enough copy moves the screen on instead).
    @ViewBuilder
    private func checkResult(found: String, service: Bool) -> some View {
        switch check {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: theme.z(6)) {
                Spinner(size: 10)
                Text("Checking")
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
            }
            .accessibilityElement(children: .combine)
        case .checked(let date):
            Text("Checked at \(date.formatted(date: .omitted, time: .shortened)): \(service ? "the service" : "OpenCode") is still \(found).")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pressCheckAgain() {
        guard check != .checking else { return }
        check = .checking
        Task {
            let clock = ContinuousClock()
            let started = clock.now
            if let checkAgain {
                await checkAgain()
            } else {
                retry()
                try? await Task.sleep(for: Self.unheardCheck)
            }
            let elapsed = clock.now - started
            if elapsed < Self.shortestCheck { try? await Task.sleep(for: Self.shortestCheck - elapsed) }
            // A check that changed the screen (another version, another plan) has already put it back to idle.
            if check == .checking { check = .checked(Date()) }
        }
    }

    private func copyCommand() {
        copyToPasteboard(EngineUpdatePlan.homebrewCommand)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    // MARK: Failed

    @ViewBuilder
    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            Text("The engine did not start")
                .font(theme.font(size: 20, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
            Text(message)
                .font(theme.font(size: 13))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .selectableText()
        }
        Button("Try again", action: retry)
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
    }
}
