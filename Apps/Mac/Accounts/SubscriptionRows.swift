import SwiftUI
import EnsembleKit

/// Names people know their subscription by.
enum AccountNames {
    static func subscriptionTitle(_ integration: OpenCodeIntegration) -> String {
        switch integration.id {
        case "openai": "ChatGPT"
        case "xai": "SuperGrok"
        case "gitlab": "GitLab Duo"
        default: integration.name
        }
    }

    static func subscriptionSubtitle(_ integration: OpenCodeIntegration) -> String? {
        let title = subscriptionTitle(integration)
        return title == integration.name ? nil : integration.name
    }

    static func planLabel(_ subscriptionType: String?) -> String? {
        guard let type = subscriptionType?.trimmingCharacters(in: .whitespaces), !type.isEmpty else { return nil }
        return type.prefix(1).uppercased() + type.dropFirst() + " plan"
    }
}

// MARK: Claude

/// The Claude engine runs the official `claude` command signed in as the user. Ensemble reads whether it is
/// installed and signed in (`claude auth status`), and signs in or out only by running claude's own
/// `claude auth login` and `claude auth logout`; it never touches the login's files or keychain item.
struct ClaudeAccountRow: View {
    @Environment(\.theme) private var theme
    let model: AccountsModel

    static let signOutQuestionTitle = "Sign out of Claude?"
    static let signOutMessage = "Ensemble's Claude sessions cannot run until you sign in again."

    var body: some View {
        let run = model.officialRun(.claude)
        AccountCard {
            AccountHeader(title: "Claude", subtitle: subtitle, status: status) {
                OfficialAppAuthButtons(run: run, signOut: signOutQuestion, signOutCommand: command(.signOut),
                                       signInTitle: signInTitle,
                                       onSignIn: { model.runOfficial(.claude, .signIn) },
                                       onCancel: { model.cancelOfficial(.claude) },
                                       onOpenPage: { model.openSignInPage($0) })
            }
            if let waiting = run.waitingText {
                Text(waiting)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let state = model.claudeState {
                if !state.installed {
                    SetupStepsView(steps: [
                        .text("Install the claude command line tool in Terminal:"),
                        .command("curl -fsSL https://claude.ai/install.sh | bash"),
                        .text("Then run claude in Terminal, sign in with your Claude account, and press Check again."),
                    ])
                } else if !state.loggedIn {
                    SetupStepsView(steps: [
                        .text("Sign in runs claude auth login, which opens the Claude sign-in page in your browser. Or run it in Terminal, then press Check again:"),
                        .command("claude auth login"),
                    ])
                } else if state.authMethod != nil, state.authMethod != "claude.ai" {
                    Text("This sign-in is not a Claude plan, so subscription agents are billed through it.")
                        .font(theme.font(size: 12))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    // The pace hint acts on the selected session, which it names, since none is in view here.
                    PlanLimitsView(limits: model.claudeLimits,
                                   pace: model.store.map { PlanPaceContext(store: $0, session: $0.selected, namesSession: true) })
                }
            } else if !model.hasClaudeEngine {
                Text("The Claude engine is not set up in this window.")
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textTertiary)
            }
            AccountNoteText(note: run.note)
        }
    }

    private func command(_ action: OfficialAppAuthAction) -> String? {
        OfficialAppAuthCommand.command(.claude, action)?.displayText
    }

    /// Sign out while signed in (with any method), asked first.
    private var signOutQuestion: AppQuestion? {
        guard let state = model.claudeState, state.installed, state.loggedIn else { return nil }
        return AppQuestion(title: Self.signOutQuestionTitle, message: Self.signOutMessage, confirmTitle: "Sign out",
                           destructive: true, onConfirm: { model.runOfficial(.claude, .signOut) })
    }

    private var signInTitle: String? {
        guard let state = model.claudeState, state.installed, !state.loggedIn else { return nil }
        return "Sign in"
    }

    private var subtitle: String? {
        guard let state = model.claudeState, state.installed else { return nil }
        return state.version.map { "claude \($0)" }
    }

    private var status: AccountStatus {
        guard let state = model.claudeState else { return model.loading ? .working("Checking") : .off("Unknown") }
        if !state.installed { return .off("Not installed") }
        if !state.loggedIn { return .warning("Not signed in") }
        if state.authMethod == "claude.ai" || state.authMethod == nil {
            return .good(["Signed in", AccountNames.planLabel(state.subscriptionType)].compactMap { $0 }.joined(separator: ", "))
        }
        return .good("Signed in (\(state.authMethod ?? ""))")
    }
}

// MARK: Google AI (Antigravity)

