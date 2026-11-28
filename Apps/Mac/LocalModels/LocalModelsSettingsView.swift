import SwiftUI
import AppKit
import EnsembleKit

/// Settings > Local models: Ollama and LM Studio on this Mac, other runtimes found on their usual ports, and servers
/// the user added, each with what it says right now and its models with their size, context, tool calling, picture
/// support and whether they are loaded. While the page is on screen the servers are asked again every 5 seconds, so a
/// model loading or a runtime starting shows up by itself.
///
/// Nothing here writes on its own. Each button that does says what it writes: an entry in OpenCode's config file
/// (with the file's path in its help), one test request to a model, or a copy of an Ollama model.
struct LocalModelsSettingsView: View {
    let store: SessionStore
    /// This Mac's memory, for the hint on models that nearly fill it. Snapshots pass a fixed amount.
    var physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    /// What the form that adds a server starts with. Snapshots fill it in.
    var addAddress = ""
    var addName = ""
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        Group {
            if let center = store.localModels {
                LocalModelsForm(center: center, engineModels: store.models, physicalMemory: physicalMemory,
                                addAddress: addAddress, addName: addName)
                    .task(id: ObjectIdentifier(center)) { await poll(center) }
            } else {
                Form {
                    Section {
                        Text("This copy of Ensemble does not look for local models.")
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            }
        }
        .zoomedForm()
    }

    /// Asks the servers every 5 seconds while the page is on screen. The task ends when the page goes away.
    private func poll(_ center: LocalModelsCenter) async {
        guard !isSnapshot else { return }
        while !Task.isCancelled {
            await center.refresh(force: true)
            try? await Task.sleep(for: .seconds(5))
        }
    }
}

/// "Check again", next to the page title. A spinner shows while the check it started runs; the page's own checks every
/// 5 seconds show none.
struct LocalModelsCheckButton: View {
    let center: LocalModelsCenter
    @Environment(\.theme) private var theme
    @State private var checking = false

