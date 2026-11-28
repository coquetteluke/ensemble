import SwiftUI
import AppKit
import Observation
import EnsembleKit

/// Remembers how the user pays for each model (`ModelAccessOption.id` by `ModelChoice.id`). Ids only, never a key.
/// Previews and snapshots keep it in memory, so a pick there never changes how the real app pays.
@MainActor
enum ModelAccessMemory {
    private static let prefix = "modelPicker.access."
    private static let defaults: UserDefaults = AppEngine.usePreview ? InMemoryDefaults() : UserDefaults.standard

    static func remembered(_ choiceID: String) -> String? {
        defaults.string(forKey: prefix + choiceID)
    }

    static func remember(_ optionID: String, for choiceID: String) {
        defaults.set(optionID, forKey: prefix + choiceID)
    }
}

/// OpenCode's sign-in state by provider, for the picker's "sign-in or key" options. Loaded when the picker opens.
@MainActor @Observable
final class ModelPickerAccess {
    static let shared = ModelPickerAccess()
    private(set) var providers: [String: ModelProviderAccess] = [:]
    @ObservationIgnored private var loaded: Date?

    func load(store: SessionStore, force: Bool = false) async {
        if !force, let loaded, Date().timeIntervalSince(loaded) < 30 { return }
        guard let openCode = Self.openCode(store) else { return }
        loaded = Date()
        if let fresh = try? await openCode.modelProviderAccess() { providers = fresh }
    }

    static func openCode(_ store: SessionStore) -> OpenCodeClient? {
        (store.engine as? EngineRouter)?.engine(OpenCodeClient.self) ?? store.engine as? OpenCodeClient
    }
}

/// The composer's model picker, laid out like the reference app's model menu: the newest models of the session's
/// maker at the top (keys 1 to 9 pick them), that maker's Older models, a folder for every other maker, then Effort
/// and Fast mode. Picking a model that runs on a subscription and on an API key asks which, remembers the answer, and
/// asks for the key right there when none is saved yet. The "Pay with" row under the list always shows the current
/// model's ways and switches between them. Search looks through every folder.
///
/// Models on this Mac are grouped by the program that runs them, with what that program says: a stopped runtime greys
/// its models out and offers to start it, a model without tool calling is greyed out, and a small context is a
/// warning. Any model that cannot do the job (`ModelFit`) is marked the same way.
struct ModelPickerView: View {
    /// What the picker can do besides picking: pay options, key entry, effort and fast mode. Nil in the schedule
    /// editor, where a pick only sets the model.
    struct SessionContext {
        let store: SessionStore
        let session: SessionModel?
    }

    let models: [ModelInfo]
    let billing: [String: ModelBilling]?
    let current: ModelRef?
    let context: SessionContext?
    /// The store whose local runtimes and fit rules mark the rows when `context` has none (the new session page, where
    /// the job is a new agent session). Nil leaves the rows unmarked, as in the schedule editor.
    let notesStore: SessionStore?
    let onPick: (ModelRef) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @FocusState private var searchFocused: Bool
    @State private var query: String
    /// Open folders by maker id; "older:<maker id>" for a maker's Older models.
    @State private var open: Set<String>
    /// The model whose pay options are shown under it.
    @State private var optionsFor: String?
    /// The option whose key is being entered, with its model.
    @State private var keyEntry: KeyEntry?
    @State private var keyText = ""
    @State private var keyBusy = false
    @State private var keyProblem: String?
    @State private var access = ModelPickerAccess.shared
    @State private var showEffort = false

    struct KeyEntry: Equatable {
        var choiceID: String
        var option: ModelAccessOption
    }

    init(models: [ModelInfo], billing: [String: ModelBilling]?, current: ModelRef?, context: SessionContext?,
         notesStore: SessionStore? = nil, initialQuery: String = "", initialOpen: Set<String> = [], initialOptionsFor: String? = nil,
         initialKeyEntry: KeyEntry? = nil, onPick: @escaping (ModelRef) -> Void) {
        self.models = models
        self.billing = billing
        self.current = current
        self.context = context
        self.notesStore = notesStore
        self.onPick = onPick
        _query = State(initialValue: initialQuery)
        _open = State(initialValue: initialOpen)
        _optionsFor = State(initialValue: initialOptionsFor)
        _keyEntry = State(initialValue: initialKeyEntry)
    }