/// Gemini agents run through Google's own `agy`, signed in as the user. The row says what is true now
/// (`AntigravityAccountState`): not installed, found after launch, not signed in, could not check, or ready with the
/// number of Gemini models in the picker.
///
/// Signing in runs agy's own `agy acp --login`. agy has no sign-out command, so the row has no Sign out: a signed in
/// row offers Sign in again (the same command) and says why.
struct AntigravityAccountRow: View {
    @Environment(\.theme) private var theme
    let model: AccountsModel
    let install: AntigravityInstall?
    /// Nil until `agy` has been looked for.
    let state: AntigravityAccountState?
    let loading: Bool

    static let noSignOut = "agy has no sign-out command. Sign in again runs agy acp --login to sign in with Google again."

    var body: some View {
        let run = model.officialRun(.antigravity)
        AccountCard {
            AccountHeader(title: "Google AI", subtitle: subtitle, status: status) {
                OfficialAppAuthButtons(run: run, signInTitle: signInTitle,
                                       onSignIn: { model.runOfficial(.antigravity, .signIn) },
                                       onCancel: { model.cancelOfficial(.antigravity) },
                                       onOpenPage: { model.openSignInPage($0) })
            }
            if let waiting = run.waitingText {
                Text(waiting)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let state {
                SetupStepsView(steps: Self.steps(for: state))
            }
            AccountNoteText(note: run.note)
        }
    }

    /// Sign in when nobody is signed in, Sign in again when agy runs; nothing while agy is missing or Ensemble needs
    /// a restart to find it.
    private var signInTitle: String? {
        guard let state, install?.installed == true else { return nil }
        switch state.availability {
        case .notSignedIn: return "Sign in"
        case .ready, .noModels, .problem: return "Sign in again"
        case .notInstalled, .needsRestart: return nil
        }
    }

    /// Install steps when `agy` is missing, the command Sign in runs when nobody is signed in, otherwise the state's
    /// notes and why there is no Sign out.
    static func steps(for state: AntigravityAccountState) -> [SetupStep] {
        switch state.availability {
        case .notInstalled:
            [.text("Install Google's Antigravity command line tool:"),
             .command("brew install --cask antigravity-cli"),
             .text("Run agy in Terminal to sign in with your Google account, then quit and reopen Ensemble.")]
        case .notSignedIn:
            [.text("Sign in runs agy acp --login to sign in with your Google account. Or run it in Terminal, then press Check again:"),
             .command("agy acp --login")]
        case .needsRestart:
            state.notes.map { .text($0) }
        case .problem, .noModels, .ready:
            state.notes.map { .text($0) } + [.text(noSignOut)]
        }
    }

    private var subtitle: String? {
        guard let install, install.installed else { return "Antigravity" }
        return ["Antigravity", install.version.map { "agy \($0)" }].compactMap { $0 }.joined(separator: ", ")
    }

    private var status: AccountStatus {
        guard let state else { return loading ? .working("Checking") : .off("Unknown") }
        switch state.availability {
        case .notInstalled: return .off(state.statusText)
        case .needsRestart, .notSignedIn, .problem, .noModels: return .warning(state.statusText)
        case .ready: return .good(state.statusText)
        }
    }
}

// MARK: Browser sign-in

/// A provider with an OAuth method (ChatGPT, SuperGrok, GitHub Copilot, GitLab Duo, Poe, OpenCode Console...).
struct BrowserSignInRow: View {
    @Environment(\.theme) private var theme
    let model: AccountsModel
    let integration: OpenCodeIntegration
    @State private var values: [String: String] = [:]
    @State private var chosenMethodID: String?
    @State private var showOtherMethods = false
    @State private var code = ""

    private var methods: [OpenCodeIntegration.Method] { integration.oauthMethods }
    private var primary: OpenCodeIntegration.Method? { methods.first { !$0.isLegacy } ?? methods.first }
    private var chosen: OpenCodeIntegration.Method? {
        chosenMethodID.flatMap { id in methods.first { $0.methodID == id } }
    }
    private var flow: SignInFlow? { model.flows[integration.id] }
    private var busy: Bool { model.isBusy(integration.id, .oauth) }