    var body: some View {
        HStack(spacing: theme.z(8)) {
            if checking { Spinner(size: 10) }
            Button("Check again") {
                checking = true
                Task {
                    await center.refresh(force: true, lookForOthers: true)
                    checking = false
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(checking)
            .help("Ask the local servers for their models now, and look for other runtimes on their usual ports")
        }
    }
}

/// The page's sections: one per server, or one that says nothing is installed, then the form that adds a server.
private struct LocalModelsForm: View {
    let center: LocalModelsCenter
    let engineModels: [ModelInfo]
    let physicalMemory: UInt64
    let addAddress: String
    let addName: String
    @Environment(\.theme) private var theme

    var body: some View {
        Form {
            if center.statuses.isEmpty {
                Section {
                    HStack(spacing: theme.z(8)) {
                        Spinner(size: 10)
                        Text("Looking for local models")
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            } else if center.statuses.allSatisfy({ $0.state == .notInstalled }) {
                Section {
                    ForEach(center.statuses) { status in
                        LocalRuntimeDownloadRow(runtime: status.server.runtime)
                    }
                } header: {
                    Text("No program that runs models is installed")
                } footer: {
                    Text("Install Ollama or LM Studio and open it. Its models then show here and under On this Mac in the model picker.")
                }
            } else {
                ForEach(center.statuses) { status in
                    runtimeSection(status)
                }
            }
            LocalAddServerSection(center: center, address: addAddress, name: addName)
        }
    }

    @ViewBuilder private func runtimeSection(_ status: LocalServerStatus) -> some View {
        let entries = center.entries(forServer: status.id, engineModels: engineModels)
        let chatModels = status.models.filter(\.isChatModel)
        let registered = LocalRuntime.isRegisteredByEnsemble(providerID: status.id)
        // Running, with models, and the engine lists none of them yet: it looks every 30 seconds. Only for the runtimes
        // it finds by itself; a server in OpenCode's config is read again as soon as the file changes.
        let looking = !registered && status.isRunning && !chatModels.isEmpty && !entries.contains { $0.engine != nil }
        Section {
            LocalRuntimeStatusRow(status: status, center: center, engineModels: engineModels)
            // A runtime that answers since (it came up after the wait, or was opened by hand) has no start problem.
            if !status.isRunning, let problem = center.startProblems[status.id] {
                Text(problem)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = center.notices[status.id] {
                LocalNoticeView(notice: notice)
            }
            if center.entryIsOutOfDate(status.id, engineModels: engineModels) {
                LocalOutOfDateRow(status: status, center: center)
            }
            if status.isRunning {
                if let sentence = LocalModelText.runtimeContextSentence(status) {
                    LocalWarningRow(text: sentence)
                }
                if chatModels.isEmpty {
                    LocalNoModelsRow(runtime: status.server.runtime, hasOtherModels: !status.models.isEmpty)
                } else if looking {
                    HStack(spacing: theme.z(8)) {
                        Spinner(size: 10)
                        VStack(alignment: .leading, spacing: theme.z(2)) {
                            Text("Looking for models")
                                .foregroundStyle(theme.textPrimary)
                            Text("The engine looks for \(status.server.name)'s models every 30 seconds. They can be picked once it lists them.")
                                .font(theme.font(size: 11.5))
                                .foregroundStyle(theme.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            ForEach(entries) { entry in
                LocalModelSettingsRow(entry: entry, status: status, center: center, physicalMemory: physicalMemory, engineIsLooking: looking)
            }
        } header: {
            Text(status.server.name)
        }
    }
}

/// A server's state in one line, its address, and what can be done: Start, add it to OpenCode's config, remove it, or
/// where to get it.
private struct LocalRuntimeStatusRow: View {
    let status: LocalServerStatus
    let center: LocalModelsCenter
    let engineModels: [ModelInfo]
    @Environment(\.theme) private var theme

    private var runtime: LocalRuntime { status.server.runtime }

    var body: some View {
        // In a row too narrow for the buttons beside the status (a narrow window at a large zoom), the buttons go under
        // it instead of past the card's edge.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.z(10)) {
                StatusDot(dotColor)
                statusColumn
                    // The width the status keeps beside the buttons before they move under it.
                    .frame(idealWidth: theme.z(120), alignment: .leading)
                Spacer(minLength: theme.z(12))
                trailing(below: false)
            }
            VStack(alignment: .trailing, spacing: theme.z(8)) {
                HStack(spacing: theme.z(10)) {
                    StatusDot(dotColor)
                    statusColumn
                    Spacer(minLength: 0)
                }
                trailing(below: true)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var statusColumn: some View {
        VStack(alignment: .leading, spacing: theme.z(2)) {
            Text(LocalModelText.status(status))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            detail
            if status.server.origin == .detected, center.canAddToEngine(status.id) {
                Text(LocalModelText.foundSentence)
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var dotColor: Color {
        switch status.state {
        case .running: theme.success
        case .otherProgram, .addressNotAllowed, .needsKey, .blockedByTransportSecurity: theme.warning
        case .notRunning, .notInstalled: theme.textTertiary.opacity(0.55)
        }
    }

    @ViewBuilder private var detail: some View {
        switch status.state {
        case .notInstalled:
            if let site = LocalModelText.downloadSite(runtime) {
                Text("Get it from \(site)")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
            }
        case .notRunning where status.server.isOnThisMac && status.server.origin != .added && center.startMethod(for: status.id) == nil:
            Text(runtime.manualStart)
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        default:
            HStack(spacing: theme.z(6)) {
                Text(LocalModelText.address(status.server))
                    .font(theme.font(size: 11.5, design: .monospaced))
                    .foregroundStyle(theme.textTertiary)
                    .selectableText()
                // A server the user added says what answered there when that is not in its name.
                if status.server.origin == .added, status.server.name != runtime.name {
                    Text(runtime.name)
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// `below`: under the status, where the two add buttons go one above the other when they do not fit side by side.
    @ViewBuilder private func trailing(below: Bool) -> some View {
        if center.starting.contains(status.id) {
            LocalWorkingLabel(text: "Starting")
        } else if center.working.contains(status.id) {
            LocalWorkingLabel(text: "Writing OpenCode's config")
        } else if center.canAddToEngine(status.id, engineModels: engineModels) {
            if below {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: theme.z(8)) { addButtons }
                        .fixedSize()
                    VStack(alignment: .trailing, spacing: theme.z(6)) { addButtons }
                        .fixedSize()
                }
            } else {
                HStack(spacing: theme.z(8)) { addButtons }
                    // The labels stay whole; the status and address beside them wrap instead.
                    .fixedSize()
            }
        } else if status.server.origin == .added {
            // A server whose entry could not be written has nothing in OpenCode's config to remove.
            let hasEntry = center.hasEngineEntry(status.id, engineModels: engineModels)
            Button(hasEntry ? "Remove from OpenCode's config" : "Remove from this page") {
                center.removeServer(status.id)
            }
            .help(LocalModelText.removeHelp(configPath: center.configFilePath, hasEntry: hasEntry))
        } else if status.state == .notRunning, center.startMethod(for: status.id) != nil {
            Button("Start \(status.server.name)") {
                Task { await center.start(status.id) }
            }
        } else if status.state == .notInstalled, let page = runtime.downloadPage, let site = LocalModelText.downloadSite(runtime) {
            Button("Open \(site)") { NSWorkspace.shared.open(page) }
        }
    }

    @ViewBuilder private var addButtons: some View {
        // An added server whose entry is missing can also be forgotten; it has nothing in the config to remove.
        if status.server.origin == .added {
            Button("Remove from this page") {
                center.removeServer(status.id)
            }
            .help(LocalModelText.removeHelp(configPath: center.configFilePath, hasEntry: false))
        }
        Button("Add to OpenCode's config") {
            Task { await center.addToEngine(status.id, engineModels: engineModels) }
        }
        .buttonStyle(PrimaryButtonStyle())
        .help(LocalModelText.addHelp(configPath: center.configFilePath))
    }
}

/// An added server whose entry in OpenCode's config no longer lists what it serves, with the button that writes it
/// again.
private struct LocalOutOfDateRow: View {
    let status: LocalServerStatus
    let center: LocalModelsCenter
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: theme.z(10)) {
            LocalWarningRow(text: LocalModelText.outOfDateSentence(status.server))
            Spacer(minLength: theme.z(12))
            Button("Update OpenCode's config") {
                center.updateEngineEntry(status.id)
            }
            .help(LocalModelText.updateHelp(configPath: center.configFilePath))
        }
    }
}

/// What an action did: a line in the success colour, or what went wrong, and for a config file Ensemble could not
/// change, the entry to paste with a Copy button.
private struct LocalNoticeView: View {
    let notice: LocalNotice
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            HStack(alignment: .firstTextBaseline, spacing: theme.z(8)) {
                Image(systemName: notice.tone == .done ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(theme.font(size: 11))
                    .foregroundStyle(notice.tone == .done ? theme.success : theme.warning)
                Text(notice.text)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let snippet = notice.snippet {
                LocalSnippetView(text: snippet)
            }
        }
    }
}

/// Several lines of JSON to paste by hand, with a Copy button.
private struct LocalSnippetView: View {
    let text: String
    @Environment(\.theme) private var theme
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: theme.z(8)) {
            Text(text)
                .font(theme.font(size: 11.5, design: .monospaced))
                .foregroundStyle(theme.textPrimary)
                .selectableText()
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button(copied ? "Copied" : "Copy") {
                copyToPasteboard(text)
                copied = true
            }
            .buttonStyle(SecondaryButtonStyle())
            .help("Copy this entry to paste it under \"providers\"")
        }
        .padding(.horizontal, theme.z(10))
        .padding(.vertical, theme.z(8))
        .background(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).fill(theme.codeBackground))
        // A new entry in the same place has not been copied yet.
        .onChange(of: text) { copied = false }
    }
}

/// A spinner and what runs.
private struct LocalWorkingLabel: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(6)) {
            Spinner(size: 10)
            Text(text)
                .foregroundStyle(theme.textSecondary)
        }
    }
}

/// A runtime that is not installed, with where to get it (the page's state when none is).
private struct LocalRuntimeDownloadRow: View {
    let runtime: LocalRuntime
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(10)) {
            StatusDot(theme.textTertiary.opacity(0.55))
            VStack(alignment: .leading, spacing: theme.z(2)) {
                Text(runtime.name)
                    .foregroundStyle(theme.textPrimary)
                Text("Not installed")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
            }
            Spacer(minLength: theme.z(12))
            if let page = runtime.downloadPage, let site = LocalModelText.downloadSite(runtime) {
                Button("Open \(site)") { NSWorkspace.shared.open(page) }
            }
        }
    }
}

/// A sentence in the warning colour with its sign: the runtime runs models with too small a context.
private struct LocalWarningRow: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.z(8)) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(theme.font(size: 11))
                .foregroundStyle(theme.warning)
            Text(text)
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A running runtime with no chat models: how to get one. Models it has that cannot hold a conversation (an
/// embedding model) are listed below this row.
private struct LocalNoModelsRow: View {
    let runtime: LocalRuntime
    let hasOtherModels: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            Text(LocalModelText.noModelsSentence(runtime, hasOtherModels: hasOtherModels))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let command = LocalModelText.noModelsCommand(runtime) {
                TerminalCommandView(command: command)
            }
        }
        .padding(.vertical, theme.z(2))
    }
}

/// One model: name, facts and labels on the left, its context on the right, and below them whatever keeps it from
/// working well (why sessions cannot use it, a context that is too small or unknown, a size close to this Mac's
/// memory), what a test or a copy found, and the buttons that test its tool calling or make a copy with a larger context.
private struct LocalModelSettingsRow: View {
    let entry: LocalModelEntry
    let status: LocalServerStatus
    let center: LocalModelsCenter
    let physicalMemory: UInt64
    /// The section says the engine is still looking, so a row does not say it again.
    let engineIsLooking: Bool
    @Environment(\.theme) private var theme
    /// The action this row started, for the label while it runs: a tool test and a copy both hold the model's key in
    /// `working`. Nil for one started before the row appeared.
    @State private var runningAction: RowAction?

    private enum RowAction { case toolTest, copy }

    private var shownProblem: LocalModelProblem? {
        engineIsLooking && entry.problem == .notListedByEngine ? nil : entry.problem
    }

    private var greyed: Bool { shownProblem != nil }
    private var key: String { ModelBilling.key(for: entry.ref) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.z(12)) {
            VStack(alignment: .leading, spacing: theme.z(4)) {
                Text(entry.name)
                    .foregroundStyle(greyed ? theme.textTertiary : theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let model = entry.runtime {
                    HStack(spacing: theme.z(6)) {
                        if let facts = LocalModelText.facts(model) {
                            Text(facts)
                                .font(theme.font(size: 11.5))
                                .foregroundStyle(theme.textTertiary)
                                .lineLimit(1)
                        }
                        labels(model)
                    }
                }
                sentences
                if let model = entry.runtime { actions(model) }
            }
            Spacer(minLength: theme.z(12))
            if let context {
                Text(context)
                    .font(theme.font(size: 12))
                    .foregroundStyle(greyed ? theme.textTertiary : theme.textSecondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, theme.z(2))
        .accessibilityElement(children: .contain)
    }

    /// Running context if the runtime says, else trained; for a model only the engine lists, the engine's number.
    private var context: String? {
        if let model = entry.runtime { return LocalModelText.context(model) }
        return entry.engine?.contextLimit.map(LocalModelText.tokens)
    }

    @ViewBuilder private func labels(_ model: LocalModel) -> some View {
        switch model.tools {
        case .yes: LocalLabel("Tool calling")
        case .no: LocalLabel("No tool calling", quiet: true)
        case .unknown: EmptyView()
        }
        if model.vision == .yes { LocalLabel("Reads pictures") }
        if model.loaded { LocalLabel("Loaded") }
        if model.runsElsewhere { LocalLabel("Runs on \(status.server.name)'s servers") }
    }

    @ViewBuilder private var sentences: some View {
        let problem = LocalModelText.problemSentence(shownProblem, runtime: status.server.name, remembered: entry.runtime == nil)
        let contextSentence = entry.runtime.flatMap { LocalModelText.modelContextSentence($0, in: status) }
        let unknownContext = entry.runtime.flatMap { model -> String? in
            guard LocalRuntime.isRegisteredByEnsemble(providerID: status.id), model.isChatModel,
                  LocalModelText.shownContext(model) == nil else { return nil }
            return LocalModelText.unknownContextSentence
        }
        // Only a model that loads on this Mac is compared with this Mac's memory (not one on a server added by address).
        let memory = entry.runtime.flatMap { model in
            model.runsElsewhere || !status.server.isOnThisMac ? nil
                : LocalModelText.memoryHint(sizeBytes: model.sizeBytes, physicalMemory: physicalMemory)
        }
        let tested = center.serverStore.toolTest(serverID: entry.ref.providerID, modelID: entry.ref.id).map(LocalModelText.toolTestLine)
        let notice = center.notices[key]
        if problem != nil || contextSentence != nil || unknownContext != nil || memory != nil || (tested != nil && notice == nil) {
            VStack(alignment: .leading, spacing: theme.z(2)) {
                if let problem {
                    Text(problem)
                        .foregroundStyle(theme.textTertiary)
                }
                if let contextSentence {
                    Text(contextSentence)
                        .foregroundStyle(theme.warning)
                }
                if let unknownContext {
                    Text(unknownContext)
                        .foregroundStyle(theme.textTertiary)
                }
                if let memory {
                    Text(memory)
                        .foregroundStyle(theme.warning)
                }
                // The notice of a test that just ran says the same, and more at once.
                if let tested, notice == nil {
                    Text(tested)
                        .foregroundStyle(theme.textTertiary)
                }
            }
            .font(theme.font(size: 11.5))
            .fixedSize(horizontal: false, vertical: true)
        }
        if let notice {
            LocalNoticeView(notice: notice)
        }
    }

    /// Testing tool calling, for a model whose server does not say, and a copy with a larger context, for an Ollama
    /// model that runs with too little.
    @ViewBuilder private func actions(_ model: LocalModel) -> some View {
        let tested = center.serverStore.toolTest(serverID: model.serverID, modelID: model.modelID) != nil
        let canTest = status.isRunning && model.isChatModel && (model.tools == .unknown || tested)
        let canCopy = center.offersLongerContextCopy(of: model)
        if center.working.contains(key) {
            let copying = runningAction.map { $0 == .copy } ?? canCopy
            LocalWorkingLabel(text: copying ? "Asking Ollama for the copy" : "Testing tool calling. The model may take a while to load.")
                .font(theme.font(size: 12))
        } else if canTest || canCopy {
            HStack(spacing: theme.z(8)) {
                if canTest {
                    Button(tested ? "Test tool calling again" : "Test tool calling") {
                        Task {
                            runningAction = .toolTest
                            await center.testToolCalling(model.ref)
                            runningAction = nil
                        }
                    }
                    .help(LocalModelText.toolTestHelp(status.server))
                }
                if canCopy {
                    Button(LocalModelText.copyButton) {
                        Task {
                            runningAction = .copy
                            await center.makeLongerContextCopy(of: model.ref)
                            runningAction = nil
                        }
                    }
                    .help(LocalModelText.copyHelp(model))
                }
            }
            .padding(.top, theme.z(2))
        }
    }
}

/// A small label on a model row: "Tool calling", "Reads pictures", "Loaded".
private struct LocalLabel: View {
    let text: String
    let quiet: Bool
    @Environment(\.theme) private var theme

    init(_ text: String, quiet: Bool = false) {
        self.text = text
        self.quiet = quiet
    }

    var body: some View {
        Text(text)
            .font(theme.font(size: 10.5, weight: .medium))
            .foregroundStyle(quiet ? theme.textTertiary : theme.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, theme.z(6))
            .frame(height: theme.z(17))
            .background(Capsule().fill(theme.raisedFill))
            .fixedSize()
    }
}

/// "Add a server": an address and a name, and the button that asks the server for its models and writes its entry
/// into OpenCode's config.
private struct LocalAddServerSection: View {
    let center: LocalModelsCenter
    @State private var address: String
    @State private var name: String
    @Environment(\.theme) private var theme

    init(center: LocalModelsCenter, address: String, name: String) {
        self.center = center
        _address = State(initialValue: address)
        _name = State(initialValue: name)
    }

    private var working: Bool { center.working.contains(LocalModelsCenter.addKey) }

    var body: some View {
        Section {
            LabeledContent {
                InputField("http://192.168.1.20:8080", text: $address, monospaced: true)
                    .frame(maxWidth: theme.z(320))
            } label: {
                Text("Address")
            }
            LabeledContent {
                InputField("Studio Mac", text: $name)
                    .frame(maxWidth: theme.z(320))
            } label: {
                Text("Name")
            }
            HStack(alignment: .center, spacing: theme.z(10)) {
                if working {
                    LocalWorkingLabel(text: "Asking the server for its models")
                } else if let notice = center.notices[LocalModelsCenter.addKey] {
                    LocalNoticeView(notice: notice)
                }
                Spacer(minLength: theme.z(12))
                Button("Add to OpenCode's config") {
                    Task {
                        if await center.addServer(address: address, name: name) != nil {
                            address = ""
                            name = ""
                        }
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(working || address.trimmingCharacters(in: .whitespaces).isEmpty)
                .help(LocalModelText.addServerHelp(configPath: center.configFilePath))
            }
            // local-servers.json could not be written: the added servers and tool tests are gone after a relaunch. Not
            // said twice when the form's own notice already says it.
            if let problem = center.serverStore.saveError,
               center.notices[LocalModelsCenter.addKey]?.text.contains(problem) != true {
                Text(problem)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Add a server")
        } footer: {
            VStack(alignment: .leading, spacing: theme.z(6)) {
                Text(LocalModelText.addServerFooter)
                Text(LocalModelText.lookedForSentence)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