    var body: some View {
        let folders = ModelCatalog.folders(models, billing: billing)
        let top = ModelCatalog.topFolder(for: current, in: folders)
        VStack(alignment: .leading, spacing: 0) {
            // Do not auto-focus on appear so 1 to 9 shortcuts work immediately; once focused, digits type into search.
            InputField("Search models", text: $query, icon: "magnifyingglass", height: 28)
                .focused($searchFocused)
                .padding(theme.z(8))
            AdaptiveScroll(.vertical) {
                VStack(alignment: .leading, spacing: theme.z(1)) {
                    if searching {
                        results(ModelCatalog.search(query, in: folders), folders: folders)
                    } else if let top {
                        sectionTitle(top.maker.name)
                        ForEach(Array(top.current.enumerated()), id: \.element.id) { index, choice in
                            modelRow(choice, shortcut: index < 9 ? index + 1 : nil)
                        }
                        olderRow(top, indent: 0)
                        let others = folders.filter { $0.id != top.id }
                        if !others.isEmpty {
                            divider
                            ForEach(others) { folder in
                                folderRow(folder)
                            }
                        }
                    } else {
                        Text(models.isEmpty ? "No models. Set up an account in Settings > Accounts, or start Ollama or LM Studio." : "No models")
                            .font(theme.font(size: 12.5))
                            .foregroundStyle(theme.textTertiary)
                            .padding(theme.z(10))
                    }
                }
                .padding(.horizontal, theme.z(6))
                .padding(.bottom, theme.z(6))
            }
            .frame(maxHeight: theme.z(430))
            footer(folders)
        }
        .frame(width: theme.z(320))
        .fixedSize(horizontal: false, vertical: true)
        .background(theme.popover)
        .task {
            guard !isSnapshot, let store = context?.store else { return }
            await access.load(store: store)
        }
        .task {
            // A plan change or an engine update can bring other models: read the list again if it is a few minutes old.
            guard !isSnapshot, let store = markingStore else { return }
            await store.refreshModelsIfStale()
        }
        .task {
            // What Ollama and LM Studio say now: started, stopped, models pulled (no more than every 30 seconds).
            guard !isSnapshot, let center = markingStore?.localModels else { return }
            await center.refresh()
        }
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The store that marks rows: the session's, else `notesStore`.
    private var markingStore: SessionStore? { context?.store ?? notesStore }

    /// Width of the "..." column at the end of model rows.
    static let payColumn: CGFloat = 24
    /// Space from the end of a row to the number column: the row's padding, the gap and the "..." column. Counts and
    /// option checks end on the same line as the numbers.
    static let trailingColumn: CGFloat = 8 + 2 + payColumn

    // MARK: Sections

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(theme.font(size: 11, weight: .semibold))
            .foregroundStyle(theme.textTertiary)
            .padding(.horizontal, theme.z(10))
            .padding(.top, theme.z(4))
            .padding(.bottom, theme.z(3))
    }

    private var divider: some View {
        HLine(color: theme.border)
            .padding(.vertical, theme.z(5))
            .padding(.horizontal, theme.z(6))
    }