    var body: some View {
        AccountCard {
            AccountHeader(title: AccountNames.subscriptionTitle(integration), subtitle: AccountNames.subscriptionSubtitle(integration),
                          status: status) {
                actions
            }
            if let flow {
                SignInFlowView(model: model, integrationID: integration.id, flow: flow, code: $code)
            } else if let method = chosen {
                AccountFormFields(fields: method.fields, values: $values)
                HStack(spacing: theme.z(8)) {
                    Button("Continue in browser") { start(method) }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(busy)
                    Button("Cancel") { chosenMethodID = nil }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            if let needsAuth = integration.connections(method: .oauth).first(where: \.needsAuth) {
                Text(needsAuth.statusMessage ?? "The sign-in has expired. Sign in again.")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.warning)
            }
            AccountNoteText(note: model.note(integration.id, .oauth))
        }
    }

    @ViewBuilder private var actions: some View {
        if flow == nil {
            if integration.isSignedIn {
                Button("Sign out") { Task { await model.signOut(integration) } }
                    .buttonStyle(SecondaryButtonStyle(foreground: theme.danger))
                    .disabled(busy)
            }
            if !integration.isSignedIn || integration.needsAuth, let primary {
                Button(integration.needsAuth ? "Sign in again" : "Sign in") { choose(primary) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy)
            }
            let others = methods.filter { $0.methodID != primary?.methodID }
            // Every row keeps this slot, with or without the menu, so the buttons line up down the list.
            Group {
                if !others.isEmpty, !integration.isSignedIn {
                    IconButton("ellipsis", help: "Other ways to sign in", size: 22) { showOtherMethods.toggle() }
                        .appMenu(isPresented: $showOtherMethods, width: 260) {
                            [AppMenuSection(id: "methods", title: "Other ways to sign in", items: others.map { method in
                                AppMenuItem(id: method.methodID ?? method.label ?? "method",
                                            title: method.label ?? method.methodID ?? "Sign in") { choose(method) }
                            })]
                        }
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(width: theme.z(22))
        }
    }

    private var status: AccountStatus {
        // A failed or timed out sign-in stays on show until Close, so the header says so instead of spinning.
        switch flow?.phase {
        case .waiting, .finishing: return .working("Signing in")
        case .failed: return .warning("Sign-in failed")
        case .expired: return .warning("Sign-in timed out")
        case nil: break
        }
        if integration.needsAuth { return .warning("Sign in again") }
        return integration.isSignedIn ? .good("Signed in") : .off("Not signed in")
    }

    /// Methods with visible fields show their form first; others go straight to the browser.
    private func choose(_ method: OpenCodeIntegration.Method) {
        values = [:]
        if method.fields.contains(where: { $0.kind != .external && $0.isVisible(in: [:], fields: method.fields) }) {
            chosenMethodID = method.methodID
        } else {
            start(method)
        }
    }

    private func start(_ method: OpenCodeIntegration.Method) {
        code = ""
        Task {
            await model.startSignIn(integration, method: method, values: values)
            if model.flows[integration.id] != nil { chosenMethodID = nil }
        }
    }
}

/// Instructions while the browser step runs, with a code field when the provider shows a code to paste back.
struct SignInFlowView: View {
    @Environment(\.theme) private var theme
    let model: AccountsModel
    let integrationID: String
    let flow: SignInFlow
    @Binding var code: String

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(8)) {
            if !flow.attempt.instructions.isEmpty {
                Text(flow.attempt.instructions)
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .selectableText()
            }
            switch flow.phase {
            case .waiting, .finishing:
                if flow.attempt.mode == .code || flow.attempt.acceptsPaste {
                    HStack(spacing: theme.z(8)) {
                        InputField(flow.attempt.mode == .code ? "Code from the browser" : "Address from the browser, if it does not finish by itself",
                                   text: $code, monospaced: true)
                            .onSubmit(finish)
                        Button("Finish sign-in", action: finish)
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || flow.phase == .finishing)
                    }
                }
                HStack(spacing: theme.z(8)) {
                    if flow.attempt.mode == .auto {
                        Spinner(size: 11)
                        Text("Waiting for the browser")
                            .font(theme.font(size: 12))
                            .foregroundStyle(theme.textSecondary)
                    }
                    Spacer()
                    Button("Open the page again") { model.openBrowser(flow.attempt) }
                        .buttonStyle(SecondaryButtonStyle())
                    Button("Cancel") { Task { await model.cancelSignIn(integrationID) } }
                        .buttonStyle(SecondaryButtonStyle())
                }
            case .failed(let message):
                failure(message)
            case .expired:
                failure("The sign-in timed out.")
            }
        }
    }

    private func failure(_ message: String) -> some View {
        HStack(spacing: theme.z(8)) {
            Text(message)
                .font(theme.font(size: 12))
                .foregroundStyle(theme.danger)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Close") { Task { await model.cancelSignIn(integrationID) } }
                .buttonStyle(SecondaryButtonStyle())
        }
    }

    private func finish() {
        let text = code
        Task {
            await model.finishSignIn(integrationID, code: text)
            code = ""
        }
    }
}

// MARK: Cloud accounts

/// AWS Bedrock, Google Vertex and the Claude Agent login: credentials made outside Ensemble, linked by reference.
struct CloudAccountRow: View {
    @Environment(\.theme) private var theme
    let model: AccountsModel
    let integration: OpenCodeIntegration
    @State private var values: [String: String] = [:]
    @State private var expanded = false

    private var method: OpenCodeIntegration.Method? { integration.externalMethods.first }
    private var busy: Bool { model.isBusy(integration.id, .external) }

