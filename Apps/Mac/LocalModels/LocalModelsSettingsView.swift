import SwiftUI
import AppKit
import EnsembleKit

/// Settings > Local models: Ollama and LM Studio on this Mac, what each one says right now, and its models with their
/// size, context, tool calling, picture support and whether they are loaded. While the page is on screen the runtimes
/// are asked again every 5 seconds, so a model loading or a runtime starting shows up by itself. Nothing here writes
/// to a runtime or to the engine's config.
struct LocalModelsSettingsView: View {
    let store: SessionStore
    /// This Mac's memory, for the hint on models that nearly fill it. Snapshots pass a fixed amount.
    var physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        Group {
            if let center = store.localModels {
                LocalModelsForm(center: center, engineModels: store.models, physicalMemory: physicalMemory)
                    .task(id: ObjectIdentifier(center)) { await poll(center) }
            } else {
                Form {
                    Section {
                        Text("This copy of Ensemble does not look for Ollama or LM Studio.")
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            }
        }
        .zoomedForm()
    }

    /// Asks the runtimes every 5 seconds while the page is on screen. The task ends when the page goes away.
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
                    await center.refresh(force: true)
                    checking = false
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(checking)
            .help("Ask Ollama and LM Studio for their models now")
        }
    }
}

/// The page's sections: one per runtime, or one that says none is installed.
private struct LocalModelsForm: View {
    let center: LocalModelsCenter
    let engineModels: [ModelInfo]
    let physicalMemory: UInt64
    @Environment(\.theme) private var theme

    var body: some View {
        Form {
            if center.statuses.isEmpty {
                Section {
                    HStack(spacing: theme.z(8)) {
                        Spinner(size: 10)
                        Text("Looking for Ollama and LM Studio")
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
        }
    }

    @ViewBuilder private func runtimeSection(_ status: LocalServerStatus) -> some View {
        let entries = center.entries(forServer: status.id, engineModels: engineModels)
        let chatModels = status.models.filter(\.isChatModel)
        // Running, with models, and the engine lists none of them yet: it looks every 30 seconds.
        let looking = status.isRunning && !chatModels.isEmpty && !entries.contains { $0.engine != nil }
        Section {
            LocalRuntimeStatusRow(status: status, center: center)
            if let problem = center.startProblems[status.id] {
                Text(problem)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if status.isRunning {
                if let sentence = LocalModelText.runtimeContextSentence(status) {
                    LocalWarningRow(text: sentence)
                }
                if chatModels.isEmpty {
                    LocalNoModelsRow(runtime: status.server.runtime)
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
                LocalModelSettingsRow(entry: entry, status: status, physicalMemory: physicalMemory, engineIsLooking: looking)
            }
        } header: {
            Text(status.server.name)
        }
    }
}

/// A runtime's state in one line, its address, and what can be done: Start, or where to get it.
private struct LocalRuntimeStatusRow: View {
    let status: LocalServerStatus
    let center: LocalModelsCenter
    @Environment(\.theme) private var theme

    private var runtime: LocalRuntime { status.server.runtime }

    var body: some View {
        HStack(spacing: theme.z(10)) {
            StatusDot(dotColor)
            VStack(alignment: .leading, spacing: theme.z(2)) {
                Text(LocalModelText.status(status))
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                detail
            }
            Spacer(minLength: theme.z(12))
            trailing
        }
        .accessibilityElement(children: .contain)
    }

    private var dotColor: Color {
        switch status.state {
        case .running: theme.success
        case .otherProgram, .addressNotAllowed: theme.warning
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
        case .notRunning where status.server.isOnThisMac && center.startMethod(for: status.id) == nil:
            Text(runtime.manualStart)
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        default:
            Text(LocalModelText.address(status.server))
                .font(theme.font(size: 11.5, design: .monospaced))
                .foregroundStyle(theme.textTertiary)
                .selectableText()
        }
    }

    @ViewBuilder private var trailing: some View {
        if center.starting.contains(status.id) {
            HStack(spacing: theme.z(6)) {
                Spinner(size: 10)
                Text("Starting")
                    .foregroundStyle(theme.textSecondary)
            }
        } else if status.state == .notRunning, center.startMethod(for: status.id) != nil {
            Button("Start \(status.server.name)") {
                Task { await center.start(status.id) }
            }
        } else if status.state == .notInstalled, let page = runtime.downloadPage, let site = LocalModelText.downloadSite(runtime) {
            Button("Open \(site)") { NSWorkspace.shared.open(page) }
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

/// A running runtime with no models: how to get one.
private struct LocalNoModelsRow: View {
    let runtime: LocalRuntime
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            Text(LocalModelText.noModelsSentence(runtime))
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
/// working well: why sessions cannot use it, a context that is too small, a size close to this Mac's memory.
private struct LocalModelSettingsRow: View {
    let entry: LocalModelEntry
    let status: LocalServerStatus
    let physicalMemory: UInt64
    /// The section says the engine is still looking, so a row does not say it again.
    let engineIsLooking: Bool
    @Environment(\.theme) private var theme

    private var shownProblem: LocalModelProblem? {
        engineIsLooking && entry.problem == .notListedByEngine ? nil : entry.problem
    }

    private var greyed: Bool { shownProblem != nil }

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
        .accessibilityElement(children: .combine)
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
        let problem = LocalModelText.problemSentence(shownProblem, runtime: status.server.name)
        let contextSentence = entry.runtime.flatMap { LocalModelText.modelContextSentence($0, in: status) }
        let memory = entry.runtime.flatMap { model in
            model.runsElsewhere ? nil : LocalModelText.memoryHint(sizeBytes: model.sizeBytes, physicalMemory: physicalMemory)
        }
        if problem != nil || contextSentence != nil || memory != nil {
            VStack(alignment: .leading, spacing: theme.z(2)) {
                if let problem {
                    Text(problem)
                        .foregroundStyle(theme.textTertiary)
                }
                if let contextSentence {
                    Text(contextSentence)
                        .foregroundStyle(theme.warning)
                }
                if let memory {
                    Text(memory)
                        .foregroundStyle(theme.warning)
                }
            }
            .font(theme.font(size: 11.5))
            .fixedSize(horizontal: false, vertical: true)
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