    @ViewBuilder private func results(_ found: [ModelChoice], folders: [ModelFolder]) -> some View {
        if found.isEmpty {
            Text("No matches")
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.textTertiary)
                .padding(theme.z(10))
        } else {
            ForEach(folders.filter { folder in found.contains { $0.maker == folder.maker } }) { folder in
                sectionTitle(folder.maker.name)
                ForEach(found.filter { $0.maker == folder.maker }) { choice in
                    modelRow(choice, shortcut: nil)
                }
            }
        }
    }

    /// A maker's folder: its newest models, then its Older models, shown when open.
    @ViewBuilder private func folderRow(_ folder: ModelFolder) -> some View {
        let isOpen = open.contains(folder.id)
        let holdsCurrent = current.map { ref in folder.all.contains { $0.contains(ref) } } ?? false
        disclosureRow(title: folder.maker.name, symbol: "folder", count: folder.all.count, isOpen: isOpen, indent: 0,
                      holdsCurrent: holdsCurrent && !isOpen) {
            toggle(folder.id)
        }
        if isOpen {
            VStack(alignment: .leading, spacing: theme.z(1)) {
                if folder.maker == .local {
                    localRows(folder)
                } else {
                    ForEach(folder.current) { choice in
                        modelRow(choice, shortcut: nil)
                    }
                    olderRow(folder, indent: 1)
                }
            }
            .padding(.leading, theme.z(14))
        }
    }

    /// "On this Mac": a group per runtime, each under its name, with a Start row while the runtime is installed and
    /// not running.
    @ViewBuilder private func localRows(_ folder: ModelFolder) -> some View {
        ForEach(ModelCatalog.localGroups(folder)) { group in
            sectionTitle(group.name)
            if let center = markingStore?.localModels {
                startRow(group, center: center)
            }
            ForEach(group.choices) { choice in
                modelRow(choice, shortcut: nil)
            }
        }
    }

    /// "Start Ollama" for a runtime that is installed and not running, a spinner while it starts, and why the last
    /// start did not work. When Ensemble cannot start it, what to do instead.
    @ViewBuilder private func startRow(_ group: LocalModelGroup, center: LocalModelsCenter) -> some View {
        if let status = center.status(for: group.id), status.state == .notRunning {
            let name = status.server.name
            if center.starting.contains(group.id) {
                HStack(spacing: theme.z(8)) {
                    Spinner(size: 10)
                        .frame(width: theme.z(12))
                    Text("Starting \(name)")
                        .font(theme.font(size: 13))
                        .foregroundStyle(theme.textSecondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, theme.z(10))
                .frame(height: theme.z(30))
            } else if center.startMethod(for: group.id) != nil {
                Button {
                    Task { await center.start(group.id) }
                } label: {
                    HStack(spacing: theme.z(8)) {
                        Image(systemName: "play.fill")
                            .font(theme.font(size: 10))
                            .foregroundStyle(theme.textSecondary)
                            .frame(width: theme.z(12))
                        Text("Start \(name)")
                            .font(theme.font(size: 13))
                            .foregroundStyle(theme.textPrimary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, theme.z(10))
                    .frame(height: theme.z(30))
                }
                .buttonStyle(RowButtonStyle(raised: true))
            } else {
                Text(status.server.runtime.manualStart)
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.z(10))
                    .padding(.vertical, theme.z(4))
            }
            if let problem = center.startProblems[group.id] {
                Text(problem)
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.z(10))
                    .padding(.bottom, theme.z(4))
            }
        }
    }

    @ViewBuilder private func olderRow(_ folder: ModelFolder, indent: Int) -> some View {
        if !folder.older.isEmpty {
            let key = "older:\(folder.id)"
            let isOpen = open.contains(key)
            disclosureRow(title: "Older models", symbol: nil, count: folder.older.count, isOpen: isOpen, indent: indent) {
                toggle(key)
            }
            if isOpen {
                VStack(alignment: .leading, spacing: theme.z(1)) {
                    ForEach(folder.older) { choice in
                        modelRow(choice, shortcut: nil)
                    }
                }
                .padding(.leading, theme.z(14))
            }
        }
    }

    /// `holdsCurrent` marks a closed folder that has the current model inside, so it can be found.
    private func disclosureRow(title: String, symbol: String?, count: Int, isOpen: Bool, indent: Int,
                               holdsCurrent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: theme.z(8)) {
                Image(systemName: "chevron.right")
                    .font(theme.font(size: 9, weight: .bold))
                    .foregroundStyle(theme.textTertiary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: theme.z(10))
                if let symbol {
                    Image(systemName: symbol)
                        .font(theme.font(size: 12))
                        .foregroundStyle(theme.textSecondary)
                }
                Text(title)
                    .font(theme.font(size: 13))
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: theme.z(8))
                if holdsCurrent {
                    Image(systemName: "checkmark")
                        .font(theme.font(size: 11, weight: .semibold))
                        .foregroundStyle(theme.accent)
                }
                Text("\(count)")
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                    .monospacedDigit()
            }
            .padding(.leading, theme.z(10))
            .padding(.trailing, theme.z(Self.trailingColumn))
            .frame(height: theme.z(30))
        }
        .buttonStyle(RowButtonStyle(raised: true))
        .accessibilityLabel(title)
        .accessibilityValue((isOpen ? "Open, \(count) models" : "Closed, \(count) models") + (holdsCurrent ? ", has the current model" : ""))
    }

    private func toggle(_ key: String) {
        if open.contains(key) { open.remove(key) } else { open.insert(key) }
    }

    // MARK: Model rows

    private func options(_ choice: ModelChoice) -> [ModelAccessOption] {
        guard let store = context?.store else {
            return choice.routes.map { ModelAccessOption(id: $0.ref.providerID, billing: $0.billing, title: $0.providerName, ref: $0.ref,
                                                         available: $0.available) }
        }
        return ModelAccess.options(for: choice, providers: store.providers, access: access.providers)
    }

    /// What the store says about a row: its local runtime, and what it cannot do for the job.
    private func marks(_ choice: ModelChoice) -> ModelPickerMarks {
        guard let store = markingStore else { return .none }
        return store.pickerMarks(for: choice, route: ModelCatalog.pickerRoute(for: choice, selected: current), session: context?.session)
    }

    @ViewBuilder private func modelRow(_ choice: ModelChoice, shortcut: Int?) -> some View {
        let options = options(choice)
        let selected = choice.contains(current)
        let currentOption = selected ? ModelAccess.current(options, ref: current, access: access.providers) : nil
        let ready = options.contains { $0.isReady || ($0.available && $0.missingKey != nil) }
        let marks = marks(choice)
        let usable = ready && marks.pickable
        let several = context != nil && options.count > 1
        let note = note(choice, marks: marks, selected: selected, current: currentOption, several: several, ready: ready)
        VStack(alignment: .leading, spacing: 0) {
            ModelPickerRow(
                name: choice.rowName,
                note: note?.text,
                noteIsWarning: note?.tone == .warning,
                // A local model's real context when its runtime says, else the engine's; 32768 reads "32k".
                context: (marks.context ?? choice.contextLimit).map(LocalModelText.tokens),
                selected: selected, usable: usable, shortcut: shortcut,
                digitShortcut: searchFocused || searching || keyEntry != nil ? nil : shortcut,
                payButton: several, payOpen: optionsFor == choice.id,
                help: helpText(choice, marks: marks),
                onPick: { pick(choice, options: options) },
                onPay: { withAnimation(.easeOut(duration: 0.15)) { optionsFor = optionsFor == choice.id ? nil : choice.id } })
            if optionsFor == choice.id, context != nil {
                optionRows(choice, options: options, current: currentOption)
            }
        }
    }

    /// Under the name, only when it matters: why the model cannot be picked ("Ollama is not running", "No tool calling",
    /// "Not set up"), a warning ("8k context"), how the selected model is paid for, or "Free".
    private func note(_ choice: ModelChoice, marks: ModelPickerMarks, selected: Bool, current: ModelAccessOption?, several: Bool,
                      ready: Bool) -> ModelPickerNote? {
        if !marks.pickable, let note = marks.note { return note }
        if !ready { return ModelPickerNote("Not set up") }
        if let note = marks.note { return note }
        if selected, several, let current { return ModelPickerNote(current.title) }
        if choice.runsThroughAntigravity { return ModelPickerNote("Through Antigravity") }
        if let route = choice.primary, route.billing == .free, choice.routes.allSatisfy({ $0.billing == .free }) { return ModelPickerNote("Free") }
        return nil
    }

    /// The name, the context, who runs it, then what the store says: a local model's size and real context, why it
    /// cannot do the job, and where to raise a small context.
    private func helpText(_ choice: ModelChoice, marks: ModelPickerMarks) -> String {
        var parts = [choice.name]
        if marks.context == nil, let limit = choice.contextLimit { parts.append("\(Format.tokens(limit)) context") }
        parts.append(contentsOf: choice.routes.map(\.providerName))
        let first = parts.joined(separator: ", ")
        guard !marks.help.isEmpty else { return first }
        return ([first] + marks.help).map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }.joined(separator: ". ") + "."
    }

    @ViewBuilder private func optionRows(_ choice: ModelChoice, options: [ModelAccessOption], current: ModelAccessOption?) -> some View {
        VStack(alignment: .leading, spacing: theme.z(1)) {
            ForEach(options) { option in
                if keyEntry?.choiceID == choice.id, keyEntry?.option.id == option.id, let target = option.missingKey {
                    keyForm(choice, option: option, target: target)
                } else {
                    optionRow(choice, option: option, isCurrent: current?.id == option.id)
                }
            }
        }
        .padding(.leading, theme.z(18))
        .padding(.trailing, theme.z(Self.trailingColumn - 8))
        .padding(.bottom, theme.z(4))
    }

    private func optionRow(_ choice: ModelChoice, option: ModelAccessOption, isCurrent: Bool) -> some View {
        Button {
            choose(option, for: choice)
        } label: {
            HStack(spacing: theme.z(8)) {
                Image(systemName: symbol(option.billing))
                    .font(theme.font(size: 11))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: theme.z(16))
                Text(option.title)
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(option.available ? theme.textPrimary : theme.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: theme.z(6))
                if !option.available {
                    Text("Not signed in")
                        .font(theme.font(size: 11))
                        .foregroundStyle(theme.textTertiary)
                } else if option.missingKey != nil {
                    Text("Add key")
                        .font(theme.font(size: 11, weight: .medium))
                        .foregroundStyle(theme.accent)
                } else if isCurrent {
                    Image(systemName: "checkmark")
                        .font(theme.font(size: 10.5, weight: .semibold))
                        .foregroundStyle(theme.accent)
                }
            }
            .padding(.horizontal, theme.z(8))
            .frame(height: theme.z(26))
        }
        .buttonStyle(RowButtonStyle(raised: true))
        .disabled(!option.available)
    }

    private func symbol(_ billing: ModelBilling) -> String {
        switch billing {
        case .subscription: "person.crop.circle"
        case .apiKey: "key"
        case .free: "gift"
        case .local: "laptopcomputer"
        }
    }

    /// The key field, in place under the option: saved to the Keychain (Claude) or to OpenCode, then cleared.
    private func keyForm(_ choice: ModelChoice, option: ModelAccessOption, target: ModelKeyTarget) -> some View {
        VStack(alignment: .leading, spacing: theme.z(6)) {
            HStack(spacing: theme.z(8)) {
                Image(systemName: "key")
                    .font(theme.font(size: 11))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: theme.z(16))
                Text(target.title)
                    .font(theme.font(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
            }
            InputField("Paste your key", text: $keyText, secure: true, height: 28)
                .onSubmit { saveKey(choice, option: option, target: target) }
            Text(target.storage == .keychain ? "Saved in your login Keychain, used only by Claude agents set to this key."
                 : "Saved in OpenCode's credential store.")
                .font(theme.font(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            if let keyProblem {
                Text(keyProblem)
                    .font(theme.font(size: 11))
                    .foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: theme.z(8)) {
                Spacer(minLength: 0)
                Button("Cancel") {
                    keyText = ""
                    keyProblem = nil
                    keyEntry = nil
                }
                .buttonStyle(SecondaryButtonStyle())
                Button(keyBusy ? "Saving" : "Save and use") { saveKey(choice, option: option, target: target) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || keyBusy)
            }
        }
        .padding(theme.z(8))
        .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        .padding(.vertical, theme.z(2))
    }

    // MARK: Choosing

    /// A click on a model: the remembered (or only) way to pay is used at once; otherwise its options open.
    private func pick(_ choice: ModelChoice, options: [ModelAccessOption]) {
        guard context != nil else {
            if let ref = (choice.routes.first(where: \.available) ?? choice.primary)?.ref { onPick(ref) }
            return
        }
        if let option = ModelAccess.automatic(options, remembered: ModelAccessMemory.remembered(choice.id)) {
            choose(option, for: choice)
        } else {
            withAnimation(.easeOut(duration: 0.15)) { optionsFor = choice.id }
        }
    }

    private func choose(_ option: ModelAccessOption, for choice: ModelChoice) {
        if option.missingKey != nil {
            keyText = ""
            keyProblem = nil
            keyEntry = KeyEntry(choiceID: choice.id, option: option)
            return
        }
        guard let ref = option.ref, option.available else { return }
        ModelAccessMemory.remember(option.id, for: choice.id)
        let picked = ref
        if let method = option.credential, let store = context?.store, let openCode = ModelPickerAccess.openCode(store) {
            Task {
                do {
                    try await openCode.activateCredential(integrationID: ref.providerID, method: method)
                    await access.load(store: store, force: true)
                    await store.refreshProviders()
                } catch {
                    store.lastError = "Could not switch to \(option.title): \(error.localizedDescription)"
                    return
                }
                onPick(picked)
            }
        } else {
            onPick(picked)
        }
    }

    private func saveKey(_ choice: ModelChoice, option: ModelAccessOption, target: ModelKeyTarget) {
        let typed = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !keyBusy, let store = context?.store else { return }
        keyText = ""
        keyBusy = true
        keyProblem = nil
        Task {
            defer { keyBusy = false }
            do {
                try await store.setAPIKey(providerID: target.providerID, key: typed)
            } catch {
                keyProblem = "The key was not saved: \(error.localizedDescription)"
                return
            }
            await access.load(store: store, force: true)
            keyEntry = nil
            // The engines list the key's models now; find this model among them.
            let ref = option.ref
                ?? ModelCatalog.folders(store.models, billing: billing).flatMap(\.all).first { $0.id == choice.id }?
                    .routes.first { $0.ref.providerID == target.providerID }?.ref
            guard let ref else {
                keyProblem = "Key saved. \(choice.name) is not offered with this key; the \(choice.maker.name) folder lists the models that are."
                return
            }
            // Once the key is saved the model is an ordinary route of the key's provider, listed under its own id.
            ModelAccessMemory.remember(option.ref == nil ? ref.providerID : option.id, for: choice.id)
            onPick(ref)
        }
    }

    // MARK: Pay with, effort and fast mode

    /// Under the list: how the current model is paid for when it runs more than one way, then the session's Effort and
    /// Fast mode.
    @ViewBuilder private func footer(_ folders: [ModelFolder]) -> some View {
        if let store = context?.store, !searching {
            let payChoice = ModelCatalog.choice(for: current, in: folders)
            let payOptions = payChoice.map { options($0) } ?? []
            let session = context?.session
            let modelOptions = session.flatMap { store.options(for: $0.info.model) }
            let levels = modelOptions?.effortLevels ?? []
            let fast = modelOptions?.supportsFastMode == true
            if payOptions.count > 1 || !levels.isEmpty || fast {
                HLine(color: theme.border)
                VStack(alignment: .leading, spacing: theme.z(1)) {
                    if let payChoice, payOptions.count > 1 {
                        payRow(payChoice, options: payOptions)
                    }
                    if let session, !levels.isEmpty {
                        effortRow(store: store, session: session, levels: levels, defaultLevel: modelOptions?.defaultEffort)
                    }
                    if let session, fast {
                        fastRow(store: store, session: session)
                    }
                }
                .padding(theme.z(6))
            }
        }
    }

    /// "Pay with": the current model's ways to pay, always in view. A click switches the model to that way for the
    /// next message and remembers it, as choosing it under the model's "..." does; a way whose key is not saved yet
    /// asks for the key right here first.
    private func payRow(_ choice: ModelChoice, options: [ModelAccessOption]) -> some View {
        let currentOption = ModelAccess.current(options, ref: current, access: access.providers)
        let titles = ModelAccess.switchTitles(options)
        let segments = options.enumerated().map { index, option in
            PayWaySwitch.Segment(id: option.id, title: titles[index], help: payHelp(option, choice: choice, isCurrent: option.id == currentOption?.id),
                                 enabled: option.available)
        }
        let control = PayWaySwitch(segments: segments, selected: currentOption?.id) { id in
            guard let option = options.first(where: { $0.id == id }), id != currentOption?.id || option.missingKey != nil else { return }
            if option.missingKey != nil { optionsFor = nil }
            choose(option, for: choice)
        }
        return VStack(alignment: .leading, spacing: theme.z(4)) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: theme.z(8)) {
                    payLabel
                    Spacer(minLength: theme.z(8))
                    control.fixedSize()
                }
                VStack(alignment: .leading, spacing: theme.z(6)) {
                    payLabel
                    control
                }
                .padding(.vertical, theme.z(4))
            }
            .padding(.horizontal, theme.z(10))
            .frame(minHeight: theme.z(30))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Pay with")
            .accessibilityValue(currentOption?.title ?? "")
            if let entry = keyEntry, entry.choiceID == choice.id, optionsFor != choice.id, let target = entry.option.missingKey {
                keyForm(choice, option: entry.option, target: target)
                    .padding(.horizontal, theme.z(4))
            }
        }
    }

    private var payLabel: some View {
        HStack(spacing: theme.z(8)) {
            Image(systemName: "creditcard")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
                .frame(width: theme.z(16))
            Text("Pay with")
                .font(theme.font(size: 13))
                .foregroundStyle(theme.textPrimary)
        }
    }

    private func payHelp(_ option: ModelAccessOption, choice: ModelChoice, isCurrent: Bool) -> String {
        if !option.available { return "\(option.title): not signed in" }
        if let target = option.missingKey { return "Add your \(target.title) and use it for \(choice.name)" }
        return isCurrent ? "\(choice.name) uses \(option.title)" : "Use \(option.title) for \(choice.name)"
    }

    private func effortRow(store: SessionStore, session: SessionModel, levels: [EffortLevel], defaultLevel: EffortLevel?) -> some View {
        let current = session.effort ?? defaultLevel
        return HStack(spacing: theme.z(8)) {
            Image(systemName: "gauge.with.dots.needle.50percent")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
                .frame(width: theme.z(16))
            Text("Effort")
                .font(theme.font(size: 13))
                .foregroundStyle(theme.textPrimary)
            Spacer(minLength: theme.z(8))
            // The app's own menu, opened over the picker; Escape closes only the menu.
            EffortChip(label: current?.label ?? "Default", isOpen: showEffort) { showEffort.toggle() }
                .appMenu(isPresented: $showEffort, width: 180) {
                    [AppMenuSection(id: "effort", items: levels.map { level in
                        AppMenuItem(id: level.rawValue, title: level.label, mark: level == current ? .check : .none) {
                            Task { await store.setEffort(level, for: session.id) }
                        }
                    })]
                }
                .help("Effort: \(current?.label ?? "Default")")
                .accessibilityLabel("Effort")
                .accessibilityValue(current?.label ?? "Default")
        }
        .padding(.horizontal, theme.z(10))
        .frame(height: theme.z(30))
    }

    private func fastRow(store: SessionStore, session: SessionModel) -> some View {
        // The app's own small switch, which snapshots draw too.
        Toggle(isOn: Binding(get: { session.fastMode }, set: { on in Task { await store.setFastMode(on, for: session.id) } })) {
            HStack(spacing: theme.z(8)) {
                Image(systemName: session.fastMode ? "bolt.fill" : "bolt")
                    .font(theme.font(size: 12))
                    .foregroundStyle(session.fastMode ? theme.accent : theme.textSecondary)
                    .frame(width: theme.z(16))
                Text("Fast mode")
                    .font(theme.font(size: 13))
                    .foregroundStyle(theme.textPrimary)
            }
        }
        .toggleStyle(CompactSwitchStyle())
        .padding(.horizontal, theme.z(10))
        .frame(height: theme.z(30))
    }
}