    var body: some View {
        AccountCard {
            AccountHeader(title: integration.name, subtitle: method.map(Self.subtitle(for:)), status: status) {
                if integration.isExternallyConnected {
                    Button("Disconnect") { Task { await model.disconnectExternal(integration) } }
                        .buttonStyle(SecondaryButtonStyle(foreground: theme.danger))
                        .disabled(busy)
                } else {
                    Button(expanded ? "Hide steps" : "Set up") { expanded.toggle() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            if expanded, !integration.isExternallyConnected, let method {
                SetupStepsView(steps: Self.steps(for: method))
                AccountFormFields(fields: method.fields, values: $values)
                Button("Connect") { Task { await model.connectExternal(integration, method: method, values: values) } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy)
            }
            AccountNoteText(note: model.note(integration.id, .external))
        }
    }

    private var status: AccountStatus {
        if integration.needsAuth { return .warning("Sign in again") }
        return integration.isExternallyConnected ? .good("Connected") : .off("Not connected")
    }

    static func subtitle(for method: OpenCodeIntegration.Method) -> String {
        switch method.methodID {
        case "aws-profile": "AWS profile (SSO or named profile)"
        case "google-adc": "Google Cloud credentials (gcloud)"
        case "claude-login": "The claude command's own sign-in"
        default: (method.label ?? "Existing credentials").replacingOccurrences(of: "Claude Code", with: "claude command")
        }
    }

    static func steps(for method: OpenCodeIntegration.Method) -> [SetupStep] {
        switch method.methodID {
        case "aws-profile":
            [.text("Sign in to AWS in Terminal (use your profile's name):"),
             .command("aws sso login --profile my-profile"),
             .text("Enter the profile name below and press Connect.")]
        case "google-adc":
            [.text("Sign in to Google Cloud in Terminal:"),
             .command("gcloud auth application-default login"),
             .text("Enter the project and location below and press Connect.")]
        case "claude-login":
            [.text("Sign in with the claude command in Terminal:"),
             .command("claude auth login"),
             .text("Press Connect to let OpenCode agents use that sign-in. The Claude row above is Ensemble's own Claude engine.")]
        default:
            [.text(subtitle(for: method))]
        }
    }
}

// MARK: Keys

/// A provider that takes a key: coding plans under subscriptions, and every provider in the API keys list.
struct KeyAccountRow: View {
    @Environment(\.theme) private var theme
    let model: AccountsModel
    let integration: OpenCodeIntegration
    /// Collapsed rows show the key field only after Add key is pressed (the API keys list has 330 of them).
    var collapsible = false
    /// Tighter card for long lists.
    var compact = false
    @State private var key = ""
    @State private var values: [String: String] = [:]
    @State private var open = false

    private var busy: Bool { model.isBusy(integration.id, .key) }
    private var storedKeys: [OpenCodeIntegration.Connection] { integration.connections(method: .key) }

    var body: some View {
        AccountCard(compact: compact) {
            AccountHeader(title: integration.name, subtitle: integration.id, status: status) {
                if collapsible && !open {
                    Button(storedKeys.isEmpty ? "Add key" : "Replace key") { open = true }
                        .buttonStyle(SecondaryButtonStyle())
                }
                if !storedKeys.isEmpty {
                    Button("Remove") { Task { await model.removeKey(integration) } }
                        .buttonStyle(SecondaryButtonStyle(foreground: theme.danger))
                        .disabled(busy)
                }
            }
            if !collapsible || open {
                AccountFormFields(fields: integration.keyMethod?.fields ?? [], values: $values)
                HStack(spacing: theme.z(8)) {
                    InputField(storedKeys.isEmpty ? (integration.keyMethod?.label ?? "Key") : "Replace key", text: $key,
                               secure: true, monospaced: true)
                        .onSubmit(save)
                    Button("Save", action: save)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                    if collapsible {
                        Button("Cancel") {
                            key = ""
                            open = false
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
            if let env = integration.environmentConnections.first?.environmentName {
                Text("Using \(env) from the environment.")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
            }
            if let needsAuth = storedKeys.first(where: \.needsAuth) {
                Text(needsAuth.statusMessage ?? "The key was rejected. Replace it.")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.warning)
            }
            AccountNoteText(note: model.note(integration.id, .key))
        }
    }

    private var status: AccountStatus {
        if storedKeys.contains(where: \.needsAuth) { return .warning("Key rejected") }
        return integration.hasKey ? .good("Connected") : .off("No key")
    }

    private func save() {
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        // A required field left empty sends nothing, so the key stays in the field until it can be sent.
        guard !model.keyFieldMissing(integration, values: values) else { return }
        key = ""
        Task {
            if await model.saveKey(integration, key: typed, values: values) { open = false }
        }
    }
}