/// The Effort row's chip: the current level and a chevron. It opens the effort menu.
private struct EffortChip: View {
    let label: String
    let isOpen: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.z(4)) {
                Text(label)
                    .font(theme.font(size: 12.5))
                Image(systemName: "chevron.up.chevron.down")
                    .font(theme.font(size: 8.5, weight: .semibold))
            }
            .foregroundStyle(theme.textSecondary)
            .padding(.horizontal, theme.z(8))
            .frame(height: theme.z(24))
            .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous)
                .fill(hovering || isOpen ? theme.raisedSelection : theme.raisedFill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
    }
}

/// The "Pay with" switch: one segment per way to pay ("Subscription", "API key"), the current one raised.
private struct PayWaySwitch: View {
    struct Segment: Identifiable {
        let id: String
        let title: String
        let help: String
        let enabled: Bool
    }

    let segments: [Segment]
    let selected: String?
    let onSelect: (String) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(2)) {
            ForEach(segments) { segment in
                let isSelected = segment.id == selected
                Button {
                    onSelect(segment.id)
                } label: {
                    Text(segment.title)
                        .font(theme.font(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(!segment.enabled ? theme.textTertiary : isSelected ? theme.textPrimary : theme.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, theme.z(8))
                        .frame(height: theme.z(22))
                        .background(RoundedRectangle(cornerRadius: theme.z(5), style: .continuous)
                            .fill(isSelected ? theme.elevatedHover : .clear)
                            .shadow(color: isSelected ? .black.opacity(theme.isDark ? 0.3 : 0.08) : .clear, radius: theme.z(1), y: theme.z(0.5)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!segment.enabled)
                .help(segment.help)
                .accessibilityLabel(segment.title)
                .accessibilityHint(segment.help)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(theme.z(2))
        .background(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).fill(theme.track.opacity(theme.isDark ? 0.7 : 0.6)))
    }
}

/// One model: its name (and a short note), the context window, a check when selected and its number key. The "..."
/// button for how to pay shows on hover, on the selected model and while its options are open.
private struct ModelPickerRow: View {
    let name: String
    let note: String?
    /// The note is a warning ("8k context"), drawn in the warning colour.
    var noteIsWarning = false
    let context: String?
    let selected: Bool
    let usable: Bool
    let shortcut: Int?
    let digitShortcut: Int?
    let payButton: Bool
    let payOpen: Bool
    let help: String
    let onPick: () -> Void
    let onPay: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        HStack(spacing: theme.z(2)) {
            Button(action: onPick) {
                HStack(spacing: theme.z(8)) {
                    VStack(alignment: .leading, spacing: theme.z(1)) {
                        Text(name)
                            .font(theme.font(size: 13))
                            .foregroundStyle(usable ? theme.textPrimary : theme.textTertiary)
                            .lineLimit(1)
                        if let note {
                            Text(note)
                                .font(theme.font(size: 11))
                                .foregroundStyle(noteIsWarning ? theme.warning : theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: theme.z(6))
                    if let context {
                        Text(context)
                            .font(theme.font(size: 11.5))
                            .foregroundStyle(theme.textTertiary)
                            .monospacedDigit()
                    }
                    Image(systemName: "checkmark")
                        .font(theme.font(size: 11, weight: .semibold))
                        .foregroundStyle(theme.accent)
                        .opacity(selected ? 1 : 0)
                        .frame(width: theme.z(12))
                    // The number column is kept on every row so the context sizes line up.
                    Text(shortcut.map { "\($0)" } ?? "")
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                        .monospacedDigit()
                        .frame(width: theme.z(9), alignment: .trailing)
                }
                .padding(.leading, theme.z(10))
                .padding(.trailing, theme.z(8))
                .frame(minHeight: theme.z(30))
                .padding(.vertical, theme.z(note == nil ? 0 : 3))
            }
            .buttonStyle(RowButtonStyle(raised: true))
            .disabled(!usable)
            .modifier(DigitShortcut(digit: digitShortcut))
            .help(help)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if payButton {
                Button(action: onPay) {
                    Image(systemName: "ellipsis")
                        .font(theme.font(size: 11, weight: .semibold))
                        .foregroundStyle(payOpen ? theme.textPrimary : theme.textTertiary)
                        .frame(width: theme.z(ModelPickerView.payColumn), height: theme.z(24))
                }
                .buttonStyle(RowButtonStyle(selected: payOpen, cornerRadius: theme.z(6), raised: true))
                .opacity(hovering || selected || payOpen ? 1 : 0)
                .help("How to pay for \(name)")
                .accessibilityLabel("How to pay for \(name)")
            } else {
                Color.clear.frame(width: theme.z(ModelPickerView.payColumn), height: theme.z(24))
            }
        }
        .onHover { hovering = $0 }
    }
}

/// Keys 1 to 9 pick the top models, like the reference app's menu.
private struct DigitShortcut: ViewModifier {
    let digit: Int?

    func body(content: Content) -> some View {
        if let digit, let character = String(digit).first {
            content.keyboardShortcut(KeyEquivalent(character), modifiers: [])
        } else {
            content
        }
    }
}
